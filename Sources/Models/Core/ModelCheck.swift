import CryptoKit
import Foundation

/// Checks an installed model against the manifest bundled with this build (no network). First every file's presence
/// and size, which takes under a second and finds an unfinished, hand-copied or older model; then, if those all match,
/// each file's SHA-256, one file at a time in 4 MB pieces, so it can be stopped between pieces. Each file gets its own
/// result, so a damaged one is named. The same check as Android's ModelCheck.java.
public enum ModelCheck {
    public enum State: Equatable, Sendable { case ok, missing, wrongSize(actual: Int64), damaged, notChecked }

    public struct FileResult: Equatable, Sendable {
        public let path: String
        public let expectedSize: Int64
        public let state: State
    }

    public struct Report: Equatable, Sendable {
        public let files: [FileResult]
        /// True when every file was hashed: only then can the model be called intact.
        public let hashed: Bool
        public let stopped: Bool
        public let verified: Int

        public var missing: [FileResult] { files.filter { $0.state == .missing } }
        public var wrongSize: [FileResult] { files.filter { if case .wrongSize = $0.state { return true }; return false } }
        public var damaged: [FileResult] { files.filter { $0.state == .damaged } }
        /// Missing or wrong-size files that stop the model from running: all of them but the draft head's own file.
        public var mainProblems: [FileResult] { (missing + wrongSize).filter { $0.path != ModelManifest.draftHeadFile } }
        public var intact: Bool { hashed && !stopped && files.allSatisfy { $0.state == .ok } }

        public var summary: String {
            let n = files.count
            var out: String
            if !missing.isEmpty || !wrongSize.isEmpty {
                let fine = files.filter { $0.state == .ok || $0.state == .notChecked }.count
                out = "The model is incomplete or from another version: \(fine) of \(n) files have the size this build expects."
            } else if stopped {
                out = "Stopped: \(verified) of \(n) files verified, "
                    + (damaged.isEmpty ? "none damaged so far." : "\(damaged.count) damaged.")
            } else if intact {
                out = "All \(n) model files are intact (SHA-256 checked)."
            } else {
                out = "\(damaged.count) of \(n) files are damaged."
            }
            for f in files {
                switch f.state {
                case .missing: out += "\nMissing: \(f.path)"
                case .wrongSize(let actual):
                    out += "\nWrong size: \(f.path) (\(PlainFormat.bytes(actual)), expected \(PlainFormat.bytes(f.expectedSize)))"
                case .damaged: out += "\nDamaged: \(f.path)"
                default: break
                }
            }
            return out
        }
    }

    /// Presence and size of every file; nothing is read.
    public static func sizes(dir: URL, manifest: ModelManifest) -> Report {
        let files = manifest.files.map { f -> FileResult in
            guard let size = ModelStore.size(of: dir.appendingPathComponent(f.path)) else {
                return FileResult(path: f.path, expectedSize: f.size, state: .missing)
            }
            return FileResult(path: f.path, expectedSize: f.size, state: size == f.size ? .notChecked : .wrongSize(actual: size))
        }
        return Report(files: files, hashed: false, stopped: false, verified: 0)
    }

    /// Sizes first; when all match, every file's SHA-256. `shouldStop` ends it between pieces. `progress` gets
    /// (bytes hashed, total bytes, file number from 1, file count, file path).
    public static func run(dir: URL, manifest: ModelManifest, chunkBytes: Int = 4 << 20,
                           shouldStop: () -> Bool, progress: (Int64, Int64, Int, Int, String) -> Void) throws -> Report {
        let pre = sizes(dir: dir, manifest: manifest)
        if !pre.missing.isEmpty || !pre.wrongSize.isEmpty { return pre }
        let total = manifest.files.reduce(Int64(0)) { $0 + $1.size }
        var done: Int64 = 0
        var out: [FileResult] = []
        func rest(from i: Int) -> [FileResult] {
            manifest.files[i...].map { FileResult(path: $0.path, expectedSize: $0.size, state: .notChecked) }
        }
        for (i, f) in manifest.files.enumerated() {
            if shouldStop() { return Report(files: out + rest(from: i), hashed: false, stopped: true, verified: out.count) }
            let handle = try FileHandle(forReadingFrom: dir.appendingPathComponent(f.path))
            defer { try? handle.close() }
            var hasher = SHA256()
            var cut = false
            while true {
                let n: Int = try autoreleasepool {
                    guard let chunk = try handle.read(upToCount: chunkBytes), !chunk.isEmpty else { return 0 }
                    hasher.update(data: chunk)
                    return chunk.count
                }
                if n == 0 { break }
                done += Int64(n)
                progress(done, total, i + 1, manifest.files.count, f.path)
                if shouldStop() { cut = true; break }
            }
            if cut { return Report(files: out + rest(from: i), hashed: false, stopped: true, verified: out.count) }
            let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            out.append(FileResult(path: f.path, expectedSize: f.size, state: hex == f.sha256.lowercased() ? .ok : .damaged))
        }
        return Report(files: out, hashed: true, stopped: false, verified: out.count)
    }
}
