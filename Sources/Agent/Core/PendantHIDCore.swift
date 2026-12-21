import Foundation

/// Pure, testable protocol and validation layer for the offline LocalFrontier BLE HID pendant
/// (ESP32-S3 running MIT `hid_bridge` firmware). Zero network, zero cloud.
public enum PendantHIDCore {
    /// GATT service & characteristic UUIDs from `docs/ble-protocol.md`.
    public static let serviceUUID = "6E400001-A9E8-4B1B-9C39-6D6F8A3C0000"
    public static let cmdUUID     = "6E400001-A9E8-4B1B-9C39-6D6F8A3C0001"
    public static let replyUUID   = "6E400001-A9E8-4B1B-9C39-6D6F8A3C0002"
    public static let statusUUID  = "6E400001-A9E8-4B1B-9C39-6D6F8A3C0003"

    /// Tool name exposed to the on-device model when a pendant is connected.
    public static let toolName = "phone_control"

    /// Compact tool definition appended to `AgentToolsCore.systemBlock` only while the pendant is connected.
    public static let toolLines = """
    phone_control: action (move, click, flick, scroll, type, key, home, reset), dx (optional int), dy (optional int), text (optional) — control this iPhone's pointer, scrolling, and keyboard via the connected Bluetooth HID pendant (use for any scroll/move/click/tap/swipe/type/key request; e.g. scroll up: action=scroll, dy=5; scroll down: action=scroll, dy=-5; move right: action=move, dx=120, dy=0)
    """

    public static func handles(_ name: String) -> Bool {
        name == toolName
    }

    public struct Command: Equatable, Sendable {
        public let wire: String
        public let summary: String

        public init(wire: String, summary: String) {
            self.wire = wire
            self.summary = summary
        }
    }

    public struct Reply: Equatable, Sendable {
        public let id: Int
        public let ok: Bool
        public let detail: String

        public init(id: Int, ok: Bool, detail: String) {
            self.id = id
            self.ok = ok
            self.detail = detail
        }
    }

    public struct ValidationError: Error, Equatable, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    private static let allowedKeys: Set<String> = [
        "return", "enter", "escape", "esc", "backspace", "tab", "space",
        "up", "down", "left", "right", "home", "end", "pageup", "pagedown",
        "eject", "cmd+h", "cmd+space", "cmd+c", "cmd+v", "cmd+x", "cmd+a", "cmd+z",
        "cmd+tab", "cmd+w", "cmd+l", "cmd+f", "volup", "voldown", "mute", "playpause"
    ]

    /// Validate an agent `phone_control` tool call into a safe `hid_bridge` wire command.
    public static func wireCommand(for call: AgentToolsCore.Call) -> Result<Command, ValidationError> {
        guard handles(call.name) else {
            return .failure(ValidationError("Unknown pendant tool '\(call.name)'."))
        }
        let action = call.arg("action").lowercased()
        switch action {
        case "ping":
            return .success(Command(wire: "ping", summary: "Pinged pendant"))
        case "home":
            let dir = call.arg("text").lowercased()
            if dir == "down" {
                return .success(Command(wire: "home down", summary: "Moved pointer to bottom-left corner"))
            }
            return .success(Command(wire: "home", summary: "Moved pointer to top-left corner"))
        case "reset":
            return .success(Command(wire: "reset", summary: "Released all pointer and keyboard inputs"))
        case "click", "tap":
            return .success(Command(wire: "click", summary: "Clicked at current pointer position"))
        case "move":
            guard let dx = parseInt(call.arg("dx"), defaultZero: call.arg("dx").isEmpty),
                  let dy = parseInt(call.arg("dy"), defaultZero: call.arg("dy").isEmpty) else {
                return .failure(ValidationError("move requires integer dx and dy."))
            }
            let cdx = max(-2000, min(2000, dx))
            let cdy = max(-2000, min(2000, dy))
            let dir = abs(cdx) >= abs(cdy) ? (cdx >= 0 ? "right" : "left") : (cdy >= 0 ? "down" : "up")
            return .success(Command(wire: "move \(cdx) \(cdy)", summary: "Move cursor \(dir)"))
        case "flick", "swipe":
            guard let dx = parseInt(call.arg("dx"), defaultZero: call.arg("dx").isEmpty),
                  let dy = parseInt(call.arg("dy"), defaultZero: call.arg("dy").isEmpty) else {
                return .failure(ValidationError("flick requires integer dx and dy."))
            }
            let cdx = max(-2000, min(2000, dx))
            let cdy = max(-2000, min(2000, dy))
            let dir = abs(cdx) >= abs(cdy) ? (cdx >= 0 ? "right" : "left") : (cdy >= 0 ? "down" : "up")
            return .success(Command(wire: "flick \(cdx) \(cdy)", summary: "Swipe \(dir)"))
        case "scroll":
            let dx = parseInt(call.arg("dx"), defaultZero: true) ?? 0
            guard let dy = parseInt(call.arg("dy"), defaultZero: false) else {
                return .failure(ValidationError("scroll requires integer dy."))
            }
            let cdx = max(-50, min(50, dx))
            let cdy = max(-50, min(50, dy))
            let dir = abs(cdy) >= abs(cdx) ? (cdy >= 0 ? "up" : "down") : (cdx >= 0 ? "right" : "left")
            return .success(Command(wire: "scroll \(cdy) \(cdx)", summary: "Scroll \(dir)"))
        case "type":
            let raw = call.arg("text")
            let clean = raw
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else {
                return .failure(ValidationError("type requires non-empty text."))
            }
            let clipped = String(clean.prefix(180))
            return .success(Command(wire: "type \(clipped)", summary: "Typed \"\(clipped)\""))
        case "key":
            let rawCombo = call.arg("text").lowercased()
            guard allowedKeys.contains(rawCombo) else {
                return .failure(ValidationError("Unsupported key '\(rawCombo)'."))
            }
            // `hid_bridge.ino` expects "enter" and "esc" (not "return"/"escape").
            let wireCombo = rawCombo == "return" ? "enter" : (rawCombo == "escape" ? "esc" : rawCombo)
            return .success(Command(wire: "key \(wireCombo)", summary: "Pressed key \(wireCombo)"))
        default:
            return .failure(ValidationError("Unknown action '\(action)'. Use move, click, flick, scroll, type, key, home, or reset."))
        }
    }

    /// Match a direct short voice or text command (e.g. "scroll up", "move cursor right", "click", "type hello")
    /// into a `phone_control` call so it goes straight to the Allow confirmation card instead of waiting on a
    /// model turn or being hijacked by prior chat history.
    public static func directCall(for raw: String) -> AgentToolsCore.Call? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        // "type <text>" preserves original casing of <text>.
        if lower.hasPrefix("type ") {
            let body = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            return AgentToolsCore.Call(name: toolName, args: ["action": "type", "text": body])
        }

        // Normalize punctuation and polite trailing words for short navigation commands.
        let kept = String(String.UnicodeScalarView(lower.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == " "
        }))
        var words = kept.split(separator: " ").map(String.init)
        while let first = words.first, ["please", "hey", "ok", "okay", "can", "you"].contains(first) { words.removeFirst() }
        while let last = words.last, ["please", "now", "thanks", "pendant"].contains(last) { words.removeLast() }
        let norm = words.joined(separator: " ")

        switch norm {
        case "scroll up", "scroll up a bit", "scroll up more":
            return AgentToolsCore.Call(name: toolName, args: ["action": "scroll", "dy": norm.hasSuffix("more") ? "10" : "5"])
        case "scroll down", "scroll down a bit", "scroll down more":
            return AgentToolsCore.Call(name: toolName, args: ["action": "scroll", "dy": norm.hasSuffix("more") ? "-10" : "-5"])
        case "scroll left":
            return AgentToolsCore.Call(name: toolName, args: ["action": "scroll", "dx": "-5", "dy": "0"])
        case "scroll right":
            return AgentToolsCore.Call(name: toolName, args: ["action": "scroll", "dx": "5", "dy": "0"])
        case "move up", "move cursor up", "move pointer up", "cursor up", "pointer up":
            return AgentToolsCore.Call(name: toolName, args: ["action": "move", "dx": "0", "dy": "-120"])
        case "move down", "move cursor down", "move pointer down", "cursor down", "pointer down":
            return AgentToolsCore.Call(name: toolName, args: ["action": "move", "dx": "0", "dy": "120"])
        case "move left", "move cursor left", "move pointer left", "cursor left", "pointer left":
            return AgentToolsCore.Call(name: toolName, args: ["action": "move", "dx": "-120", "dy": "0"])
        case "move right", "move cursor right", "move pointer right", "cursor right", "pointer right":
            return AgentToolsCore.Call(name: toolName, args: ["action": "move", "dx": "120", "dy": "0"])
        case "click", "tap", "click here", "tap here", "click it", "tap it", "left click":
            return AgentToolsCore.Call(name: toolName, args: ["action": "click"])
        case "swipe up", "flick up":
            return AgentToolsCore.Call(name: toolName, args: ["action": "flick", "dx": "0", "dy": "-300"])
        case "swipe down", "flick down":
            return AgentToolsCore.Call(name: toolName, args: ["action": "flick", "dx": "0", "dy": "300"])
        case "swipe left", "flick left":
            return AgentToolsCore.Call(name: toolName, args: ["action": "flick", "dx": "-300", "dy": "0"])
        case "swipe right", "flick right":
            return AgentToolsCore.Call(name: toolName, args: ["action": "flick", "dx": "300", "dy": "0"])
        case "pointer home", "cursor home", "move to top left":
            return AgentToolsCore.Call(name: toolName, args: ["action": "home"])
        case "go home", "home screen", "go to home screen", "press home":
            return AgentToolsCore.Call(name: toolName, args: ["action": "key", "text": "cmd+h"])
        case "spotlight", "open spotlight":
            return AgentToolsCore.Call(name: toolName, args: ["action": "key", "text": "cmd+space"])
        case "press enter", "hit enter", "press return", "hit return":
            return AgentToolsCore.Call(name: toolName, args: ["action": "key", "text": "enter"])
        case "press escape", "hit escape":
            return AgentToolsCore.Call(name: toolName, args: ["action": "key", "text": "esc"])
        case "volume up", "turn volume up":
            return AgentToolsCore.Call(name: toolName, args: ["action": "key", "text": "volup"])
        case "volume down", "turn volume down":
            return AgentToolsCore.Call(name: toolName, args: ["action": "key", "text": "voldown"])
        case "mute", "mute audio":
            return AgentToolsCore.Call(name: toolName, args: ["action": "key", "text": "mute"])
        case "play pause", "pause music", "play music":
            return AgentToolsCore.Call(name: toolName, args: ["action": "key", "text": "playpause"])
        case "reset pendant", "release all inputs":
            return AgentToolsCore.Call(name: toolName, args: ["action": "reset"])
        default:
            return nil
        }
    }

    /// Match `"open <App>"`, `"launch <App>"`, `"switch to <App>"` for Spotlight launch over the HID pendant
    /// when `AgentToolsCore.openApp` has no direct URL scheme for it.
    public static func directOpenAppName(for raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let lower = trimmed.lowercased()
        let prefixes = ["open ", "launch ", "switch to ", "go to ", "show ", "bring up "]
        var rest: String?
        for p in prefixes where lower.hasPrefix(p) {
            rest = String(trimmed.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        guard var app = rest, !app.isEmpty else { return nil }
        for lead in ["the ", "my "] where app.lowercased().hasPrefix(lead) {
            app = String(app.dropFirst(lead.count))
        }
        for tail in [" app", " please", " now"] where app.lowercased().hasSuffix(tail) {
            app = String(app.dropLast(tail.count))
        }
        app = app.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only short app names (1-3 words, no email/doc verbs like "open trading refund update").
        let words = app.split(separator: " ")
        guard !app.isEmpty, words.count <= 2, app.count <= 24 else { return nil }
        let skip: Set<String> = ["it", "that", "this", "the", "email", "mail", "message", "link", "file", "document", "chat", "pdf"]
        if words.contains(where: { skip.contains($0.lowercased()) }) { return nil }
        return app
    }

    /// Format a request line with a decimal request ID (`<id> <command>`).
    public static func encodeRequest(id: Int, command: String) -> String {
        "\(id) \(command)"
    }

    /// Parse a `<id> ok [detail]` or `<id> err <reason>` notification line from `reply`.
    public static func parseReply(_ line: String) -> Reply? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2, let id = Int(parts[0]) else { return nil }
        let status = parts[1].lowercased()
        let detail = parts.count >= 3 ? String(parts[2]) : ""
        if status == "ok" {
            return Reply(id: id, ok: true, detail: detail)
        }
        if status == "err" {
            return Reply(id: id, ok: false, detail: detail.isEmpty ? "pendant error" : detail)
        }
        return nil
    }

    /// Extract a short human-readable summary from the 1 Hz JSON `status` heartbeat.
    public static func parseStatusSummary(_ jsonData: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else { return nil }
        var bits: [String] = []
        if let up = obj["up"] as? Int {
            bits.append("up \(up / 1000)s")
        }
        if let heap = obj["heap"] as? Int {
            bits.append("\(heap / 1024) KB free")
        }
        if let ble = obj["ble"] as? [String: Any], let mtu = ble["mtu"] as? Int {
            bits.append("MTU \(mtu)")
        }
        return bits.isEmpty ? nil : bits.joined(separator: " · ")
    }

    private static func parseInt(_ raw: String, defaultZero: Bool) -> Int? {
        if raw.isEmpty { return defaultZero ? 0 : nil }
        if let i = Int(raw) { return i }
        if let d = Double(raw) { return Int(d.rounded()) }
        return nil
    }
}
