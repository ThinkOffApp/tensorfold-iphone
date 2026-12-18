import Foundation

/// The model list the app fetches at start (https://models.localfrontier.app/models.json): one entry per model with
/// the full manifest inline, built by the models site's tools/make_models_json.py from the same manifests the app
/// bundles. It can only point a model the app already knows at other files; downloads still come from Hugging Face
/// with every sha256 checked, and a model already on the phone is never taken away (see `choose`).
public struct ModelList: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        /// The app's model family (`ModelFamily.rawValue`), which also names the engine that runs it.
        public var family: String
        /// Lowest app version, per platform ("ios", "android"), that may use this entry. No key: not for that platform.
        public var minAppVersion: [String: String]
        public var manifest: ModelManifest
    }

    public var schema: Int
    public var generatedAt: String
    public var models: [Entry]

    public static let supportedSchema = 1
    public static let platform = "ios"
    /// A list larger than this is not a model list.
    public static let maxBytes = 2 << 20

    public static func parse(_ data: Data) throws -> ModelList {
        guard data.count <= maxBytes else { throw ModelManifest.Problem.invalid("the model list is too large") }
        let list: ModelList
        do {
            list = try JSONDecoder().decode(ModelList.self, from: data)
        } catch {
            throw ModelManifest.Problem.invalid("the model list could not be read")
        }
        try list.validate()
        return list
    }

    /// Every entry must be well formed, or the whole list is refused: a half-good list is a broken publish.
    public func validate() throws {
        guard schema == Self.supportedSchema else { throw ModelManifest.Problem.invalid("unknown list format \(schema)") }
        var ids = Set<String>()
        for entry in models {
            guard !entry.id.isEmpty, ids.insert(entry.id).inserted else {
                throw ModelManifest.Problem.invalid("entry id \(entry.id) is empty or used twice")
            }
            guard !entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ModelManifest.Problem.invalid("\(entry.id) has no name")
            }
            guard entry.family == entry.manifest.family else {
                throw ModelManifest.Problem.invalid("\(entry.id) is not the family of its manifest")
            }
            guard !entry.minAppVersion.isEmpty, entry.minAppVersion.values.allSatisfy({ Self.versionParts($0) != nil }) else {
                throw ModelManifest.Problem.invalid("\(entry.id) has a bad minAppVersion")
            }
            try entry.manifest.validate()
            guard entry.manifest.isPinned else { throw ModelManifest.Problem.invalid("\(entry.id) is not pinned") }
            guard entry.manifest.files.allSatisfy({ $0.size > 0 }) else {
                throw ModelManifest.Problem.invalid("\(entry.id) lists an empty file")
            }
        }
    }

    /// The manifest of the first entry per family that this app may use: its version is at least the entry's
    /// minimum for `platform`, and it has the engine (`families`).
    public func usable(appVersion: String, families: Set<String>, platform: String = ModelList.platform) -> [String: ModelManifest] {
        var out: [String: ModelManifest] = [:]
        for entry in models where out[entry.family] == nil && families.contains(entry.family) {
            guard let min = entry.minAppVersion[platform], let order = Self.compare(appVersion, min), order >= 0 else { continue }
            out[entry.family] = entry.manifest
        }
        return out
    }

    /// The manifest one family is downloaded and checked with.
    ///
    /// When anything of the model is on the phone (installed, or a download under way), the first of the kept,
    /// bundled and listed manifests that matches it wins, and failing that the kept one or the bundled one: a new
    /// list never strands a model or a half-finished download. With nothing on the phone the list wins, then the
    /// bundled manifest. `kept` is the app's saved copy of the list's manifest it chose last time.
    public static func choose(bundled: ModelManifest?, kept: ModelManifest?, listed: ModelManifest?, onDisk: Bool,
                              matches: (ModelManifest) -> Bool) -> ModelManifest? {
        // A manifest that another one updates (the same files, some now from their own source) is out: its files
        // match an old folder by size, and picking it would keep that folder on the old files for good.
        let all = [kept, bundled, listed].compactMap { $0 }
        func current(_ m: ModelManifest?) -> ModelManifest? {
            guard let m, !all.contains(where: { $0.updatesSourcedFiles(of: m) }) else { return nil }
            return m
        }
        let kept = current(kept), bundled = current(bundled), listed = current(listed)
        guard onDisk else { return listed ?? bundled }
        for m in [kept, bundled, listed].compactMap({ $0 }) where matches(m) { return m }
        return kept ?? bundled ?? listed
    }

    /// The family a Qwen4 from the user's own model list gets on the phone: a second model beside the app's, run by
    /// the same engine. Its folder's receipt says so, since its files can have the very same names and sizes.
    public static let listedQwen4 = "qwen4-listed"

    /// The Qwen4 this list offers as that second model, or nil: the first usable entry that is not the app's own
    /// model (same repo). A folder name the app's models use gets a name of its own.
    public func listedModel(appVersion: String, own: [ModelManifest], platform: String = ModelList.platform) -> ModelManifest? {
        for entry in models where entry.family == "qwen4" || entry.family == Self.listedQwen4 {
            guard let min = entry.minAppVersion[platform], let order = Self.compare(appVersion, min), order >= 0,
                  !own.contains(where: { $0.repo == entry.manifest.repo }) else { continue }
            var m = entry.manifest
            m.family = Self.listedQwen4
            m.name = entry.name
            if own.contains(where: { $0.folder.lowercased() == m.folder.lowercased() }) { m.folder += "-listed" }
            return m
        }
        return nil
    }

    public enum AddressProblem: Error, Equatable, LocalizedError {
        case notAnAddress, notSecure
        public var errorDescription: String? {
            switch self {
            case .notAnAddress: return "That does not look like a web address."
            case .notSecure: return "The address has to start with https://"
            }
        }
    }

    /// What the user typed as a list address: "https://" is added when it is missing, anything but https refused.
    public static func address(_ typed: String) throws -> URL {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let host = url.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix("."),
              url.user == nil, url.password == nil else { throw AddressProblem.notAnAddress }
        guard url.scheme?.lowercased() == "https" else { throw AddressProblem.notSecure }
        return url
    }

    /// Dotted whole numbers, at most four ("0.4.5"); nil for anything else.
    static func versionParts(_ s: String) -> [Int]? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var out: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.utf8.count <= 6, p.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let n = Int(p) else { return nil }
            out.append(n)
        }
        return out
    }

    /// Negative, zero or positive as `a` is below, equal to or above `b`; nil when either is not a version.
    public static func compare(_ a: String, _ b: String) -> Int? {
        guard var x = versionParts(a), var y = versionParts(b) else { return nil }
        while x.count < y.count { x.append(0) }
        while y.count < x.count { y.append(0) }
        for (p, q) in zip(x, y) where p != q { return p < q ? -1 : 1 }
        return 0
    }
}
