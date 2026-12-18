import Foundation

/// The "app" section of the model list: the latest app version per install channel. Read on its own, so a bad or
/// missing app section never costs the model list, and the model list's checks ignore it.
public struct AppReleases: Codable, Equatable, Sendable {
    public struct Release: Codable, Equatable, Sendable {
        public var version: String
        public var notes: String
    }

    public var ios: Release?
    public var play: Release?
    public var github: Release?

    /// The app section of a models.json; a channel that is missing or not well formed is nil on its own.
    public static func parse(_ data: Data) -> AppReleases? {
        guard data.count <= ModelList.maxBytes,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let app = root["app"] as? [String: Any] else { return nil }
        func release(_ channel: String) -> Release? {
            guard let c = app[channel] as? [String: Any], let version = c["version"] as? String,
                  let notes = c["notes"] as? String, ModelList.versionParts(version) != nil, notes.hasPrefix("https://")
            else { return nil }
            return Release(version: version, notes: notes)
        }
        return AppReleases(ios: release("ios"), play: release("play"), github: release("github"))
    }
}

/// When the app shows "LocalFrontier X is out", and where Update goes.
public enum AppUpdate {
    /// The version to tell about, or nil: only a newer version than the one running, only while the setting is
    /// on, and not one the user already said "Not now" to.
    public static func offer(latest: String?, running: String, dismissed: String?, enabled: Bool) -> String? {
        guard enabled, let latest, let order = ModelList.compare(latest, running), order > 0 else { return nil }
        return latest == dismissed ? nil : latest
    }

    public enum Store: Equatable, Sendable { case appStore, testFlight }

    /// A TestFlight install has a sandbox receipt; an App Store install does not.
    public static func store(receiptURL: URL?) -> Store {
        receiptURL?.lastPathComponent == "sandboxReceipt" ? .testFlight : .appStore
    }

    public static let appID = "6845725343"

    public static func updateURL(_ store: Store) -> URL {
        switch store {
        case .appStore: return URL(string: "https://apps.apple.com/app/id\(appID)")!
        case .testFlight: return URL(string: "itms-beta://beta.itunes.apple.com/v1/app/\(appID)")!
        }
    }
}
