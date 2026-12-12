import SwiftUI
import CoreBluetooth
import UserNotifications

@main
struct UNIOXApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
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
    @Published var needCheck = false
    @Published var sensorOk = true
    @Published var lastCheckedTime: String = "-"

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
        statusText = "연결됨"
        peripheral.discoverServices([svcUUID])
        rssiTimer?.invalidate()
        rssiTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.peripheral?.readRSSI()
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        isConnected = false
        rssiTimer?.invalidate()
        statusText = "재연결 대기"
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
            self.alarmSource = alarmNow ? String((parts.first ?? "").dropFirst(6)) : "NONE"
            for p in parts {
                if p.hasPrefix("T:") { self.temperature = String(p.dropFirst(2)) }
                else if p.hasPrefix("H:") { self.humidity = String(p.dropFirst(2)) }
                else if p.hasPrefix("S:") { self.suspicion = Double(p.dropFirst(2)) ?? 0 }
                else if p.hasPrefix("D:") { self.doorAngle = Int(p.dropFirst(2)) ?? 180 }
                else if p.hasPrefix("C:") { self.needCheck = (String(p.dropFirst(2)) == "1") }
                else if p.hasPrefix("K:") { self.sensorOk = (String(p.dropFirst(2)) == "1") }
            }
            if alarmNow && !self.lastAlarmNotified {
                self.sendLocalNotification(temp: self.temperature)
            }
            self.lastAlarmNotified = alarmNow
        }
    }

    func markCheckDone() {
        sendCommand("CHECK:DONE")
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        lastCheckedTime = df.string(from: Date())
        needCheck = false
    }

    func sendCommand(_ cmd: String) {
        guard let p = peripheral, let c = rxChar, let data = (cmd + "\n").data(using: .utf8) else { return }
        p.writeValue(data, for: c, type: .withResponse)
    }

    private func sendLocalNotification(temp: String) {
        let content = UNMutableNotificationContent()
        content.title = "UNIOX Guard 갇힘 경보"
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

    private let bg = Color(red: 11/255, green: 17/255, blue: 32/255)
    private let card = Color(red: 17/255, green: 24/255, blue: 39/255)
    private let border = Color(red: 30/255, green: 41/255, blue: 59/255)

    var heroTitle: String {
        if ble.isAlarm { return "갇힘 경보 발동" }
        if !ble.sensorOk { return "센서 확인 필요" }
        if ble.needCheck { return "탑승자 확인 필요" }
        return "안전 대기"
    }

    var heroColor: Color {
        if ble.isAlarm { return .red }
        if !ble.sensorOk || ble.needCheck { return .orange }
        return .green
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 14) {
                    // 상단 상태 필
                    HStack {
                        Circle().fill(ble.isConnected ? Color.green : Color.orange).frame(width: 9, height: 9)
                        Text(ble.statusText).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(ble.isConnected ? "\(ble.rssi) dBm" : "-- dBm")
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Color.white.opacity(0.08)).cornerRadius(999)
                    }
                    .padding().background(card).overlay(RoundedRectangle(cornerRadius: 16).stroke(border, lineWidth: 1)).cornerRadius(16)

                    // 히어로 상태 카드
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(heroTitle).font(.title2.bold()).foregroundColor(heroColor)
                            Spacer()
                            if ble.isAlarm {
                                Text(ble.alarmSource).font(.caption.bold())
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(Color.red.opacity(0.2)).foregroundColor(.red).cornerRadius(6)
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("AI 의심도").font(.caption).foregroundColor(.secondary)
                                Spacer()
                                Text("\(Int(ble.suspicion))%").font(.caption.bold().monospacedDigit())
                            }
                            ProgressView(value: min(max(ble.suspicion, 0), 100), total: 100)
                                .tint(ble.suspicion >= 70 ? .red : (ble.suspicion >= 35 ? .orange : .cyan))
                        }

                        if ble.needCheck {
                            Button {
                                ble.markCheckDone()
                            } label: {
                                Text("마지막 하차 확인 완료")
                                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                            }
                            .buttonStyle(.borderedProminent).tint(.orange)
                        } else if ble.lastCheckedTime != "-" {
                            Text("최근 확인 완료: \(ble.lastCheckedTime)").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    .padding()
                    .background(ble.isAlarm ? Color.red.opacity(0.14) : card)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(heroColor.opacity(0.35), lineWidth: 1))
                    .cornerRadius(16)

                    // 3열 타일
                    HStack(spacing: 10) {
                        MetricTile(title: "차내 온도", value: "\(ble.temperature)°C", card: card, border: border)
                        MetricTile(title: "차내 습도", value: "\(ble.humidity)%", card: card, border: border)
                        MetricTile(title: "출입문", value: ble.doorAngle <= 60 ? "열림" : "닫힘", card: card, border: border)
                    }

                    // 원격 제어
                    VStack(spacing: 10) {
                        Button { ble.sendCommand("CLEAR") } label: {
                            Text("원격 경보 해제").frame(maxWidth: .infinity).padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent).tint(.red).disabled(!ble.isConnected)

                        HStack(spacing: 8) {
                            Button { ble.sendCommand("TEST") } label: { Text("테스트").frame(maxWidth: .infinity) }
                                .buttonStyle(.bordered).tint(.orange).disabled(!ble.isConnected)
                            Button { ble.sendCommand("DOOR:OPEN") } label: { Text("문 열기").frame(maxWidth: .infinity) }
                                .buttonStyle(.bordered).disabled(!ble.isConnected)
                            Button { ble.sendCommand("DOOR:CLOSE") } label: { Text("문 닫기").frame(maxWidth: .infinity) }
                                .buttonStyle(.bordered).disabled(!ble.isConnected)
                        }
                    }
                    .padding().background(card).overlay(RoundedRectangle(cornerRadius: 16).stroke(border, lineWidth: 1)).cornerRadius(16)

                    // 감도 & 폭염 연동 설정
                    DisclosureGroup("감도 및 폭염 연동 설정", isExpanded: $showSettings) {
                        VStack(spacing: 12) {
                            HStack { Text("기본 감도"); Spacer(); Text("\(Int(sens))단계").bold() }
                            Slider(value: $sens, in: 1...5, step: 1)
                            Toggle("폭염 시 기온 비례 자동 가중", isOn: $tempBoost)
                            HStack { Text("폭염 기준 온도"); Spacer(); Text("\(String(format: "%.1f", heatThresh))°C").bold() }
                            Slider(value: $heatThresh, in: 20...45, step: 0.5)
                            Button("설정 저장") {
                                ble.sendCommand(String(format: "CFG:%d,%d,%.1f", Int(sens), tempBoost ? 1 : 0, heatThresh))
                            }
                            .buttonStyle(.borderedProminent).frame(maxWidth: .infinity).disabled(!ble.isConnected)
                        }.padding(.top, 8)
                    }
                    .padding().background(card).overlay(RoundedRectangle(cornerRadius: 16).stroke(border, lineWidth: 1)).cornerRadius(16)
                }
                .padding()
            }
            .background(bg.ignoresSafeArea())
            .navigationTitle("UNIOX Guard")
        }
    }
}

struct MetricTile: View {
    let title: String, value: String, card: Color, border: Color
    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.caption).foregroundColor(.secondary)
            Text(value).font(.headline.bold().monospacedDigit())
        }
        .frame(maxWidth: .infinity).padding(.vertical, 14)
        .background(card).overlay(RoundedRectangle(cornerRadius: 14).stroke(border, lineWidth: 1)).cornerRadius(14)
    }
}
