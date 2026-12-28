import Foundation
import SwiftUI
import UIKit

/// The app's side of the model download: one `ModelDownloader` per model family, with the manifest from the model
/// list or the bundled one (`RemoteModelList`), each on its own background URLSession, and their state published for
/// the screens.
@MainActor
final class ModelDownloadCenter: ObservableObject {
    static let shared = ModelDownloadCenter()

    @Published private(set) var snapshots: [ModelFamily: ModelDownloader.Snapshot] = [:]
    /// Goes up whenever a model folder appeared or went away, so the chat can look again.
    @Published private(set) var changes = 0
    /// A model whose download has just finished, until the "keep or delete the others" question has been answered.
    @Published var justReady: ModelFamily?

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

    private let headless: Bool

    private init() {
        // A headless benchmark run (TF_AUTOCHAT and friends) must behave as before: nothing is fetched on its own,
        // the model list included.
        let env = ProcessInfo.processInfo.environment
        headless = ["TF_AUTOCHAT", "TF_QWEN4_AUTOCHAT"].contains { env[$0] != nil }
        // The manifest of each family: from the last good model list, else bundled (see ActiveManifests).
        for family in ModelFamily.offered {
            guard let manifest = ActiveManifests.manifest(family), manifest.family == family.rawValue else { continue }
            install(family, manifest)
        }
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ModelDownloadCenter.shared.appMoved(toBackground: true) }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ModelDownloadCenter.shared.appMoved(toBackground: false) }
        }
        if !headless {
            Task { [weak self] in await self?.refreshModelList() }
        }
    }

    private func install(_ family: ModelFamily, _ manifest: ModelManifest) {
        ActiveManifests.set(family, manifest)
        var options = ModelDownloader.Options()
        options.baseURL = Self.baseURL
        options.continueOnRestore = !headless
        // 4 pieces of 128 MB while the app is open, 16 while it is in the background (the system wakes the
        // app for more only when all handed over are done). Before 0.4.5 every piece went out at once, and a
        // pause or a swiped-away app threw away tens of GB of unfinished pieces.
        options.tasksInFlight = 4
        options.backgroundTasksInFlight = 16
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
        // A second Qwen4 shares most of its files with the first: those are taken from it, not downloaded again.
        options.donors = {
            ModelFamily.allCases.filter { $0 != family }.compactMap { other in
                guard let m = ActiveManifests.manifest(other), let dir = ModelDiscovery.directory(for: other) else { return nil }
                return ModelStore.Donor(dir: dir, manifest: m)
            }
        }
        let downloader = ModelDownloader(manifest: manifest, documents: documents, options: options)
        downloader.onUpdate = { [weak self] snapshot in
            MainActor.assumeIsolated { self?.apply(family, snapshot) }
        }
        downloaders[family] = downloader
        snapshots[family] = downloader.snapshot
        // Files an older version left without a state are put back before the first load looks for the model.
        if downloader.store.partialExists, downloader.store.readState() == nil { downloader.restoreAndWait() } else { downloader.restore() }
        downloader.setInBackground(UIApplication.shared.applicationState == .background)
    }

    /// Fetches the model list once. A family whose manifest it changes gets a new downloader only while nothing of
    /// the model is on the phone and nothing is running; otherwise the model keeps the manifest it has.
    private func refreshModelList() async {
        await ListedModel.refresh()
        refreshListed()
        guard let list = await RemoteModelList.fetch() else { return }
        AppUpdateCenter.shared.reload()
        let listed = RemoteModelList.listed(list)
        for family in ModelFamily.own {
            let current = downloaders[family]
            if let current {
                guard current.snapshot.phase == .idle, !current.store.partialExists, !current.store.finalExists else { continue }
            }
            guard let manifest = RemoteModelList.choose(family, listed: listed[family.rawValue], documents: documents),
                  manifest.family == family.rawValue, manifest != current?.manifest else { continue }
            current?.shutdown()
            install(family, manifest)
            changes += 1
        }
    }

    /// Adds, replaces or takes away the model from the user's own list. One that is on the phone, or on its way, stays.
    private func refreshListed() {
        let family = ModelFamily.qwen4Listed
        let current = downloaders[family]
        let busy = current.map { $0.snapshot.phase != .idle || $0.store.partialExists || $0.store.finalExists } ?? false
        let manifest = RemoteModelList.choose(family, listed: ListedModel.offered(), documents: documents)
        if busy, let current {
            // Only its words may change (see choose).
            if let manifest, manifest.files == current.manifest.files { ActiveManifests.set(family, manifest) }
            return
        }
        guard manifest != current?.manifest else { return }
        current?.shutdown()
        downloaders[family] = nil
        snapshots[family] = nil
        ActiveManifests.set(family, manifest)
        if let manifest { install(family, manifest) }
        changes += 1
    }

    /// The "Model list address" setting: reads the list, then offers its model. Throws what to tell the user.
    func addList(_ typed: String) async throws {
        try await ListedModel.add(typed)
        refreshListed()
    }

    func removeList() {
        ListedModel.remove()
        refreshListed()
    }

    /// Bytes of this model that are already on the phone: its own good files, and those of another model.
    func shared(_ family: ModelFamily) -> Int64 { downloaders[family]?.sharedBytes() ?? 0 }

    /// Going to the background hands the session more pieces, inside a short background task so they are with the
    /// system before the app is suspended. Coming back lets the pieces in flight run out down to the smaller number.
    private func appMoved(toBackground background: Bool) {
        for downloader in downloaders.values {
            guard background else {
                downloader.setInBackground(false)
                continue
            }
            let handover = Handover()
            handover.id = UIApplication.shared.beginBackgroundTask(withName: "model-download-handover") {
                MainActor.assumeIsolated { handover.end() }
            }
            downloader.setInBackground(true) {
                DispatchQueue.main.async { MainActor.assumeIsolated { handover.end() } }
            }
        }
    }

    private func apply(_ family: ModelFamily, _ snapshot: ModelDownloader.Snapshot) {
        let was = snapshots[family]?.phase
        snapshots[family] = snapshot
        if (was == .installed) != (snapshot.phase == .installed) { changes += 1 }
        // Only a finished download, not a model found at the start of the app.
        if snapshot.phase == .installed, was == .downloading || was == .checking { justReady = family }
    }

    // MARK: For the screens

    var manifests: [ModelManifest] { ModelFamily.offered.compactMap { downloaders[$0]?.manifest } }

    func manifest(_ family: ModelFamily) -> ModelManifest? { downloaders[family]?.manifest }

    func snapshot(_ family: ModelFamily) -> ModelDownloader.Snapshot { snapshots[family] ?? ModelDownloader.Snapshot() }

    func space(_ family: ModelFamily) -> SpaceDecision? { downloaders[family]?.spaceDecision() }

    /// The models on the phone and what their folders take. The two Qwen4 folders can share blocks on the phone's
    /// file system, so deleting one of them may free less than its size.
    func onPhone(except family: ModelFamily? = nil) -> [(family: ModelFamily, item: ModelStorage.Item)] {
        ModelDiscovery.availableFamilies().filter { $0 != family }.compactMap { f in
            guard let dir = ModelDiscovery.directory(for: f) else { return nil }
            return (f, ModelStorage.Item(name: f.displayName, bytes: ModelStorage.folderBytes(dir)))
        }
    }

    func storageSummary() -> String {
        ModelStorage.summary(onPhone().map(\.item), free: ModelStore.freeBytes(at: documents))
    }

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

    /// The downloader's commands wait for its queue, which may be joining a 128 MB piece on disk: they run off the
    /// main thread so the screen never freezes on Resume, Cancel or Delete.
    private nonisolated static func offMain<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(with: Result { try body() }) }
        }
    }

    func start(_ family: ModelFamily, allowCellular: Bool) async -> ModelDownloader.StartResult {
        guard let d = downloaders[family] else { return .failed("This model has no download.") }
        return (try? await Self.offMain { d.start(allowCellular: allowCellular) }) ?? .failed("stopped")
    }

    func resume(_ family: ModelFamily) async -> ModelDownloader.StartResult {
        guard let d = downloaders[family] else { return .failed("This model has no download.") }
        return (try? await Self.offMain { d.resume() }) ?? .failed("stopped")
    }

    func pause(_ family: ModelFamily) { downloaders[family]?.pause() }

    func cancel(_ family: ModelFamily) async {
        guard let d = downloaders[family] else { return }
        _ = try? await Self.offMain { d.cancel() }
        if family == .qwen4Listed { refreshListed() }
    }

    func setAllowCellular(_ family: ModelFamily, _ allowed: Bool) { downloaders[family]?.setAllowCellular(allowed) }

    /// A model folder can be deleted from here unless its files sit loose at the top of Documents.
    func canDelete(_ family: ModelFamily) -> Bool {
        guard let dir = ModelDiscovery.directory(for: family) else { return false }
        return dir.standardizedFileURL.path != documents.standardizedFileURL.path
    }

    func deleteModel(_ family: ModelFamily) async throws {
        guard canDelete(family), let dir = ModelDiscovery.directory(for: family) else { return }
        if let downloader = downloaders[family], downloader.store.finalDir.standardizedFileURL.path == dir.standardizedFileURL.path {
            try await Self.offMain { try downloader.deleteInstalled() }
        } else {
            try await Self.offMain { try FileManager.default.removeItem(at: dir) }
        }
        changes += 1
        if family == .qwen4Listed { refreshListed() }
    }

    /// Bytes in the model's own folder while it is no model yet: a copy that stopped, a cancelled download of what was
    /// missing. No other screen counts them.
    func leftoverBytes(_ family: ModelFamily) -> Int64 {
        guard ModelDiscovery.directory(for: family) == nil, let store = downloaders[family]?.store, store.finalExists else { return 0 }
        return ModelStorage.folderBytes(store.finalDir)
    }

    func deleteLeftovers(_ family: ModelFamily) async throws {
        guard leftoverBytes(family) > 0, let downloader = downloaders[family] else { return }
        try await Self.offMain { try downloader.deleteInstalled() }
        changes += 1
        if family == .qwen4Listed { refreshListed() }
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

/// One background task, ended once.
@MainActor
private final class Handover {
    var id = UIBackgroundTaskIdentifier.invalid

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Receives the one callback SwiftUI's app life cycle has no hook for.
final class TensorFoldAppDelegate: NSObject, UIApplicationDelegate {
    /// As Info.plist allows, except portrait only while a 3D Canvas (HologramOrientation) or Remote's guide is open.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        if UIDevice.current.userInterfaceIdiom == .pad { return .all }
        return HologramOrientation.held || RemotePortrait.held ? .portrait : .allButUpsideDown
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        if identifier == CaramelDownloadCenter.sessionIdentifier {
            CaramelDownloadCenter.shared.handleBackgroundEvents(completion: completionHandler)
        } else {
        ModelDownloadCenter.shared.handleBackgroundEvents(identifier: identifier, completion: completionHandler)
        }
    }
}
