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
    @Published var suspicion = "0"
    @Published var isAlarm = false
    @Published var rawMessage = "-"

    override init() {
        super.init()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            statusText = "UNIOX-BUS 스캔 중..."
            central.scanForPeripherals(withServices: [svcUUID], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        } else {
            statusText = "블루투스를 켜주세요"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String : Any], rssi RSSI: NSNumber) {
        self.rssi = RSSI.intValue
        self.peripheral = peripheral
        self.peripheral?.delegate = self
        central.stopScan()
        statusText = "연결 중..."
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
        statusText = "연결 끊김 · 재스캔 중..."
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
            if c.uuid == txUUID {
                peripheral.setNotifyValue(true, for: c)
            } else if c.uuid == rxUUID {
                rxChar = c
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == txUUID, let data = characteristic.value,
              let msg = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async {
            self.rawMessage = msg
            let parts = msg.split(separator: "|")
            let alarmNow = msg.hasPrefix("ALARM:")
            self.isAlarm = alarmNow
            for p in parts {
                if p.hasPrefix("T:") { self.temperature = String(p.dropFirst(2)) }
                if p.hasPrefix("S:") { self.suspicion = String(p.dropFirst(2)) }
            }
            if alarmNow && !self.lastAlarmNotified {
                self.sendLocalNotification(temp: self.temperature)
            }
            self.lastAlarmNotified = alarmNow
        }
    }

    func sendCommand(_ cmd: String) {
        guard let p = peripheral, let c = rxChar, let data = cmd.data(using: .utf8) else { return }
        p.writeValue(data, for: c, type: .withResponse)
    }

    private func sendLocalNotification(temp: String) {
        let content = UNMutableNotificationContent()
        content.title = "UNIOX 차량 갇힘 경보"
        content.body = "통학버스 내부 움직임이 감지되었습니다. (차내 온도: \(temp)°C)"
        content.sound = .defaultCritical
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}

struct ContentView: View {
    @StateObject private var ble = BLEManager()

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                HStack {
                    Circle()
                        .fill(ble.isConnected ? Color.green : Color.orange)
                        .frame(width: 10, height: 10)
                    Text(ble.statusText).font(.subheadline).foregroundColor(.secondary)
                    Spacer()
                    Text("RSSI: \(ble.rssi) dBm").font(.caption).monospacedDigit()
                }
                .padding()
                .background(Color(.secondarySystemBackground))
                .cornerRadius(12)

                VStack(spacing: 8) {
                    Text(ble.isAlarm ? "경보 작동 중" : "정상 대기")
                        .font(.title2).bold()
                        .foregroundColor(ble.isAlarm ? .red : .green)
                    Text("차내 온도: \(ble.temperature)°C · 의심도: \(ble.suspicion)%")
                        .font(.subheadline)
                    Text("수신: \(ble.rawMessage)")
                        .font(.caption).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(ble.isAlarm ? Color.red.opacity(0.12) : Color(.secondarySystemBackground))
                .cornerRadius(12)

                HStack(spacing: 12) {
                    Button("테스트 경보") { ble.sendCommand("TEST") }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(!ble.isConnected)

                    Button("원격 경보 해제") { ble.sendCommand("CLEAR") }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .disabled(!ble.isConnected)
                }

                Spacer()
            }
            .padding()
            .navigationTitle("UNIOX 관제")
        }
    }
}
