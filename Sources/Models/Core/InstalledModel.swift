import Foundation

/// What can be said about a model folder when it is about to be loaded. The download checks every file by sha256
/// once; after that the folder sits in Documents, where the Files app and a computer on the cable can change it.
public enum InstalledModel {
    public enum Check: Equatable, Sendable {
        /// The app's own download of this manifest's revision: every file has its size, and the files up to
        /// `rehashLimit` have their sha256.
        case verified
        /// No receipt of the app's download for this revision: the folder was copied in. Nothing is known about it.
        case sideLoaded
        /// The app's own download, and this file is no longer what was downloaded.
        case changed(String)
    }

    /// Files up to this size are hashed again at every load. For Qwen4 that is everything but the weight shards
    /// (configuration, tokenizer, chat template, the shard index: 60 MB in all), so the files the engine parses
    /// are the ones the manifest names. The shards are 47 GB and are only checked by size.
    public static let rehashLimit: Int64 = 64 << 20

    public static func check(manifest: ModelManifest, dir: URL, rehashLimit: Int64 = rehashLimit) -> Check {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(ModelStore.receiptName)),
              let receipt = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              receipt["repo"] as? String == manifest.repo, receipt["revision"] as? String == manifest.revision else {
            return .sideLoaded
        }
        let files = Dictionary(uniqueKeysWithValues: manifest.files.map { ($0.path, $0) })
        // A copy has the size and sha256 of the file it was made from.
        let expected = manifest.files.map { ($0.path, $0) } + manifest.copyList.compactMap { copy in files[copy.from].map { (copy.path, $0) } }
        for (path, file) in expected {
            let url = dir.appendingPathComponent(path)
            let actual = ModelStore.size(of: url)
            if actual == nil, path == ModelManifest.draftHeadFile, manifest.isDraftHeadUpdate(file) { continue }
            guard actual == file.size else { return .changed(path) }
            if file.size <= rehashLimit, (try? FileHasher.sha256Hex(of: url)) != file.sha256 { return .changed(path) }
        }
        return .verified
    }
}
