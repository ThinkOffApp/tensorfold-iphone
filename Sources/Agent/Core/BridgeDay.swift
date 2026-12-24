import Foundation

/// The free day of the account bridges (22 Dec 2026): 24 hours from the first connected account, then they are Premium. The same rules as Android's
/// BridgeDay.java. Pure, tested; Premium keeps the times.
enum BridgeDay {
    static let length: TimeInterval = 24 * 3600

    enum State { case notStarted, running, over }

    /// `start`: when the first account was connected. `latest`: the latest clock time seen since, so setting the
    /// phone's clock back does not give the day again.
    static func state(start: Date?, latest: Date?, now: Date) -> State {
        guard let start else { return .notStarted }
        return max(now, latest ?? now).timeIntervalSince(start) < length ? .running : .over
    }

    /// Whole hours left, rounded up: 24 at the start, 1 in the last hour, 0 when it is over or has not started.
    static func hoursLeft(start: Date?, latest: Date?, now: Date) -> Int {
        guard let start, state(start: start, latest: latest, now: now) == .running else { return 0 }
        let left = length - max(now, latest ?? now).timeIntervalSince(start)
        return min(24, Int((left / 3600).rounded(.up)))
    }

    /// Testers are never asked to subscribe (22 Dec 2026). A TestFlight install, or a copy put on a phone from
    /// Xcode, has a sandbox receipt; `sandboxStore` is what the App Store itself said about this install, nil when it
    /// has not answered. An App Store install has neither.
    static func isTester(receiptName: String?, sandboxStore: Bool?) -> Bool {
        receiptName == "sandboxReceipt" || sandboxStore == true
    }

    /// The line in Settings and in the connect sheets.
    static func line(_ state: State, hours: Int) -> String {
        switch state {
        case .notStarted: return "Free for one day after you connect. After that it needs Premium."
        case .running: return "Free day: \(hours) \(hours == 1 ? "hour" : "hours") left. After that it needs Premium."
        case .over: return "Your free day is over. Subscribe to Premium to keep using it."
        }
    }
}
