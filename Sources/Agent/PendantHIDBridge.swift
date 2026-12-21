#if os(iOS)
import CoreBluetooth
import Foundation

/// Offline CoreBluetooth GATT client for the LocalFrontier ESP32-S3 HID pendant.
/// Sends `<id> <command>` lines to the pendant over BLE GATT; the pendant executes them
/// as standard Bluetooth HID mouse/keyboard events on this iPhone — zero cloud, zero MacBook.
@MainActor
final class PendantHIDBridge: NSObject, ObservableObject {
    static let shared = PendantHIDBridge()

    enum ConnectionState: Equatable {
        case disconnected
        case bluetoothOff
        case unauthorized
        case scanning
        case connecting(String)
        case connected(String)

        var label: String {
            switch self {
            case .disconnected: return "Disconnected"
            case .bluetoothOff: return "Bluetooth Off"
            case .unauthorized: return "Bluetooth Permission Needed"
            case .scanning: return "Scanning for LocalFrontier…"
            case .connecting(let name): return "Connecting to \(name)…"
            case .connected(let name): return "Connected: \(name)"
            }
        }

        var isConnected: Bool {
            if case .connected = self { return true }
            return false
        }
    }

    @Published private(set) var state: ConnectionState = .disconnected
    @Published private(set) var lastStatus: String = ""
    @Published private(set) var lastError: String?

    /// Thread-safe snapshot checked by `TensorFoldEngine` when building the system prompt.
    nonisolated(unsafe) static var isAvailable: Bool = false
    /// Called on the main actor when the pendant connects or disconnects so the chat can refresh its system prompt.
    var onAvailabilityChanged: ((Bool) -> Void)?

    private static let serviceCBUUID = CBUUID(string: PendantHIDCore.serviceUUID)
    private static let cmdCBUUID     = CBUUID(string: PendantHIDCore.cmdUUID)
    private static let replyCBUUID   = CBUUID(string: PendantHIDCore.replyUUID)
    private static let statusCBUUID  = CBUUID(string: PendantHIDCore.statusUUID)

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var cmdChar: CBCharacteristic?
    private var replyChar: CBCharacteristic?
    private var statusChar: CBCharacteristic?

    private static let autoConnectKey = "tf.pendantAutoConnect"
    private var loggedStatusOnce = false
    private var wantScan = false
    private var nextId = 1
    private var pending: [Int: CheckedContinuation<PendantHIDCore.Reply, Error>] = [:]
    private var replyBuffer = ""

    private override init() {
        super.init()
    }

    func startIfEnabled() {
        if UserDefaults.standard.bool(forKey: Self.autoConnectKey), !state.isConnected {
            connect()
        }
    }

    func connect() {
        UserDefaults.standard.set(true, forKey: Self.autoConnectKey)
        lastError = nil
        wantScan = true
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        }
        guard let central else { return }
        handleCentralState(central.state)
    }

    func stop() {
        guard let p = peripheral, let c = cmdChar else { return }
        let line = PendantHIDCore.encodeRequest(id: allocId(), command: "reset") + "\n"
        if let data = line.data(using: .utf8) {
            p.writeValue(data, for: c, type: .withoutResponse)
        }
    }

    func disconnect() {
        UserDefaults.standard.set(false, forKey: Self.autoConnectKey)
        wantScan = false
        central?.stopScan()
        if let p = peripheral {
            if cmdChar != nil {
                // Best-effort release so no button or key is ever left held on disconnect.
                let line = PendantHIDCore.encodeRequest(id: allocId(), command: "reset") + "\n"
                if let data = line.data(using: .utf8), let c = cmdChar {
                    p.writeValue(data, for: c, type: .withoutResponse)
                }
            }
            central?.cancelPeripheralConnection(p)
        }
        cleanupLink(newState: .disconnected)
    }

    func send(_ command: String, timeout: TimeInterval = 5.0) async throws -> PendantHIDCore.Reply {
        guard state.isConnected, let p = peripheral, let c = cmdChar else {
            throw PendantHIDCore.ValidationError("Pendant is not connected. Open Settings -> Pendant Remote to connect.")
        }
        let id = allocId()
        let wire = PendantHIDCore.encodeRequest(id: id, command: command) + "\n"
        guard let data = wire.data(using: .utf8) else {
            throw PendantHIDCore.ValidationError("Command could not be encoded as UTF-8.")
        }

        return try await withCheckedThrowingContinuation { cont in
            pending[id] = cont
            let writeType: CBCharacteristicWriteType = c.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
            p.writeValue(data, for: c, type: writeType)

            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self, let waiting = self.pending.removeValue(forKey: id) else { return }
                waiting.resume(throwing: PendantHIDCore.ValidationError("Pendant timed out waiting for reply to '\(command)'."))
            }
        }
    }

    func run(_ call: AgentToolsCore.Call) async -> AgentToolsCore.ToolOutcome {
        switch PendantHIDCore.wireCommand(for: call) {
        case .failure(let err):
            return .refused(err.message)
        case .success(let cmd):
            do {
                let reply = try await send(cmd.wire)
                if reply.ok {
                    return AgentToolsCore.ToolOutcome(
                        forModel: "Done via offline HID pendant: \(cmd.summary).",
                        shown: "🖱 \(cmd.summary)",
                        needsAnswer: false
                    )
                } else {
                    return .refused("pendant returned: \(reply.detail)")
                }
            } catch {
                let msg = (error as? PendantHIDCore.ValidationError)?.message ?? error.localizedDescription
                return .refused(msg)
            }
        }
    }

    func testWiggle() async -> String {
        let steps = ["move 60 0", "move 0 60", "move -60 0", "move 0 -60"]
        do {
            for step in steps {
                let r = try await send(step)
                if !r.ok { return "Pendant error: \(r.detail)" }
            }
            return "Cursor moved in a square (all 4 steps ok)."
        } catch {
            return (error as? PendantHIDCore.ValidationError)?.message ?? error.localizedDescription
        }
    }

    /// Launch any iOS app by name via Spotlight over the connected ESP32 HID keyboard
    /// (`cmd+h` to Home Screen, `cmd+space` to open Spotlight, type app name, `enter`).
    func openViaSpotlight(_ appName: String) async -> String {
        let clean = appName
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "No app name given." }
        do {
            _ = try await send("key cmd+h")
            try? await Task.sleep(nanoseconds: 450_000_000)
            _ = try await send("key cmd+space")
            try? await Task.sleep(nanoseconds: 450_000_000)
            _ = try await send("type \(String(clean.prefix(40)))")
            try? await Task.sleep(nanoseconds: 500_000_000)
            let r = try await send("key enter")
            return r.ok ? "🖱 Opened \(clean) via Spotlight" : "Pendant error: \(r.detail)"
        } catch {
            return (error as? PendantHIDCore.ValidationError)?.message ?? error.localizedDescription
        }
    }

    private func allocId() -> Int {
        let id = nextId
        nextId = (nextId >= 999_999) ? 1 : (nextId + 1)
        return id
    }

    private func handleCentralState(_ cbState: CBManagerState) {
        switch cbState {
        case .poweredOn:
            guard wantScan else { return }
            state = .scanning
            // First check already-connected HID/GATT peripherals advertising our service.
            if let existing = central?.retrieveConnectedPeripherals(withServices: [Self.serviceCBUUID]).first {
                beginConnect(existing)
                return
            }
            central?.scanForPeripherals(withServices: [Self.serviceCBUUID], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        case .poweredOff:
            cleanupLink(newState: .bluetoothOff)
        case .unauthorized:
            cleanupLink(newState: .unauthorized)
        default:
            break
        }
    }

    private func beginConnect(_ p: CBPeripheral) {
        central?.stopScan()
        peripheral = p
        p.delegate = self
        state = .connecting(p.name ?? "LocalFrontier")
        central?.connect(p, options: nil)
    }

    private func cleanupLink(newState: ConnectionState) {
        peripheral = nil
        cmdChar = nil
        replyChar = nil
        statusChar = nil
        replyBuffer = ""
        loggedStatusOnce = false
        state = newState
        let wasAvailable = Self.isAvailable
        Self.isAvailable = false
        if wasAvailable { onAvailabilityChanged?(false) }
        let dropped = pending
        pending.removeAll()
        for (_, cont) in dropped {
            cont.resume(throwing: PendantHIDCore.ValidationError("Pendant disconnected."))
        }
    }

    private func consumeReplyChunk(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return }
        replyBuffer.append(text)
        let lines = replyBuffer.split(separator: "\n", omittingEmptySubsequences: false)
        // `hid_bridge` sends one complete line per notify (often without trailing newline),
        // so parse any complete lines immediately.
        var remainder = ""
        for (idx, seg) in lines.enumerated() {
            let s = String(seg).trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { continue }
            if let parsed = PendantHIDCore.parseReply(s) {
                if let cont = pending.removeValue(forKey: parsed.id) {
                    cont.resume(returning: parsed)
                }
            } else if idx == lines.count - 1 && !text.hasSuffix("\n") {
                remainder = s
            }
        }
        replyBuffer = remainder
    }
}

extension PendantHIDBridge: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let s = central.state
        Task { @MainActor in self.handleCentralState(s) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        Task { @MainActor in
            guard self.peripheral == nil else { return }
            self.beginConnect(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            peripheral.discoverServices([Self.serviceCBUUID])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let msg = error?.localizedDescription ?? "Connection failed"
        Task { @MainActor in
            self.lastError = msg
            self.cleanupLink(newState: .disconnected)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            if let error { self.lastError = error.localizedDescription }
            self.cleanupLink(newState: .disconnected)
            if UserDefaults.standard.bool(forKey: Self.autoConnectKey) {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if UserDefaults.standard.bool(forKey: Self.autoConnectKey), !self.state.isConnected {
                    self.connect()
                }
            }
        }
    }
}

extension PendantHIDBridge: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        let err = error?.localizedDescription
        Task { @MainActor in
            if let err { self.lastError = err; return }
            for s in services where s.uuid == Self.serviceCBUUID {
                peripheral.discoverCharacteristics([Self.cmdCBUUID, Self.replyCBUUID, Self.statusCBUUID], for: s)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let chars = service.characteristics ?? []
        let err = error?.localizedDescription
        Task { @MainActor in
            if let err { self.lastError = err; return }
            for c in chars {
                switch c.uuid {
                case Self.cmdCBUUID:    self.cmdChar = c
                case Self.replyCBUUID:  self.replyChar = c; peripheral.setNotifyValue(true, for: c)
                case Self.statusCBUUID: self.statusChar = c; peripheral.setNotifyValue(true, for: c)
                default: break
                }
            }
            if self.cmdChar != nil && self.replyChar != nil {
                let name = peripheral.name ?? "LocalFrontier"
                self.state = .connected(name)
                let wasAvailable = Self.isAvailable
                Self.isAvailable = true
                self.lastError = nil
                if !wasAvailable { self.onAvailabilityChanged?(true) }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        let uuid = characteristic.uuid
        Task { @MainActor in
            if uuid == Self.replyCBUUID {
                self.consumeReplyChunk(data)
            } else if uuid == Self.statusCBUUID {
                if !self.loggedStatusOnce, let raw = String(data: data, encoding: .utf8) {
                    self.loggedStatusOnce = true
                    EventLog.add("pendant status: \(raw.prefix(240))")
                }
                if let summary = PendantHIDCore.parseStatusSummary(data) {
                    self.lastStatus = summary
                }
            }
        }
    }
}
#endif
