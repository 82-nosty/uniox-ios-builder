import SwiftUI
import CoreBluetooth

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

    @Published var statusText = "스캔 대기 중"
    @Published var isConnected = false
    @Published var rssi: Int = 0
    @Published var lastAck = "-"

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            statusText = "UNIOX-LCD-TEST 스캔 중..."
            central.scanForPeripherals(withServices: [svcUUID], options: nil)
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
        statusText = "UNIOX-LCD-TEST 연결됨"
        peripheral.discoverServices([svcUUID])
        rssiTimer?.invalidate()
        rssiTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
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
            if c.uuid == txUUID { peripheral.setNotifyValue(true, for: c) }
            else if c.uuid == rxUUID { rxChar = c }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == txUUID, let data = characteristic.value,
              let msg = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async { self.lastAck = msg }
    }

    func sendText(_ text: String) {
        guard let p = peripheral, let c = rxChar, let data = (text + "\n").data(using: .utf8) else { return }
        p.writeValue(data, for: c, type: .withResponse)
    }
}

struct ContentView: View {
    @StateObject private var ble = BLEManager()
    @State private var inputText = "HELLO UNIOX"

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                HStack {
                    Circle().fill(ble.isConnected ? Color.green : Color.orange).frame(width: 10, height: 10)
                    Text(ble.statusText).font(.subheadline)
                    Spacer()
                }
                .padding().background(Color(.secondarySystemBackground)).cornerRadius(10)

                VStack(spacing: 6) {
                    Text("실시간 BLE 수신 감도").font(.caption).foregroundColor(.secondary)
                    Text("\(ble.rssi) dBm").font(.system(size: 36, weight: .bold)).monospacedDigit()
                    Text("ESP32 응답: \(ble.lastAck)").font(.caption).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity).padding().background(Color(.secondarySystemBackground)).cornerRadius(10)

                HStack {
                    TextField("LCD에 띄울 문자 입력", text: $inputText)
                        .textFieldStyle(.roundedBorder)
                    Button("전송") { ble.sendText(inputText) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!ble.isConnected || inputText.isEmpty)
                }

                HStack(spacing: 10) {
                    Button("HELLO") { ble.sendText("HELLO UNIOX") }.buttonStyle(.bordered).disabled(!ble.isConnected)
                    Button("ALARM") { ble.sendText("ALARM TEST") }.buttonStyle(.bordered).disabled(!ble.isConnected)
                    Button("CLEAR") { ble.sendText("CLEAR") }.buttonStyle(.bordered).disabled(!ble.isConnected)
                }

                Spacer()
            }
            .padding()
            .navigationTitle("UNIOX LCD 테스터")
        }
    }
}
