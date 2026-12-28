import Foundation

/// The free day of the account bridges (22 Dec 2026: "bridges is for one day free first then asks to
/// subscribe") and of the built-in web search (26 Dec): 24 hours from the first connected account or the first built-in
/// search, whichever comes first, then they are Premium. The same rules as Android's BridgeDay.java. Pure, tested;
/// Premium keeps the times.
enum BridgeDay {
    static let length: TimeInterval = 24 * 3600

    enum State { case notStarted, running, over }

    /// `start`: when the first account was connected, or the first built-in search ran. `latest`: the latest clock time seen since, so setting the
    /// phone's clock back does not give the day again.
    static func state(start: Date?, latest: Date?, now: Date) -> State {
        guard let start else { return .notStarted }
        return max(now, latest ?? now).timeIntervalSince(start) < length ? .running : .over
    }

    /// A start that makes the day over from now on, for a day the search server says has been used: it counts one day for an
    /// Apple Account, also when it ran on another iPhone. A minute more than the day, so that rounding cannot reopen it.
    static func usedUpStart(now: Date) -> Date { now.addingTimeInterval(-length - 60) }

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

    /// The bridges and the built-in search may be used. Before the App Store has shown the subscription for sale on this
    /// phone nothing is locked: nobody is told to buy what is not there.
    static func open(tester: Bool, storeShown: Bool, premium: Bool, day: State) -> Bool {
        tester || !storeShown || premium || day != .over
    }

    /// The line in Settings and in the connect sheets.
    static func line(_ state: State, hours: Int) -> String {
        let search = BuiltInSearch.serverLive ? " and built-in web search" : ""
        switch state {
        case .notStarted: return "Your accounts\(search) are free for one day, from the first one you use. After that they need Premium."
        case .running: return "Free day: \(hours) \(hours == 1 ? "hour" : "hours") left for your accounts\(search). After that they need Premium."
        case .over: return "Your free day is over. Subscribe to Premium to keep using your accounts\(search)."
        }
    }
}

/// The app opens the Premium screen by itself at most once for one question, however many tools of that answer need it.
struct PremiumAsk {
    private var asked = false
    mutating func newQuestion() { asked = false }
    /// True the first time only. `dayEnded`: the screen that comes once after the free day opens whatever the last question did.
    mutating func take(dayEnded: Bool = false) -> Bool { defer { asked = true }; return dayEnded || !asked }
}

/// What Premium adds in this build, for its row in Settings: only services the build carries a client ID for, and the
/// built-in search only where it can be had (not in a testing version). Empty when that leaves nothing.
enum PremiumText {
    static func row(search: Bool, google: Bool, slack: Bool, outlook: Bool) -> String {
        let names = (search ? ["Web search"] : []) + (google ? ["Gmail", "Calendar", "Drive"] : []) + (slack ? ["Slack"] : []) + (outlook ? ["Outlook"] : [])
        return names.count < 2 ? names.first ?? "" : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}
