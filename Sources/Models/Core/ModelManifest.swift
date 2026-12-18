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
        /// Where this one file comes from when it is not the manifest's own repo: Qwen4's two shards that hold the
        /// MTP draft head, with Qwen's 8 Dec 2026 MTP update patched in, and the draft experts built from them, come
        /// from our own repo, the other shards from RadixArk. Both or neither, and the revision pinned.
        public var repo: String?
        public var revision: String?

        public init(path: String, size: Int64, sha256: String, repo: String? = nil, revision: String? = nil) {
            self.path = path; self.size = size; self.sha256 = sha256; self.repo = repo; self.revision = revision
        }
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
    /// Words this model's chats start with, after the app's own (a model from a list the user added). The app shows
    /// them on the Model list screen. Optional; older apps ignore it.
    public var instructions: String?
    public static let maxInstructions = 4000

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
    public var isPinned: Bool {
        Self.isHex(revision, count: 40) && files.allSatisfy { $0.revision.map { Self.isHex($0, count: 40) } ?? true }
    }

    public var copyList: [Copy] { copies ?? [] }

    /// The one file only the MTP draft head reads (the engine drafts only when it is beside the model). The two shards
    /// that came with it hold main-model weights as well and are the same as the older ones apart from the head's
    /// mtp.* tensors, so they only have to be there, at their size, for the model to run without the head.
    public static let draftHeadFile = "mtp_experts_nvfp4.safetensors"

    /// The only sourced files an older install may lack and still run: Qwen's 8 Dec 2026 draft-head update, whose two
    /// shards differ from the older ones only inside the mtp.* tensors (byte-compared). Any other file with its own
    /// source still has to be confirmed by the receipt before the model runs.
    public static let draftHeadRepo = "ThinkOff/Qwen4-35B-A3B-NVFP4-MTP-Dec8"
    public static let draftHeadPaths: Set<String> = ["model-00010-of-00011.safetensors", "model-00011-of-00011.safetensors",
                                                     draftHeadFile]

    /// True for a file the draft-head update may still have to bring in, while the model runs without the head.
    public func isDraftHeadUpdate(_ file: File) -> Bool {
        family == "qwen4" && file.repo == Self.draftHeadRepo && Self.draftHeadPaths.contains(file.path)
    }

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
        guard Self.isRepoID(repo) else { throw Problem.invalid("bad repo id") }
        guard !revision.isEmpty, Self.isSafeComponent(revision) else { throw Problem.invalid("bad revision") }
        guard !files.isEmpty else { throw Problem.invalid("no files") }
        guard (instructions ?? "").count <= Self.maxInstructions else { throw Problem.invalid("the instructions are too long") }
        var seen = Set<String>()
        var sum: Int64 = 0
        for file in files {
            guard Self.isSafePath(file.path) else { throw Problem.invalid("bad path \(file.path)") }
            guard seen.insert(file.path).inserted else { throw Problem.invalid("\(file.path) is listed twice") }
            guard file.size >= 0 else { throw Problem.invalid("bad size for \(file.path)") }
            guard Self.isHex(file.sha256, count: 64) else { throw Problem.invalid("bad sha256 for \(file.path)") }
            switch (file.repo, file.revision) {
            case (nil, nil): break
            case let (r?, v?):
                guard Self.isRepoID(r), Self.isHex(v, count: 40) else {
                    throw Problem.invalid("bad source for \(file.path)")
                }
            default: throw Problem.invalid("\(file.path) needs both its repo and its revision")
            }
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

    /// True when this manifest is `other` from before some of its files moved to their own source: every file of
    /// `other` is here at the same path and size, at least one that `other` takes from its repo now has its own
    /// source, none goes the other way, and any file added is sourced (Qwen4: the two draft-head shards, plus the
    /// draft experts on iPhone). Two manifests that both source a file are not ordered by this, so neither drops
    /// the other (codexmb, 15 Dec 2026). Sizes cannot see such an update.
    public func updatesSourcedFiles(of other: ModelManifest) -> Bool {
        guard self != other, family == other.family, folder == other.folder else { return false }
        let mine = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var moved = false
        for b in other.files {
            guard let a = mine[b.path], a.size == b.size else { return false }
            switch (a.repo, b.repo) {
            case (_?, nil): moved = true
            case (nil, nil): break
            default: if a != b { return false }
            }
        }
        let theirs = Set(other.files.map(\.path))
        for a in files where !theirs.contains(a.path) {
            guard a.repo != nil else { return false }
            moved = true
        }
        return moved
    }

    /// `<base>/<repo>/resolve/<revision>/<path>`, each part percent-encoded; the file's own repo and revision when
    /// it has them.
    public func url(for file: File, base: URL) -> URL {
        var url = base
        for part in (file.repo ?? repo).split(separator: "/") { url.appendPathComponent(String(part)) }
        url.appendPathComponent("resolve")
        url.appendPathComponent(file.revision ?? revision)
        for part in file.path.split(separator: "/") { url.appendPathComponent(String(part)) }
        return url
    }

    static func isRepoID(_ s: String) -> Bool {
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { isSafeComponent(String($0)) }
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
