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
    public var partialExists: Bool { isDirectory(partialDir) }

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
                                      "files": manifest.files.count, "bytes": manifest.totalBytes]
        if let data = try? JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys]) {
            try? data.write(to: partialDir.appendingPathComponent(Self.receiptName))
        }
        Self.excludeFromBackup(partialDir)
        try fm.moveItem(at: partialDir, to: finalDir)
        Self.excludeFromBackup(finalDir)
    }

    public func deletePartial() {
        try? fm.removeItem(at: partialDir)
    }

    public func deleteFinal() throws {
        if fm.fileExists(atPath: finalDir.path) { try fm.removeItem(at: finalDir) }
    }
}
