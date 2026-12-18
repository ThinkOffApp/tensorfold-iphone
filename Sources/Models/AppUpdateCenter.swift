import Foundation
import UIKit

/// "LocalFrontier X is out": the iPhone line of the model list's app section, against the version running. Update
/// opens the App Store page, or TestFlight for a TestFlight install; Not now hides it until the next version. The
/// setting "Check for updates" (on unless turned off) covers all of it. Nothing is fetched for this on its own: it
/// reads the list the app fetches for the models.
@MainActor
final class AppUpdateCenter: ObservableObject {
    static let shared = AppUpdateCenter()
    static let enabledKey = "tf.checkForUpdates"
    static let dismissedKey = "tf.update.notNowVersion"

    /// The version to tell about, or nil.
    @Published private(set) var offered: String?
    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            refresh()
        }
    }
    private var latest: AppReleases.Release?

    private init() {
        enabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        reload()
    }

    /// Reads the app section of the last good model list.
    func reload() {
        latest = RemoteModelList.cachedData().flatMap(AppReleases.parse)?.ios
        refresh()
    }

    private func refresh() {
        offered = AppUpdate.offer(latest: latest?.version, running: RemoteModelList.appVersion,
                                  dismissed: UserDefaults.standard.string(forKey: Self.dismissedKey), enabled: enabled)
    }

    func notNow() {
        if let offered { UserDefaults.standard.set(offered, forKey: Self.dismissedKey) }
        refresh()
    }

    func update() {
        UIApplication.shared.open(AppUpdate.updateURL(AppUpdate.store(receiptURL: Bundle.main.appStoreReceiptURL)))
    }
}
