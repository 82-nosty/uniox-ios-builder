import SwiftUI
import CoreBluetooth
import UserNotifications

@main
struct UNIOXApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

final class BLEManager: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let svcUUID = CBUUID(string: "4fafc201-1fb5-459e-8fcc-c5c9c331914b")
    private let txUUID  = CBUUID(string: "beb5483e-36e1-4688-b7f5-ea07361b26a8")
    private let rxUUID  = CBUUID(string: "6e400002-b5a3-f393-e0a9-e50e24dcca9e")

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var rxChar: CBCharacteristic?
    private var rssiTimer: Timer?
    private var lastAlarmNotified = false

    @Published var statusText = "스캔 대기 중"
    @Published var isConnected = false
    @Published var rssi: Int = 0
    @Published var temperature = "--"
    @Published var humidity = "--"
    @Published var suspicion: Double = 0
    @Published var doorAngle: Int = 180
    @Published var isAlarm = false
    @Published var alarmSource = "NONE"

    override init() {
        super.init()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            statusText = "UNIOX-BUS 검색 중"
            central.scanForPeripherals(withServices: [svcUUID], options: nil)
        } else {
            statusText = "블루투스를 활성화해 주세요"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String : Any], rssi RSSI: NSNumber) {
        self.rssi = RSSI.intValue
        self.peripheral = peripheral
        self.peripheral?.delegate = self
        central.stopScan()
        statusText = "연결 중"
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        isConnected = true
        statusText = "UNIOX-BUS 연결됨"
        peripheral.discoverServices([svcUUID])
        rssiTimer?.invalidate()
        rssiTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.peripheral?.readRSSI()
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        isConnected = false
        rssiTimer?.invalidate()
        statusText = "연결 끊김 · 재연결 대기"
        central.scanForPeripherals(withServices: [svcUUID], options: nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        DispatchQueue.main.async { self.rssi = RSSI.intValue }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services else { return }
        for s in services where s.uuid == svcUUID {
            peripheral.discoverCharacteristics([txUUID, rxUUID], for: s)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let chars = service.characteristics else { return }
        for c in chars {
            if c.uuid == txUUID { peripheral.setNotifyValue(true, for: c) }
            else if c.uuid == rxUUID { rxChar = c }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == txUUID, let data = characteristic.value,
              let msg = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async {
            let parts = msg.split(separator: "|")
            let alarmNow = msg.hasPrefix("ALARM:")
            self.isAlarm = alarmNow
            if alarmNow, let first = parts.first {
                self.alarmSource = String(first.dropFirst(6))
            } else {
                self.alarmSource = "NONE"
            }
            for p in parts {
                if p.hasPrefix("T:") { self.temperature = String(p.dropFirst(2)) }
                else if p.hasPrefix("H:") { self.humidity = String(p.dropFirst(2)) }
                else if p.hasPrefix("S:") { self.suspicion = Double(p.dropFirst(2)) ?? 0 }
                else if p.hasPrefix("D:") { self.doorAngle = Int(p.dropFirst(2)) ?? 180 }
            }
            if alarmNow && !self.lastAlarmNotified {
                self.sendLocalNotification(temp: self.temperature)
            }
            self.lastAlarmNotified = alarmNow
        }
    }

    func sendCommand(_ cmd: String) {
        guard let p = peripheral, let c = rxChar, let data = (cmd + "\n").data(using: .utf8) else { return }
        p.writeValue(data, for: c, type: .withResponse)
    }

    private func sendLocalNotification(temp: String) {
        let content = UNMutableNotificationContent()
        content.title = "UNIOX 차량 갇힘 경보"
        content.body = "통학버스 내부 움직임이 감지되었습니다. 차내 온도: \(temp)°C"
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}

struct ContentView: View {
    @StateObject private var ble = BLEManager()
    @State private var sens: Double = 3
    @State private var tempBoost: Bool = true
    @State private var heatThresh: Double = 30.0
    @State private var showSettings = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    // 연결 상태 카드
                    HStack {
                        Circle()
                            .fill(ble.isConnected ? Color.green : Color.orange)
                            .frame(width: 10, height: 10)
                        Text(ble.statusText)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(ble.isConnected ? "\(ble.rssi) dBm" : "-- dBm")
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(.tertiarySystemFill))
                            .cornerRadius(6)
                    }
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(14)

                    // 메인 경보 및 의심도 카드
                    VStack(spacing: 12) {
                        HStack {
                            Text(ble.isAlarm ? "갇힘 경보 발동" : "안전 대기")
                                .font(.title2.bold())
                                .foregroundColor(ble.isAlarm ? .red : .green)
                            Spacer()
                            if ble.isAlarm {
                                Text(ble.alarmSource)
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.red.opacity(0.2))
                                    .foregroundColor(.red)
                                    .cornerRadius(6)
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("AI 의심도")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text("\(Int(ble.suspicion))%")
                                    .font(.caption.bold().monospacedDigit())
                            }
                            ProgressView(value: min(max(ble.suspicion, 0), 100), total: 100)
                                .tint(ble.suspicion >= 70 ? .red : (ble.suspicion >= 35 ? .orange : .blue))
                        }
                    }
                    .padding()
                    .background(ble.isAlarm ? Color.red.opacity(0.12) : Color(.secondarySystemBackground))
                    .cornerRadius(14)

                    // 차내 환경 & 출입문 상태
                    HStack(spacing: 12) {
                        MetricTile(title: "차내 온도", value: "\(ble.temperature)°C")
                        MetricTile(title: "차내 습도", value: "\(ble.humidity)%")
                        MetricTile(title: "출입문", value: ble.doorAngle <= 60 ? "열림" : "닫힘")
                    }

                    // 원격 제어 버튼
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                ble.sendCommand("CLEAR")
                            } label: {
                                Text("원격 경보 해제")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .disabled(!ble.isConnected)

                            Button {
                                ble.sendCommand("TEST")
                            } label: {
                                Text("테스트 경보")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .disabled(!ble.isConnected)
                        }

                        HStack(spacing: 10) {
                            Button {
                                ble.sendCommand("DOOR:OPEN")
                            } label: {
                                Text("출입문 열기")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .disabled(!ble.isConnected)

                            Button {
                                ble.sendCommand("DOOR:CLOSE")
                            } label: {
                                Text("출입문 닫기")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .disabled(!ble.isConnected)
                        }
                    }
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(14)

                    // 감도 & 폭염 연동 설정
                    DisclosureGroup("감도 및 폭염 연동 설정", isExpanded: $showSettings) {
                        VStack(spacing: 12) {
                            HStack {
                                Text("기본 감도")
                                Spacer()
                                Text("\(Int(sens))단계").bold()
                            }
                            Slider(value: $sens, in: 1...5, step: 1)

                            Toggle("폭염 시 감도 자동 상향", isOn: $tempBoost)

                            HStack {
                                Text("폭염 기준 온도")
                                Spacer()
                                Text("\(String(format: "%.1f", heatThresh))°C").bold()
                            }
                            Slider(value: $heatThresh, in: 20...45, step: 0.5)

                            Button("설정 저장") {
                                let cmd = String(format: "CFG:%d,%d,%.1f", Int(sens), tempBoost ? 1 : 0, heatThresh)
                                ble.sendCommand(cmd)
                            }
                            .buttonStyle(.borderedProminent)
                            .frame(maxWidth: .infinity)
                            .disabled(!ble.isConnected)
                        }
                        .padding(.top, 8)
                    }
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(14)
                }
                .padding()
            }
            .navigationTitle("UNIOX 관제")
        }
    }
}

struct MetricTile: View {
    let title: String
    let value: String

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
            Text(value)
                .font(.headline.bold().monospacedDigit())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }
}
