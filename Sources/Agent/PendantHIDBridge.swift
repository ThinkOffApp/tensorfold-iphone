#if os(iOS)
import CoreBluetooth
import UIKit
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
    /// iOS said that the board no longer knows this phone; the guide (RemoteSetupGuide) then says what to do.
    var pairingLost = false
    /// Links that ended without a goodbye: the board lost its power, or is out of range.
    private(set) var silences = 0

    /// Thread-safe snapshot: commands can be sent now.
    nonisolated(unsafe) static var isAvailable: Bool = false
    /// Thread-safe snapshot of what the chat was last told, checked by `TensorFoldEngine` when building the system prompt.
    /// It stays true through the board's restarts, so a model loaded during one still gets phone_control.
    nonisolated(unsafe) private(set) static var isTold: Bool = false
    /// Called on the main actor when the pendant connects or stays away (PendantHIDCore.Presence) so the chat can refresh
    /// its system prompt.
    var onAvailabilityChanged: ((Bool) -> Void)?

    private static let serviceCBUUID = CBUUID(string: PendantHIDCore.serviceUUID)
    private static let cmdCBUUID     = CBUUID(string: PendantHIDCore.cmdUUID)
    private static let replyCBUUID   = CBUUID(string: PendantHIDCore.replyUUID)
    private static let statusCBUUID  = CBUUID(string: PendantHIDCore.statusUUID)
    nonisolated(unsafe) private static let videoCBUUID = CBUUID(string: PendantCameraCore.videoUUID)

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var cmdChar: CBCharacteristic?
    private var replyChar: CBCharacteristic?
    private var statusChar: CBCharacteristic?
    private var videoChar: CBCharacteristic?
    /// Gets the camera's chunks, in order, while the live view runs (PendantCameraView); nil otherwise.
    private var onVideo: ((Data) -> Void)?
    /// Goes up with every new connection: the live view waits for the next one while the board restarts.
    private(set) var links = 0
    private var retry: Task<Void, Never>?
    private var presence = PendantHIDCore.Presence()
    private var grace: Task<Void, Never>?

    private static let autoConnectKey = "tf.pendantAutoConnect"
    private var loggedStatusOnce = false
    private var wantScan = false
    private var nextId = 1
    private var pending: [Int: CheckedContinuation<PendantHIDCore.Reply, Error>] = [:]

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

    /// Reads the board's status, which it gives only to a paired phone: iOS then asks to pair. The guide's "Pair now".
    func askToPair() -> Bool {
        guard state.isConnected, let p = peripheral, let c = statusChar else { return false }
        p.readValue(for: c)
        return true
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

    /// The video characteristic is looked for and subscribed only between watchVideo and unwatchVideo.
    func watchVideo(_ receive: @escaping (Data) -> Void) {
        onVideo = receive
        findVideo()
    }

    func unwatchVideo() {
        onVideo = nil
        if let p = peripheral, let c = videoChar { p.setNotifyValue(false, for: c) }
    }

    var videoReady: Bool { videoChar?.isNotifying == true }

    private func findVideo() {
        guard onVideo != nil, state.isConnected, let p = peripheral else { return }
        if let c = videoChar {
            p.setNotifyValue(true, for: c)
        } else if let service = p.services?.first(where: { $0.uuid == Self.serviceCBUUID }) {
            p.discoverCharacteristics([Self.videoCBUUID], for: service)
        }
    }

    /// Back by itself after the link dropped. A board that restarts can be the iPhone's mouse again before this app finds
    /// it, and then it no longer advertises: so look again every 2 s, and every 10 s when it stays away.
    private func reconnect() {
        retry?.cancel()
        retry = Task {
            for turn in 0... {
                try? await Task.sleep(for: .seconds(turn == 0 ? 1 : turn < 15 ? 2 : 10))
                guard !Task.isCancelled, UserDefaults.standard.bool(forKey: Self.autoConnectKey), peripheral == nil else { return }
                connect()
            }
        }
    }

    func send(_ command: String, timeout: TimeInterval = 5.0) async throws -> PendantHIDCore.Reply {
        guard state.isConnected, let p = peripheral, let c = cmdChar else {
            throw PendantHIDCore.ValidationError("Pendant is not connected. Open Settings, Hardware, Remote.")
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
                waiting.resume(throwing: PendantHIDCore.ValidationError("Pendant timed out waiting for reply to '\(command.prefix { $0 != " " })'."))
            }
        }
    }

    /// `goOn` is asked before each piece of a typed text: a long one stops when the voice remote is switched off.
    /// Only typing is cut, so a press or a drag is never left without its release.
    func run(_ call: AgentToolsCore.Call, goOn: () -> Bool = { true }) async -> AgentToolsCore.ToolOutcome {
        switch PendantHIDCore.wireCommand(for: call) {
        case .failure(let err):
            return .refused(err.message)
        case .success(let cmd):
            do {
                if cmd.wire == "key cmd+h" {
                    try await goHome()
                    return AgentToolsCore.ToolOutcome(forModel: "Done via offline HID pendant: went to the Home Screen.",
                                                      shown: "🖱 Went to the Home Screen", needsAnswer: false)
                }
                if !cmd.wire.hasPrefix("media ") { homeAt = nil }   // still on the Home Screen after "volume up"
                var reply = PendantHIDCore.Reply(id: 0, ok: false, detail: "nothing to send")
                for piece in PendantHIDCore.strokes(cmd.wire).flatMap(PendantHIDCore.pieces) {
                    if piece.hasPrefix("wait ") {
                        try? await Task.sleep(for: .milliseconds(Int(piece.dropFirst(5)) ?? 0))
                        continue
                    }
                    if piece.hasPrefix("type "), !goOn() { return .refused("switched off before all of it was typed") }
                    reply = try await send(piece)
                    if !reply.ok { break }
                }
                if reply.ok {
                    return AgentToolsCore.ToolOutcome(
                        forModel: "Done via offline HID pendant: \(cmd.summary).",
                        shown: "🖱 \(cmd.summary)",
                        needsAnswer: false
                    )
                } else {
                    return .refused(PendantHIDCore.problem(cmd.wire, "pendant returned: \(reply.detail)"))
                }
            } catch {
                let msg = (error as? PendantHIDCore.ValidationError)?.message ?? error.localizedDescription
                return .refused(PendantHIDCore.problem(cmd.wire, msg))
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
    /// (home flick, `cmd+space` to open Spotlight, type app name, `enter`).
    func openViaSpotlight(_ appName: String) async -> String {
        guard let clean = PendantHIDCore.typable(appName) else { return "The board cannot type this app's name." }
        do {
            if let at = homeAt, Date().timeIntervalSince(at) < 60 {} else {
                try await goHome()
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
            homeAt = nil
            // Still in this app: the name would be typed into the chat.
            guard UIApplication.shared.applicationState != .active else {
                return "The board did not leave this app. Is AssistiveTouch on?"
            }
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

    /// When the last command was a home flick. A second one from the Home Screen opens the App Switcher.
    private var homeAt: Date?

    /// The board's mouse needs AssistiveTouch, which only the owner turns on. iOS does not tell an app whether it is on
    /// (UIAccessibility.isAssistiveTouchRunning is always false outside Guided Access), so the settings page says it.
    private func goHome() async throws {
        try await steps(PendantHIDCore.homeFlick)
        homeAt = Date()
        RemoteSetupGuide.shared.strokeHome()
    }

    private func steps(_ wires: [String]) async throws {
        for step in wires {
            let r = try await send(step)
            if !r.ok { throw PendantHIDCore.ValidationError("Pendant error: \(r.detail)") }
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
        videoChar = nil
        loggedStatusOnce = false
        state = newState
        Self.isAvailable = false
        tell(presence.down(mayReturn: newState == .disconnected && UserDefaults.standard.bool(forKey: Self.autoConnectKey)))
        waitForReturn()
        let dropped = pending
        pending.removeAll()
        for (_, cont) in dropped {
            cont.resume(throwing: PendantHIDCore.ValidationError("Pendant disconnected."))
        }
    }

    private func tell(_ changed: Bool) {
        Self.isTold = presence.told
        if changed { onAvailabilityChanged?(presence.told) }
    }

    private func waitForReturn() {
        grace?.cancel()
        guard presence.waiting else { return }
        grace = Task {
            while presence.waiting {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                tell(presence.second())
            }
        }
    }

    private func consumeReplyChunk(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return }
        for reply in PendantHIDCore.replies(text) {
            pending.removeValue(forKey: reply.id)?.resume(returning: reply)
        }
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
        let forgotten = (error as? CBError)?.code == .peerRemovedPairingInformation
        Task { @MainActor in
            if forgotten { self.pairingLost = true }
            self.lastError = msg
            self.cleanupLink(newState: .disconnected)
            self.reconnect()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let forgotten = (error as? CBError)?.code == .peerRemovedPairingInformation
        let silent = (error as? CBError)?.code == .connectionTimeout
        Task { @MainActor in
            if forgotten { self.pairingLost = true }
            if silent { self.silences += 1 }
            if let error { self.lastError = error.localizedDescription }
            self.cleanupLink(newState: .disconnected)
            self.reconnect()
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
            if self.onVideo != nil, let c = chars.first(where: { $0.uuid == Self.videoCBUUID }) {
                self.videoChar = c
                peripheral.setNotifyValue(true, for: c)
            }
            guard !self.state.isConnected else { return }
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
                self.links += 1
                Self.isAvailable = true
                self.lastError = nil
                self.tell(self.presence.up())
                if self.videoChar == nil { self.findVideo() }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        let uuid = characteristic.uuid
        if uuid == Self.videoCBUUID {
            // The central's queue is the main one: straight through, so the chunks keep their order.
            MainActor.assumeIsolated { self.onVideo?(data) }
            return
        }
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
