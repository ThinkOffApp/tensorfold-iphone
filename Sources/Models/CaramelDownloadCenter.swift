import Foundation
import SwiftUI
import UIKit

@MainActor
final class CaramelDownloadCenter: ObservableObject {
    static let shared = CaramelDownloadCenter()
    static var sessionIdentifier: String {
        (Bundle.main.bundleIdentifier ?? "tensorfold") + ".voice-download.caramel-2"
    }
    @Published private(set) var snapshot: ModelDownloader.Snapshot?
    @Published private(set) var problem: String?
    let manifest: ModelManifest?
    private var downloader: ModelDownloader?
    var configured: Bool { manifest != nil }

    private init() {
        manifest = Bundle.main.url(forResource: "caramel-2.manifest", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? CaramelPack.publishedManifest($0) }
        guard let manifest else { return }
        var options = ModelDownloader.Options()
        options.tasksInFlight = 4
        options.backgroundTasksInFlight = 16
        options.continueOnRestore = ProcessInfo.processInfo.environment["TF_AUTOCHAT"] == nil
            && ProcessInfo.processInfo.environment["TF_QWEN4_AUTOCHAT"] == nil
        options.sessionConfiguration = {
            let c = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
            c.sessionSendsLaunchEvents = true
            c.isDiscretionary = false
            c.allowsCellularAccess = true
            c.timeoutIntervalForResource = 14 * 24 * 3600
            return c
        }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let d = ModelDownloader(manifest: manifest, documents: documents, options: options)
        d.onUpdate = { [weak self] value in
            MainActor.assumeIsolated { self?.snapshot = value }
        }
        downloader = d
        snapshot = d.snapshot
        d.restore()
        d.setInBackground(UIApplication.shared.applicationState == .background)
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.shared.downloader?.setInBackground(true) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.shared.downloader?.setInBackground(false) }
        }
    }

    func start(allowCellular: Bool) {
        guard let downloader else { return }
        problem = nil
        switch downloader.start(allowCellular: allowCellular) {
        case .started, .alreadyRunning, .alreadyInstalled: break
        case .notPinned: problem = "The voice download is not ready yet."
        case .notEnoughSpace(let needed, let free):
            problem = "Needs \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)); \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) is free."
        case .failed(let reason): problem = reason
        }
    }
    func pause() { downloader?.pause() }
    func cancel() { downloader?.cancel() }
    func handleBackgroundEvents(completion: @escaping () -> Void) {
        guard let downloader else { completion(); return }
        downloader.handleBackgroundEvents(completion: completion)
    }
}
