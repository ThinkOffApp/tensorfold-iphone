import Foundation

/// "iPhone" or "iPad", for the app's own words ("Your chats never leave this iPad"). Read from the hardware model, so
/// it needs no main actor; the Simulator gives the simulated model.
enum ThisDevice {
    static let name: String = {
        var id = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        if id.isEmpty {
            var s = utsname()
            uname(&s)
            id = withUnsafeBytes(of: &s.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        return id.hasPrefix("iPad") ? "iPad" : "iPhone"
    }()
}
