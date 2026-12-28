import Foundation

/// Flashlight, Wi-Fi and brightness by voice behind another app. iOS lets no app switch them from there, but its Shortcuts app
/// may: the board brings this app to the front, it starts our one shortcut, and that asks back what was said (RemoteSwitchIntent).
/// Tools/remote-shortcut/make.py makes the shortcut and knows the same words.
public enum RemoteSwitch: Equatable, Sendable {
    public enum Light: Equatable, Sendable { case up, down, to(Int) }
    case flashlight(Bool), wifi(Bool), brightness(Light)

    /// The shortcut's name in the owner's Shortcuts app.
    public static let shortcut = "LF Remote"

    private static let numbers = ["zero": 0, "ten": 10, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70,
                                  "eighty": 80, "ninety": 90, "hundred": 100, "one hundred": 100, "a hundred": 100, "half": 50,
                                  "max": 100, "maximum": 100, "full": 100, "minimum": 0, "lowest": 0]

    /// What to switch, for a sentence that `remoteOrder` or `otherOrder` already took for one of these; else nil.
    public static func order(for raw: String) -> RemoteSwitch? {
        let line = PendantHIDCore.commandWords(raw).joined(separator: " ")
        func has(_ pattern: String) -> Bool { line.range(of: "\\b(?:\(pattern))\\b", options: .regularExpression) != nil }
        let off = has("off|disable")
        if has("flashlight|flash light|torch") { return .flashlight(!off) }
        if has("wi ?fi") { return has("on|off|enable|disable") ? .wifi(!off) : nil }
        guard has("brightness|brighter|dimmer|darker|dim") else { return nil }
        if has("max|maximum|full|highest") { return .brightness(.to(100)) }
        if has("minimum|lowest") { return .brightness(.to(0)) }
        if let at = line.range(of: " to ") {
            let said = line[at.upperBound...].replacingOccurrences(of: " percent", with: "").trimmingCharacters(in: .whitespaces)
            guard let n = Int(said) ?? numbers[said], (0...100).contains(n) else { return nil }
            return .brightness(.to(n))
        }
        if has("up|increase|raise|brighter") { return .brightness(.up) }
        if has("down|lower|decrease|reduce|dim|dimmer|darker") { return .brightness(.down) }
        return nil
    }

    /// The word the shortcut compares: brightness in steps of ten. `now`: the screen's brightness, 0 to 1.
    public func word(now: Double) -> String {
        switch self {
        case .flashlight(let on): return "flashlight \(on ? "on" : "off")"
        case .wifi(let on): return "wifi \(on ? "on" : "off")"
        case .brightness(let light):
            let at = Int((now * 10).rounded())
            let to: Int
            switch light {
            case .up: to = at + 2
            case .down: to = at - 2
            case .to(let n): to = Int((Double(n) / 10).rounded())
            }
            return "brightness \(min(10, max(0, to)) * 10)"
        }
    }

    public var done: String {
        switch self {
        case .flashlight(let on): return "Flashlight \(on ? "on" : "off")"
        case .wifi(let on): return "Wi-Fi \(on ? "on" : "off")"
        case .brightness: return "Changed the brightness"
        }
    }

    /// What the shortcut may still ask for. A question that nobody came for is forgotten, so starting the shortcut by hand does nothing.
    public struct Waiting: Sendable {
        private var word: String?, until = Date.distantPast
        public private(set) var taken = false
        /// `first`: iOS asks the owner whether the shortcut may ask this app.
        public static let time: TimeInterval = 8, first: TimeInterval = 60
        public init() {}
        public mutating func put(_ word: String, for time: TimeInterval = Self.time, at now: Date = Date()) { (self.word, until, taken) = (word, now + time, false) }
        public mutating func take(at now: Date = Date()) -> String {
            defer { word = nil }
            guard let word, now < until else { return "nothing" }
            taken = true
            return word
        }
        public mutating func drop() { word = nil }
    }
}
