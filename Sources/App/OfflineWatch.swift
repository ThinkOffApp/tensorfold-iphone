import Foundation
import Network

/// Whether the phone has a network path now (NWPathMonitor). Only read, never used to reach anything: the stats line
/// shows a small badge while the phone is offline, since the model answers the same with no connection.
@MainActor
final class OfflineWatch: ObservableObject {
    @Published private(set) var isOffline = false
    private let monitor = NWPathMonitor()

    init() {
        #if targetEnvironment(simulator)
        // Simulator only: TF_SIM_OFFLINE=1 shows the badge as if the phone had no network (the Mac's network is on).
        let forced = ProcessInfo.processInfo.environment["TF_SIM_OFFLINE"] == "1"
        #else
        let forced = false
        #endif
        monitor.pathUpdateHandler = { [weak self] path in
            let offline = forced || path.status != .satisfied
            Task { @MainActor in
                if self?.isOffline != offline { self?.isOffline = offline }
            }
        }
        monitor.start(queue: DispatchQueue(label: "tensorfold.offlinewatch", qos: .utility))
    }

    deinit { monitor.cancel() }
}
