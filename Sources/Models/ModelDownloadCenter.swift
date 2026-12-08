import Foundation
import SwiftUI
import UIKit

/// The app's side of the model download: one `ModelDownloader` per bundled manifest, each on its own background
/// URLSession, and their state published for the screens. The only network use in the app.
@MainActor
final class ModelDownloadCenter: ObservableObject {
    static let shared = ModelDownloadCenter()

    @Published private(set) var snapshots: [ModelFamily: ModelDownloader.Snapshot] = [:]
    /// Goes up whenever a model folder appeared or went away, so the chat can look again.
    @Published private(set) var changes = 0

    private var downloaders: [ModelFamily: ModelDownloader] = [:]
    private let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    /// huggingface.co, or in a debug build whatever TF_MODEL_BASE_URL in the launch environment says (a test server).
    static var baseURL: URL {
        #if DEBUG
        if let text = ProcessInfo.processInfo.environment["TF_MODEL_BASE_URL"], let url = URL(string: text),
           url.scheme == "https" || url.scheme == "http" {
            return url
        }
        #endif
        return URL(string: "https://huggingface.co")!
    }

    static func sessionIdentifier(_ family: ModelFamily) -> String {
        (Bundle.main.bundleIdentifier ?? "tensorfold") + ".model-download." + family.rawValue
    }

    private init() {
        // A headless benchmark run (TF_AUTOCHAT and friends) must behave as before: nothing is fetched on its own.
        let env = ProcessInfo.processInfo.environment
        let headless = ["TF_AUTOCHAT", "TF_QWEN4_AUTOCHAT"].contains { env[$0] != nil }
        for family in ModelFamily.offered {
            guard let url = Bundle.main.url(forResource: family.rawValue + ".manifest", withExtension: "json"),
                  let manifest = try? ModelManifest.load(from: url), manifest.family == family.rawValue else { continue }
            var options = ModelDownloader.Options()
            options.baseURL = Self.baseURL
            options.continueOnRestore = !headless
            let identifier = Self.sessionIdentifier(family)
            options.sessionConfiguration = {
                let config = URLSessionConfiguration.background(withIdentifier: identifier)
                config.sessionSendsLaunchEvents = true
                config.isDiscretionary = false
                // Mobile data is decided per request, from the switch on the download screen.
                config.allowsCellularAccess = true
                config.timeoutIntervalForResource = 14 * 24 * 3600
                return config
            }
            let downloader = ModelDownloader(manifest: manifest, documents: documents, options: options)
            downloader.onUpdate = { [weak self] snapshot in
                MainActor.assumeIsolated { self?.apply(family, snapshot) }
            }
            downloaders[family] = downloader
            snapshots[family] = downloader.snapshot
            downloader.restore()
        }
    }

    private func apply(_ family: ModelFamily, _ snapshot: ModelDownloader.Snapshot) {
        let was = snapshots[family]?.phase
        snapshots[family] = snapshot
        if (was == .installed) != (snapshot.phase == .installed) { changes += 1 }
    }

    // MARK: For the screens

    var manifests: [ModelManifest] { ModelFamily.offered.compactMap { downloaders[$0]?.manifest } }

    func manifest(_ family: ModelFamily) -> ModelManifest? { downloaders[family]?.manifest }

    func snapshot(_ family: ModelFamily) -> ModelDownloader.Snapshot { snapshots[family] ?? ModelDownloader.Snapshot() }

    func space(_ family: ModelFamily) -> SpaceDecision? { downloaders[family]?.spaceDecision() }

    /// The words after the model's name in the model picker when it is not on the phone.
    func pickerNote(_ family: ModelFamily) -> String {
        guard downloaders[family] != nil else { return "not in Documents" }
        let snapshot = snapshot(family)
        switch snapshot.phase {
        case .downloading, .checking: return "downloading, \(Int(snapshot.fraction * 100)) %"
        case .paused: return "download paused"
        case .failed: return "download stopped"
        case .idle, .installed: return "download"
        }
    }

    func start(_ family: ModelFamily, allowCellular: Bool) -> ModelDownloader.StartResult {
        downloaders[family]?.start(allowCellular: allowCellular) ?? .failed("This model has no download.")
    }

    func resume(_ family: ModelFamily) -> ModelDownloader.StartResult {
        downloaders[family]?.resume() ?? .failed("This model has no download.")
    }

    func pause(_ family: ModelFamily) { downloaders[family]?.pause() }

    func cancel(_ family: ModelFamily) { downloaders[family]?.cancel() }

    func setAllowCellular(_ family: ModelFamily, _ allowed: Bool) { downloaders[family]?.setAllowCellular(allowed) }

    /// A model folder can be deleted from here unless its files sit loose at the top of Documents.
    func canDelete(_ family: ModelFamily) -> Bool {
        guard let dir = ModelDiscovery.directory(for: family) else { return false }
        return dir.standardizedFileURL.path != documents.standardizedFileURL.path
    }

    func deleteModel(_ family: ModelFamily) throws {
        guard canDelete(family), let dir = ModelDiscovery.directory(for: family) else { return }
        if let downloader = downloaders[family], downloader.store.finalDir.standardizedFileURL.path == dir.standardizedFileURL.path {
            try downloader.deleteInstalled()
        } else {
            try FileManager.default.removeItem(at: dir)
        }
        changes += 1
    }

    /// From the app delegate, when the system has finished transfers for one of our background sessions.
    func handleBackgroundEvents(identifier: String, completion: @escaping () -> Void) {
        guard let family = ModelFamily.allCases.first(where: { Self.sessionIdentifier($0) == identifier }),
              let downloader = downloaders[family] else {
            completion()
            return
        }
        downloader.handleBackgroundEvents(completion: completion)
    }
}

/// Receives the one callback SwiftUI's app life cycle has no hook for.
final class TensorFoldAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        ModelDownloadCenter.shared.handleBackgroundEvents(identifier: identifier, completion: completionHandler)
    }
}
