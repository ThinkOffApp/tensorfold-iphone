import Foundation

/// "What's new" for a release: the same words as the release post (16 Dec 2026). It is read from
/// whats-new.json, the file the Android app carries too, and shows only when its version is the app's version.
public struct WhatsNewNotes: Decodable, Equatable, Sendable {
    public struct Item: Decodable, Equatable, Sendable {
        public let title: String
        public let text: String
    }

    public let version: String
    public let title: String
    public let items: [Item]

    public static func decode(_ data: Data) -> WhatsNewNotes? {
        guard let notes = try? JSONDecoder().decode(WhatsNewNotes.self, from: data), !notes.items.isEmpty else { return nil }
        return notes
    }
}

/// When the notes show: on the first three opens of each new version, unless the user says "Don't show again".
public enum WhatsNewGate {
    public static let opensToShow = 3

    public static func key(_ version: String) -> String { "tf.whatsNew.opens.\(version)" }

    /// Call once per app open. True when the notes should show this time; that open is then counted.
    public static func shouldShow(appVersion: String, notesVersion: String?, defaults: UserDefaults) -> Bool {
        guard let notesVersion, notesVersion == appVersion else { return false }
        let opens = defaults.integer(forKey: key(appVersion))
        guard opens < opensToShow else { return false }
        defaults.set(opens + 1, forKey: key(appVersion))
        return true
    }

    /// "Don't show again": not on the remaining opens of this version. A later version shows its own notes.
    public static func stop(appVersion: String, defaults: UserDefaults) {
        defaults.set(opensToShow, forKey: key(appVersion))
    }
}
