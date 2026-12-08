import Foundation

/// What the app downloads for one model: where it comes from, under which licence, and every file with its size
/// and sha256. Written by scripts/make_manifest.py and bundled as Resources/Models/<family>.manifest.json.
public struct ModelManifest: Codable, Equatable, Sendable {
    public struct License: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var url: String
    }

    public struct File: Codable, Equatable, Sendable {
        public var path: String
        public var size: Int64
        public var sha256: String
    }

    /// A file the engine needs under a second name. It is not downloaded: it is copied on the phone from `from`.
    public struct Copy: Codable, Equatable, Sendable {
        public var path: String
        public var from: String
    }

    public var schema: Int
    public var family: String
    public var name: String
    public var folder: String
    public var repo: String
    public var revision: String
    public var revisionSource: String?
    public var license: License
    public var attribution: [String]
    public var totalBytes: Int64
    public var hashCheck: [String: Int]?
    public var files: [File]
    public var copies: [Copy]?
    public var notes: [String]?

    public static let supportedSchema = 1

    public enum Problem: Error, Equatable, LocalizedError {
        case invalid(String)
        public var errorDescription: String? {
            switch self { case .invalid(let why): return "The model list in the app is not valid: \(why)" }
        }
    }

    public static func load(from url: URL) throws -> ModelManifest {
        try parse(Data(contentsOf: url))
    }

    public static func parse(_ data: Data) throws -> ModelManifest {
        let manifest: ModelManifest
        do {
            manifest = try JSONDecoder().decode(ModelManifest.self, from: data)
        } catch {
            throw Problem.invalid("it could not be read")
        }
        try manifest.validate()
        return manifest
    }

    /// True when the revision is a full commit hash. The app only downloads from a pinned revision: a branch name
    /// could change under the hashes in this manifest.
    public var isPinned: Bool { Self.isHex(revision, count: 40) }

    public var copyList: [Copy] { copies ?? [] }

    /// Bytes the finished folder takes: the downloaded files plus the copies made from them.
    public var bytesOnDisk: Int64 {
        let sizes = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.size) })
        return totalBytes + copyList.reduce(0) { $0 + (sizes[$1.from] ?? 0) }
    }

    public func validate() throws {
        guard schema == Self.supportedSchema else { throw Problem.invalid("unknown format \(schema)") }
        guard Self.isSafeComponent(folder), !folder.hasSuffix(ModelStore.partialSuffix) else {
            throw Problem.invalid("bad folder name")
        }
        let repoParts = repo.split(separator: "/", omittingEmptySubsequences: false)
        guard repoParts.count == 2, repoParts.allSatisfy({ Self.isSafeComponent(String($0)) }) else {
            throw Problem.invalid("bad repo id")
        }
        guard !revision.isEmpty, Self.isSafeComponent(revision) else { throw Problem.invalid("bad revision") }
        guard !files.isEmpty else { throw Problem.invalid("no files") }
        var seen = Set<String>()
        var sum: Int64 = 0
        for file in files {
            guard Self.isSafePath(file.path) else { throw Problem.invalid("bad path \(file.path)") }
            guard seen.insert(file.path).inserted else { throw Problem.invalid("\(file.path) is listed twice") }
            guard file.size >= 0 else { throw Problem.invalid("bad size for \(file.path)") }
            guard Self.isHex(file.sha256, count: 64) else { throw Problem.invalid("bad sha256 for \(file.path)") }
            sum += file.size
        }
        guard sum == totalBytes else { throw Problem.invalid("the sizes do not add up to the total") }
        for copy in copyList {
            guard Self.isSafePath(copy.path) else { throw Problem.invalid("bad path \(copy.path)") }
            guard files.contains(where: { $0.path == copy.from }) else {
                throw Problem.invalid("\(copy.path) is a copy of a file that is not listed")
            }
            guard seen.insert(copy.path).inserted else { throw Problem.invalid("\(copy.path) is listed twice") }
        }
    }

    /// `<base>/<repo>/resolve/<revision>/<path>`, each part percent-encoded.
    public func url(for file: File, base: URL) -> URL {
        var url = base
        for part in repo.split(separator: "/") { url.appendPathComponent(String(part)) }
        url.appendPathComponent("resolve")
        url.appendPathComponent(revision)
        for part in file.path.split(separator: "/") { url.appendPathComponent(String(part)) }
        return url
    }

    static func isHex(_ s: String, count: Int) -> Bool {
        s.utf8.count == count && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    /// One path component that cannot leave its directory and does not collide with the downloader's own names.
    static func isSafeComponent(_ s: String) -> Bool {
        guard !s.isEmpty, s != ".", s != "..", s.utf8.count <= 200 else { return false }
        guard !s.hasPrefix(ModelStore.privatePrefix), !s.hasSuffix(ModelStore.partSuffix) else { return false }
        return !s.unicodeScalars.contains { $0 == "/" || $0 == "\\" || $0 == ":" || $0.value < 32 || $0.value == 127 }
    }

    static func isSafePath(_ s: String) -> Bool {
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.count <= 8 && parts.allSatisfy { isSafeComponent(String($0)) }
    }
}
