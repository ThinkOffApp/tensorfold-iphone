import Foundation

/// Finds out at the next start that iOS closed the app soon after a model loaded, and picks a smaller expert cache.
/// An 8 GB iPhone 16 Pro Max closed by itself at 4.0 GB a few seconds after each start, and stayed open at 1.5 GB
/// (GitHub, 25 Dec 2026): its owner had to be quicker than the crash to change the setting.
/// The mark is set before a load and taken away when the app is left or has run on for `calmSeconds`.
public enum LoadGuard {
    public static let key = "tf.loadGuard"
    public static let calmSeconds: TimeInterval = 90
    /// Never made smaller than this: below it the answers get much slower, and memory is hardly the reason any more.
    public static let leastMB = 1024

    public static func begin(_ family: String, cacheMB: Int, build: String, in defaults: UserDefaults) {
        defaults.set("\(family)|\(cacheMB)|\(build)", forKey: key)
    }

    public static func end(in defaults: UserDefaults) { defaults.removeObject(forKey: key) }

    /// What was loading, or had just loaded, when the last run ended without being left. Asked once, at the start.
    /// Another build means an update closed the app.
    public static func takeLast(build: String, in defaults: UserDefaults) -> (family: String, cacheMB: Int)? {
        defer { end(in: defaults) }
        let parts = (defaults.string(forKey: key) ?? "").split(separator: "|")
        guard parts.count == 3, parts[2] == build, let mb = Int(parts[1]) else { return nil }
        return (String(parts[0]), mb)
    }

    /// The next smaller size the settings offer, or nil when there is none.
    public static func smaller(than cacheMB: Int, choices: [Int]) -> Int? {
        choices.filter { $0 < cacheMB && $0 >= leastMB }.max()
    }
}
