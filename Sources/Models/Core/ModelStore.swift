import CryptoKit
import Foundation

/// Streaming sha256 of a file. Reads a few megabytes at a time, so a 5 GB shard never sits in memory.
public enum FileHasher {
    /// Returns nil when `shouldStop` turned true before the end.
    public static func sha256Hex(of url: URL, chunkBytes: Int = 4 << 20, shouldStop: () -> Bool = { false }) throws -> String? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            if shouldStop() { return nil }
            let more: Bool = try autoreleasepool {
                guard let chunk = try handle.read(upToCount: chunkBytes), !chunk.isEmpty else { return false }
                hasher.update(data: chunk)
                return true
            }
            if !more { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// What the downloader remembers between launches, next to the files themselves.
public struct DownloadState: Codable, Equatable, Sendable {
    public var revision: String
    public var allowCellular: Bool
    public var paused: Bool
    public var message: String?

    public init(revision: String, allowCellular: Bool, paused: Bool, message: String? = nil) {
        self.revision = revision
        self.allowCellular = allowCellular
        self.paused = paused
        self.message = message
    }
}

/// Where the files of one model live while they are downloaded and after.
///
///     Documents/<folder>.partial/                 everything until the last file is verified
///         <path>.part                             a file being joined from its pieces
///         <path>                                  a file that passed its sha256 check
///         .tf-segments/<file>_<offset>_<n>.seg    a downloaded piece not joined yet
///         .tf-download.json                       DownloadState
///     Documents/<folder>/                         the finished model, after one rename
///
/// The state is the directory itself: nothing has to be remembered about a file that the file's own name and
/// size do not already say. All methods are synchronous; the downloader calls them from its one queue.
public struct ModelStore: Sendable {
    public static let partialSuffix = ".partial"
    public static let partSuffix = ".part"
    public static let privatePrefix = ".tf-"

    public let manifest: ModelManifest
    public let documents: URL

    public init(manifest: ModelManifest, documents: URL) {
        self.manifest = manifest
        self.documents = documents
    }

    public var finalDir: URL { documents.appendingPathComponent(manifest.folder, isDirectory: true) }
    public var partialDir: URL { documents.appendingPathComponent(manifest.folder + Self.partialSuffix, isDirectory: true) }
    var segmentsDir: URL { partialDir.appendingPathComponent(Self.privatePrefix + "segments", isDirectory: true) }
    var stateURL: URL { partialDir.appendingPathComponent(Self.privatePrefix + "download.json") }
    static let receiptName = privatePrefix + "model.json"

    private var fm: FileManager { FileManager.default }

    public func verifiedURL(_ index: Int) -> URL { partialDir.appendingPathComponent(manifest.files[index].path) }
    public func partURL(_ index: Int) -> URL { partialDir.appendingPathComponent(manifest.files[index].path + Self.partSuffix) }
    func segmentURL(_ index: Int, _ range: ByteRange) -> URL {
        segmentsDir.appendingPathComponent("\(index)_\(range.offset)_\(range.length).seg")
    }

    public var finalExists: Bool { isDirectory(finalDir) }
    /// Every manifest file is in the model folder at its size: a finished download or a complete copy. A folder
    /// without them (empty, cut short, another version) is not an installed model.
    public var finalComplete: Bool {
        isDirectory(finalDir) && manifest.files.allSatisfy { Self.size(of: finalDir.appendingPathComponent($0.path)) == $0.size }
            && Self.sourcedFilesConfirmed(dir: finalDir, manifest: manifest)
    }

    /// Files with their own source (see ModelManifest.File.repo) are as long as the files they replace, so a size
    /// cannot tell an old copy from the new one. They count only when the folder's receipt, written when a download
    /// finished with every file's sha256 checked, names their sha256. A folder without that (an older download, a
    /// copy by cable) is not complete: Download then hashes them once in reopenIncompleteFinal and fetches the old ones.
    public static func sourcedFilesConfirmed(dir: URL, manifest: ModelManifest) -> Bool {
        let sourced = manifest.files.filter { $0.repo != nil }
        guard !sourced.isEmpty else { return true }
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(receiptName)),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hashes = obj["sha256"] as? [String: String] else { return false }
        return sourced.allSatisfy { hashes[$0.path] == $0.sha256 }
    }

    /// The installed folder split in two: the main model (every file but the draft head's own, at its size: it runs
    /// without the head) and the draft head (every file with its own source at its size and named by the receipt).
    /// `updateBytes` is what an update downloads at most: the sourced files that are missing, of another size, or
    /// not vouched for. Nothing is read but sizes and the receipt.
    public struct DraftHead: Equatable, Sendable {
        public let mainOK: Bool
        public let updateBytes: Int64
        public var ready: Bool { updateBytes == 0 }
    }

    public static func draftHead(dir: URL, manifest: ModelManifest) -> DraftHead {
        var hashes: [String: String] = [:]
        if let data = try? Data(contentsOf: dir.appendingPathComponent(receiptName)),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            hashes = obj["sha256"] as? [String: String] ?? [:]
        }
        let pending = manifest.files.filter {
            $0.repo != nil && (hashes[$0.path] != $0.sha256 || size(of: dir.appendingPathComponent($0.path)) != $0.size)
        }
        // Only the known draft-head files may wait for the update; any other unconfirmed sourced file blocks the model.
        let blocking = pending.contains { !manifest.isDraftHeadUpdate($0) }
        return DraftHead(mainOK: !blocking && ModelCheck.sizes(dir: dir, manifest: manifest).mainProblems.isEmpty,
                         updateBytes: pending.filter { manifest.isDraftHeadUpdate($0) }.reduce(0) { $0 + $1.size })
    }
    public var partialExists: Bool { isDirectory(partialDir) }

    /// The folder's receipt says it holds the model from the user's own list (ModelList.listedQwen4).
    public static func isListedModel(dir: URL) -> Bool {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(receiptName)),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return obj["family"] as? String == ModelList.listedQwen4
    }

    // MARK: Files another model on the phone already has

    /// An installed model whose files may be the same as some of this one's.
    public struct Donor: Sendable {
        public let dir: URL
        public let manifest: ModelManifest
        public init(dir: URL, manifest: ModelManifest) { self.dir = dir; self.manifest = manifest }
    }

    /// For each file not here yet, the same file (by sha256 and size) in another installed model.
    public func shared(with donors: [Donor]) -> [Int: URL] {
        var found: [String: URL] = [:]
        for donor in donors {
            for file in donor.manifest.files where file.size > 0 {
                let url = donor.dir.appendingPathComponent(file.path)
                if found[file.sha256] == nil, Self.size(of: url) == file.size { found[file.sha256] = url }
            }
        }
        var out: [Int: URL] = [:]
        for (index, file) in manifest.files.enumerated() where !isVerified(index) && partSize(index) < file.size {
            out[index] = found[file.sha256]
        }
        return out
    }

    /// Takes those files as downloaded ones; each still has to pass its sha256 check. On the phone's file system a
    /// copy shares its blocks with the original, so it takes no space.
    public func takeShared(_ files: [Int: URL]) {
        for (index, from) in files {
            resetFile(index)
            let to = partURL(index)
            try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try fm.copyItem(at: from, to: to) } catch { try? fm.removeItem(at: to) }
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    static func size(of url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let n = attrs[.size] as? NSNumber else { return nil }
        return n.int64Value
    }

    /// Free bytes the system would let this app use on the volume holding `url`.
    public static func freeBytes(at url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe.deleteLastPathComponent()
        }
        #if os(iOS)
        if let n = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, n > 0 {
            return n
        }
        #endif
        if let n = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity {
            return Int64(n)
        }
        return nil
    }

    // MARK: State

    public func readState() -> DownloadState? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try? JSONDecoder().decode(DownloadState.self, from: data)
    }

    public func writeState(_ state: DownloadState) throws {
        try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
    }

    public func preparePartial() throws {
        try fm.createDirectory(at: segmentsDir, withIntermediateDirectories: true)
        Self.excludeFromBackup(partialDir)
    }

    public static func excludeFromBackup(_ url: URL) {
        var copy = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? copy.setResourceValues(values)
    }

    public static func isExcludedFromBackup(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) ?? false
    }

    // MARK: Files

    public func isVerified(_ index: Int) -> Bool {
        Self.size(of: verifiedURL(index)) == manifest.files[index].size
    }

    public func partSize(_ index: Int) -> Int64 { Self.size(of: partURL(index)) ?? 0 }

    /// Pieces on disk that are not joined yet, by file.
    public func segmentsOnDisk() -> [Int: [ByteRange]] {
        var out: [Int: [ByteRange]] = [:]
        let names = (try? fm.contentsOfDirectory(atPath: segmentsDir.path)) ?? []
        for name in names where name.hasSuffix(".seg") {
            let parts = name.dropLast(4).split(separator: "_")
            guard parts.count == 3, let index = Int(parts[0]), let offset = Int64(parts[1]), let length = Int64(parts[2]),
                  manifest.files.indices.contains(index), offset >= 0, length > 0,
                  // Checked without adding, so a crafted name cannot overflow offset + length (GitHub iPhone #10).
                  length <= manifest.files[index].size, offset <= manifest.files[index].size - length else {
                try? fm.removeItem(at: segmentsDir.appendingPathComponent(name))
                continue
            }
            let range = ByteRange(offset: offset, length: length)
            // A piece whose size is not what its name says was cut off while it was written: drop it.
            if Self.size(of: segmentURL(index, range)) == length, range.end <= manifest.files[index].size {
                out[index, default: []].append(range)
            } else {
                try? fm.removeItem(at: segmentURL(index, range))
            }
        }
        return out.mapValues { $0.sorted() }
    }

    /// Takes a downloaded body as one piece of a file.
    public func keepSegment(from temp: URL, index: Int, range: ByteRange) throws {
        try fm.createDirectory(at: segmentsDir, withIntermediateDirectories: true)
        let to = segmentURL(index, range)
        try? fm.removeItem(at: to)
        try fm.moveItem(at: temp, to: to)
    }

    /// Takes a downloaded body as the whole file, dropping whatever was there.
    public func keepWholeFile(from temp: URL, index: Int) throws {
        resetFile(index)
        let to = partURL(index)
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: temp, to: to)
    }

    /// Joins the next piece that fits the end of the `.part` file, if there is one. Returns true when it joined or
    /// cleaned up something, so the caller should call again.
    ///
    /// Safe to repeat after a crash at any point: a piece is deleted only after its bytes are in the `.part` file,
    /// and a `.part` file that ends inside a piece is cut back to where that piece starts.
    public func joinNext(_ index: Int, pieces: [ByteRange]) throws -> Bool {
        let part = partURL(index)
        var have = partSize(index)
        let fileSize = manifest.files[index].size
        if have > fileSize {
            try fm.removeItem(at: part)
            return true
        }
        for piece in pieces.sorted() {
            if piece.end <= have {
                try fm.removeItem(at: segmentURL(index, piece))
                return true
            }
            guard piece.offset <= have else { return false }
            try fm.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
            if have == 0, !fm.fileExists(atPath: part.path) {
                if piece.offset == 0 {
                    // The first piece becomes the file: a rename, not a copy.
                    try fm.moveItem(at: segmentURL(index, piece), to: part)
                    return true
                }
                fm.createFile(atPath: part.path, contents: nil)
            }
            let out = try FileHandle(forWritingTo: part)
            defer { try? out.close() }
            if piece.offset < have {
                try out.truncate(atOffset: UInt64(piece.offset))
                have = piece.offset
            }
            try out.seek(toOffset: UInt64(have))
            let input = try FileHandle(forReadingFrom: segmentURL(index, piece))
            defer { try? input.close() }
            while true {
                let more: Bool = try autoreleasepool {
                    guard let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }
                    try out.write(contentsOf: chunk)
                    return true
                }
                if !more { break }
            }
            try out.synchronize()
            try fm.removeItem(at: segmentURL(index, piece))
            return true
        }
        return false
    }

    public func createEmptyPart(_ index: Int) throws {
        let part = partURL(index)
        try fm.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: part.path, contents: nil)
    }

    /// The `.part` file passed its check: it takes its real name.
    public func markVerified(_ index: Int) throws {
        try? fm.removeItem(at: verifiedURL(index))
        try fm.moveItem(at: partURL(index), to: verifiedURL(index))
    }

    /// Forgets everything downloaded for one file.
    public func resetFile(_ index: Int) {
        try? fm.removeItem(at: partURL(index))
        try? fm.removeItem(at: verifiedURL(index))
        for piece in segmentsOnDisk()[index] ?? [] { try? fm.removeItem(at: segmentURL(index, piece)) }
    }

    /// Bytes of the model that are on disk in any form: checked files, joined parts and loose pieces.
    public func bytesPresent() -> (total: Int64, perFile: [Int64]) {
        let loose = segmentsOnDisk()
        var perFile = [Int64](repeating: 0, count: manifest.files.count)
        for index in manifest.files.indices {
            if isVerified(index) {
                perFile[index] = manifest.files[index].size
            } else {
                let have = partSize(index)
                let extra = (loose[index] ?? []).reduce(Int64(0)) { $0 + max(0, $1.end - max($1.offset, have)) }
                perFile[index] = min(manifest.files[index].size, have + extra)
            }
        }
        return (perFile.reduce(0, +), perFile)
    }

    // MARK: Whole model

    public enum PromotionError: Error, LocalizedError {
        case notComplete(String)
        case folderInTheWay

        public var errorDescription: String? {
            switch self {
            case .notComplete(let path): return "\(path) is not complete"
            case .folderInTheWay: return "a folder with the model's name is already there"
            }
        }
    }

    /// Every file is verified: make the copies, drop the downloader's own files and give the folder its real
    /// name. The rename is the one step that makes the model visible to the app.
    public func promote() throws {
        for index in manifest.files.indices where !isVerified(index) {
            throw PromotionError.notComplete(manifest.files[index].path)
        }
        guard !fm.fileExists(atPath: finalDir.path) else { throw PromotionError.folderInTheWay }
        for copy in manifest.copyList {
            let to = partialDir.appendingPathComponent(copy.path)
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: to)
            try fm.copyItem(at: partialDir.appendingPathComponent(copy.from), to: to)
        }
        try? fm.removeItem(at: segmentsDir)
        try? fm.removeItem(at: stateURL)
        let receipt: [String: Any] = ["repo": manifest.repo, "revision": manifest.revision, "family": manifest.family,
                                      "files": manifest.files.count, "bytes": manifest.totalBytes,
                                      "sha256": Dictionary(uniqueKeysWithValues: manifest.files.filter { $0.repo != nil }
                                                            .map { ($0.path, $0.sha256) })]
        if let data = try? JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys]) {
            try? data.write(to: partialDir.appendingPathComponent(Self.receiptName))
        }
        Self.excludeFromBackup(partialDir)
        try fm.moveItem(at: partialDir, to: finalDir)
        Self.excludeFromBackup(finalDir)
    }

    /// Download pressed while the model folder is incomplete: its files of the right size move into the download's
    /// folder (kept, not fetched again), and the rest of the folder goes, so the finished download can take its name.
    public func reopenIncompleteFinal() throws {
        guard isDirectory(finalDir) else { return }
        try preparePartial()
        for (index, file) in manifest.files.enumerated() where !isVerified(index) {
            let from = finalDir.appendingPathComponent(file.path)
            guard Self.size(of: from) == file.size else { continue }
            // A file with its own source replaced one of the same name and size (Qwen4's two MTP shards with Qwen's
            // 8 Dec 2026 head patched in are exactly as long as RadixArk's), so for those the size is not enough:
            // an older copy is downloaded again.
            if file.repo != nil, (try? FileHasher.sha256Hex(of: from)) != file.sha256 { continue }
            try fm.createDirectory(at: verifiedURL(index).deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: partURL(index))
            try fm.moveItem(at: from, to: verifiedURL(index))
        }
        try fm.removeItem(at: finalDir)
    }

    public func deletePartial() {
        try? fm.removeItem(at: partialDir)
    }

    public func deleteFinal() throws {
        if fm.fileExists(atPath: finalDir.path) { try fm.removeItem(at: finalDir) }
    }
}
