import Foundation

/// A voice pack uses the same resumable, SHA-256 checked store as a text model,
/// but never appears in the chat model selector. A blank publication source is intentional.
public enum CaramelPack {
    public static let requiredFiles: Set<String> = ["model.safetensors", "vocoder.safetensors", "voices.safetensors", "tokenizer.json", "LICENSE", "NOTICE"]

    public static func publishedManifest(_ data: Data) throws -> ModelManifest? {
        let manifest = try JSONDecoder().decode(ModelManifest.self, from: data)
        if manifest.repo.isEmpty && manifest.revision.isEmpty { return nil }
        try manifest.validate()
        guard manifest.isPinned, manifest.family == "caramel-2", manifest.folder == "caramel-2",
              Set(manifest.files.map(\.path)) == requiredFiles, manifest.copyList.isEmpty else {
            throw ModelManifest.Problem.invalid("the Caramel voice pack is incomplete or unpinned")
        }
        return manifest
    }
}
