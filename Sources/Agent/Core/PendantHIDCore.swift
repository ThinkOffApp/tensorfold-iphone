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

    static let allowedKeys: Set<String> = [
        "return", "enter", "escape", "esc", "backspace", "tab", "space",
        "up", "down", "left", "right",
        "eject", "cmd+h", "cmd+space", "cmd+c", "cmd+v", "cmd+x", "cmd+a", "cmd+z", "cmd+shift+z",
        "cmd+tab", "cmd+w", "cmd+l", "cmd+f", "cmd+t", "cmd+r", "cmd+shift+t", "cmd+[", "cmd+]",
        "ctrl+tab", "ctrl+shift+tab", "shift+tab", "alt+backspace"
    ]
    /// These are no keys of the board's keyboard but its "media" command.
    private static let mediaKeys = ["volup": "volup", "voldown": "voldown", "mute": "mute", "playpause": "play"]

    static let typeLimit = 1000, cannotType = "The board has no key for a letter or sign in this text."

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
        case "double_click":
            return .success(Command(wire: "double click", summary: "Clicked twice"))
        case "long_press":
            return .success(Command(wire: "long press", summary: "Pressed for a moment"))
        case "back":
            return .success(Command(wire: "back", summary: "Went back"))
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
            guard raw.contains(where: { !$0.isWhitespace }) else {
                return .failure(ValidationError("type requires non-empty text."))
            }
            guard let clean = typable(raw) else {
                return .failure(ValidationError(cannotType))
            }
            // Never only a part of it: an "enter" that follows would send half a message.
            guard clean.count <= typeLimit else { return .failure(ValidationError("This text is too long to type at once.")) }
            return .success(Command(wire: "type \(clean)", summary: "Typed \"\(clean)\""))
        case "key":
            let rawCombo = call.arg("text").lowercased()
            if let word = mediaKeys[rawCombo], let cmd = mediaCommand(word) { return .success(cmd) }
            guard allowedKeys.contains(rawCombo) else {
                return .failure(ValidationError("Unsupported key '\(rawCombo)'."))
            }
            // `hid_bridge.ino` expects "enter" and "esc" (not "return"/"escape").
            let wireCombo = rawCombo == "return" ? "enter" : (rawCombo == "escape" ? "esc" : rawCombo)
            return .success(Command(wire: "key \(wireCombo)", summary: "Pressed key \(wireCombo)"))
        case "media":
            guard let cmd = mediaCommand(call.arg("text").lowercased()) else {
                return .failure(ValidationError("media knows volup, voldown, mute, play, next and prev."))
            }
            return .success(cmd)
        case "show":
            let what = call.arg("text").lowercased()
            guard let said = ["apps": "Opened the app switcher", "notifications": "Opened the notifications", "controls": "Opened Control Center", "close": "Closed it"][what] else {
                return .failure(ValidationError("show knows apps, notifications, controls and close."))
            }
            return .success(Command(wire: "show \(what)", summary: said))
        default:
            return .failure(ValidationError("Unknown action '\(action)'. Use move, click, flick, scroll, type, key, home, or reset."))
        }
    }

    /// Match a direct short voice or text command (e.g. "scroll up", "move cursor right", "click", "type hello")
    /// into a `phone_control` call so it goes straight to the Allow confirmation card instead of waiting on a
    /// model turn or being hijacked by prior chat history.
    public static func directCall(for raw: String) -> AgentToolsCore.Call? {
        let trimmed = withoutLead(raw)

        // "type <text>" preserves original casing of <text>. In the chat it is taken literally, with "and press enter".
        if trimmed.lowercased().hasPrefix("type ") {
            let body = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty, !isTypeTalk(body) else { return nil }
            return AgentToolsCore.Call(name: toolName, args: ["action": "type", "text": body])
        }

        // "Cancel" and "Another app" in the chat are answers to the model.
        guard !isBare(commandWords(raw)), let call = boardCall(for: raw), call.arg("text") != "backspace" else { return nil }
        return call
    }

    /// The short commands, all but "type".
    private static func boardCall(for raw: String) -> AgentToolsCore.Call? {
        let words = commandWords(raw), norm = words.joined(separator: " ")
        if let screen = systemScreen(norm) { return AgentToolsCore.Call(name: toolName, args: ["action": "show", "text": screen]) }
        switch norm {
        case "pointer home", "cursor home", "move to top left":
            return AgentToolsCore.Call(name: toolName, args: ["action": "home"])
        case "spotlight", "open spotlight", "spotlight search", "open search":
            return AgentToolsCore.Call(name: toolName, args: ["action": "key", "text": "cmd+space"])
        case "reset pendant", "reset the pendant", "release all inputs":
            return AgentToolsCore.Call(name: toolName, args: ["action": "reset"])
        default:
            // Every way ChatScroll knows, too: what the chat cannot scroll itself must not become a question for the model.
            return media(words) ?? motion(words) ?? press(words)
        }
    }

    /// Match `"open <App>"`, `"launch <App>"`, `"switch to <App>"` for Spotlight launch over the HID pendant
    /// when `AgentToolsCore.openApp` has no direct URL scheme for it.
    public static func directOpenAppName(for raw: String) -> String? {
        if case .open(let app)? = openOrder(raw) { return app }
        return nil
    }

    /// What a spoken line means while Voice Remote listens behind other apps: a command for the board, an app to open,
    /// the end, or nil. Everything that is not clearly a command is nil and is dropped, so talk in the room does nothing.
    public enum RemoteOrder: Equatable {
        case tool(AgentToolsCore.Call), open(String), stop
        case tap(RemoteTap.Order)   // a button by its name; remoteOrder never gives it, RemoteTapper has to look at the screen
        /// Look this up in the named browser; nil: in the one that is open, else in Safari.
        case search(String, in: String?)
        /// "Type hello and press enter".
        case typeAndEnter(String)
        /// One page back in the browser, else the swipe from the left edge.
        case back
        /// A key that means what was said only in a browser: cmd+r is Reply in Mail.
        case page(String)
        case erase(Erase)
        /// A command of a word or two that is also an answer: "Cancel", "Next page", "Another app".
        case bare(AgentToolsCore.Call)
        /// Only in text the remote has just typed or selected itself: "Enter" alone, "press delete", "cut this".
        case inText(AgentToolsCore.Call)
        /// The app answers aloud; the board has nothing to do.
        case answer(Answer)
        /// Flashlight, Wi-Fi or brightness, through the owner's shortcut. VoiceRemote makes it of an `answer`.
        case flip(RemoteSwitch)

        /// Said to the chat, "search for …" without a browser's name, "delete that", "copy this", "go back" and "cancel" are about the chat.
        /// "What time is it" is a question for it as well.
        public var isForTheChat: Bool {
            switch self {
            case .search(_, in: nil), .page, .erase, .back, .bare, .inText, .answer, .flip: return true
            case .tool(let call): return ["cmd+a", "cmd+c", "cmd+v", "cmd+z", "cmd+shift+z"].contains(call.arg("text")) && call.arg("action") == "key"
            default: return false
            }
        }
    }

    public static func remoteOrder(for raw: String) -> RemoteOrder? {
        let said = withoutLead(raw)
        if parts("^(type)(?:[\\s.,:]|$)", said) != nil { return typeOrder(said) }
        let words = commandWords(raw)
        if isStop(words) { return .stop }
        if let what = question(words) { return .answer(what) }
        if let order = pageOrder(words) { return order == .back && isAskedOfSomebody(raw) ? nil : order }
        if let call = boardCall(for: raw) {
            if call.arg("text") == "backspace" || call.arg("text") == "enter" && isBare(words) { return .inText(call) }
            return isBare(words) ? .bare(call) : .tool(call)
        }
        // "localfrontier dot app" is an address.
        let raw = raw.replacingOccurrences(of: "(?<=[A-Za-z0-9])\\s+dot\\s+(?=(?:app|com|io|org|net|fi|de|eu|dev|ai)\\b)", with: ".", options: [.regularExpression, .caseInsensitive])
        if let text = searchText(raw), let search = searchOrder(text) { return placed(search) }
        return openOrder(raw)
    }

    /// Leaves the app in front the way a finger does: from the bottom left corner to the home bar, past the edge, one
    /// fast flick up, then the pointer waits in the middle, where "scroll down" reaches the page. iPhone apps such as
    /// Settings ignore the board's cmd+h and cmd+space (localfrontier-hid's changelog; a tester's Duo, 22 Dec 2026).
    /// 900 is about 85% of the tallest iPhone screen in the board's units; more only stops at the top edge.
    public static let homeFlick = ["home down", "move 200 0 40", "move 0 80 40", "flick 0 -900 40", "move 0 400 40"]

    /// What is sent for one command. A swipe always begins inside the window, whatever the pointer did before: pointers left
    /// at the top edge turned "swipe down" into Control Center (a tester's Duo, 27 Dec 2026). "Scroll" is the same stroke,
    /// because iOS moves a page 3 points for the board's mouse wheel, and against the direction asked for; a stroke of 300
    /// moves it about 540. The start is counted from an edge, since the size of the screen in the board's units is unknown:
    /// up and sideways from the bottom, down from the top. "wait MS" is for this app, not for the board.
    public static func strokes(_ wire: String) -> [String] {
        let w = wire.split(separator: " ").map(String.init)
        func stroke(_ dx: Int, _ dy: Int) -> [String] {
            (dy > 0 && dy >= abs(dx) ? ["home", "move 200 200 40"] : ["home down", "move 200 -\(dy == 0 ? 300 : 180) 40"]) + ["flick \(dx) \(dy)"]
        }
        if w.count == 3, w[0] == "flick", let dx = Int(w[1]), let dy = Int(w[2]) { return stroke(dx, dy) }
        if w.count == 3, w[0] == "scroll", let dy = Int(w[1]), let dx = Int(w[2]), dy != 0 || dx != 0 {
            // "Scroll down" is 5 steps of the wheel, "scroll down more" 10: one stroke for each 5, four at most.
            let sideways = abs(dx) > abs(dy), steps = sideways ? dx : dy
            let one = sideways ? stroke(steps > 0 ? -180 : 180, 0) : stroke(0, steps > 0 ? 300 : -300)
            return Array(repeating: one, count: min(4, (abs(steps) + 4) / 5)).flatMap { $0 }
        }
        switch wire {
        // From the home bar a third of the way up, and rest there. The board lets go by itself if the release is lost.
        case "show apps": return ["home down", "move 200 0 40", "move 0 80 40", "press_for 3000", "move 0 -350 20", "wait 700", "release"]
        case "show notifications": return ["home", "move 200 0 40", "move 0 -80 40", "flick 0 500 40"]
        case "show controls": return ["home", "move 0 200 40", "move 2000 0 40", "move 0 -400 40", "flick 0 500 40"]
        // The same flick closes a panel. It is not "go home": the app behind the panel is in front again.
        case "show close": return homeFlick
        // Starts at the edge itself: a "swipe right" inside the window is no way back in every app. As high as the other
        // strokes sideways, which is inside the window also when the iPhone lies on its side.
        case "back": return ["home down", "move 0 -300 40", "flick 400 0 40"]
        case "double click": return ["click", "click"]
        // The board lets go by itself; nothing may move the pointer before that.
        case "long press": return ["press_for 900", "wait 1000"]
        default: return [wire]
        }
    }

    /// The system's own screens, by the names people say. Nobody has to know what Apple calls them.
    static func systemScreen(_ words: String) -> String? {
        if words == "swipe down from the top" { return "notifications" }
        var w = words.split(separator: " ").map(String.init)
        let leads = [["go", "back", "to"], ["go", "to"], ["switch", "to"], ["bring", "up"], ["pull", "down"], ["open", "up"], ["open"], ["show"], ["launch"], ["view"], ["see"], ["check"]]
        if let lead = leads.first(where: { w.count > $0.count && w.starts(with: $0) }) { w.removeFirst(lead.count) }
        while let first = w.first, ["me", "the", "my", "all"].contains(first), w.count > 1 { w.removeFirst() }
        let last = w.last ?? ""
        if ["notification", "notifications"].contains(w.first), w.count == 1 || w.count == 2 && ["center", "centre", "tab", "panel", "bar", "screen", "shade", "drawer"].contains(last) {
            return "notifications"
        }
        // "Sensor" and "enter" are how the recognizer writes "center".
        if ["control", "controls"].contains(w.first), w.count == 2 && ["center", "centre", "panel", "sensor", "enter"].contains(last) || w == ["controls"] { return "controls" }
        switch w.joined(separator: " ") {
        case "app switcher", "app switcher view", "apps switcher", "task switcher", "switch apps", "switch app", "switch the app", "switch between apps", "change app",
             "open apps", "recent apps", "running apps", "app overview", "apps", "multitasking", "another app", "next app", "last app", "previous app",
             "app switch", "apps witcher", "up switcher", "app switzer": return "apps"
        case "no locations": return "notifications"
        case "quick settings", "quick setting", "top tab", "top settings", "upper settings", "top panel": return "controls"
        default: return nil
        }
    }

    /// The board stops typing after 4 seconds: a long text goes in pieces of about 16 characters. It trims each line,
    /// so a piece never starts or ends with a space.
    public static func pieces(_ wire: String) -> [String] {
        guard wire.hasPrefix("type ") else { return [wire] }
        let t = Array(wire.dropFirst(5))
        func cut(_ at: Int) -> Bool { at == t.count || (t[at] != " " && t[at - 1] != " ") }
        var out: [String] = [], i = 0
        while i < t.count {
            var end = min(i + 16, t.count)
            while end > i, !cut(end) { end -= 1 }
            if end == i { end = min(i + 16, t.count); while !cut(end) { end += 1 } }
            out.append("type " + String(t[i..<end]))
            i = end
        }
        return out
    }

    /// The answers in one packet. The board also sends its own log lines ("blog …") here, the first right after a new
    /// phone connects: they are left out and never joined to the next answer (RedMagic, 22 Dec 2026).
    public static func replies(_ packet: String) -> [Reply] {
        packet.split(separator: "\n").compactMap { parseReply(String($0)) }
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

    /// What the chat knows of the link. The board restarts on purpose, into and out of its camera mode, and every change
    /// told makes the model load again: a lost link that may come back is told only when it stays away.
    public struct Presence: Sendable {
        /// Longer than the board's restart and the app's wait for it.
        public static let graceSeconds = 30

        /// The last thing told: the pendant is there, or not.
        public private(set) var told = false
        /// Seconds since the link was lost and not yet told; nil otherwise.
        private var away: Int?

        public init() {}

        public var waiting: Bool { away != nil }

        // Each returns whether the chat has to be told now.

        public mutating func up() -> Bool {
            away = nil
            defer { told = true }
            return !told
        }

        public mutating func down(mayReturn: Bool) -> Bool {
            guard told else { return false }
            if mayReturn {
                away = away ?? 0
                return false
            }
            away = nil
            told = false
            return true
        }

        /// One second has passed. Seconds are counted, not read off a clock: time asleep in the background is no absence.
        public mutating func second() -> Bool {
            guard let away else { return false }
            guard away + 1 >= Self.graceSeconds else { self.away = away + 1; return false }
            return down(mayReturn: false)
        }
    }

    private static func parseInt(_ raw: String, defaultZero: Bool) -> Int? {
        if raw.isEmpty { return defaultZero ? 0 : nil }
        if let i = Int(raw) { return i }
        if let d = Double(raw), d.isFinite { return Int(max(-100_000, min(100_000, d.rounded()))) }   // Int() of 1e300 would crash
        return nil
    }
}
