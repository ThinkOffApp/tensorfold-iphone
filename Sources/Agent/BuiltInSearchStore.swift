import Foundation

/// The built-in web search on this phone: the switch in the Web search screen (off until the user turns it on) and the
/// count the server last gave. The rules are in BuiltInSearch, the proofs in Premium.
enum BuiltInSearchStore {
    private static let onKey = "search.builtin.on", countKey = "search.builtin.count"

    static var switchedOn: Bool {
        get { UserDefaults.standard.bool(forKey: onKey) }
        set { UserDefaults.standard.set(newValue, forKey: onKey) }
    }

    static var offered: Bool { BuiltInSearch.serverLive && BuiltInSearch.offered(tester: Premium.bridgesFree, storeShown: Premium.storeShown) }

    /// Switched on, and offered here. After the free day it stays on: asking for a search is what asks to subscribe.
    static var isOn: Bool { offered && switchedOn }

    static var count: BuiltInSearch.Count? {
        get { UserDefaults.standard.data(forKey: countKey).flatMap { try? JSONDecoder().decode(BuiltInSearch.Count.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: countKey) }
    }

    static func source(privateChat: Bool) -> BuiltInSearch.Source {
        // Locked, the phone gives out no key: a saved one still comes first, so there is no search then.
        BuiltInSearch.source(ownKey: WebSearchKey.isSet || !WebSearchKey.isMissing, privateChat: privateChat, on: isOn)
    }

    // PREMIUM_DEV_SERVER: the search and its pretend proofs against a server on this Mac, in a Debug build for the Simulator
    // only (OTHER_SWIFT_FLAGS=-DPREMIUM_DEV_SERVER; the port in TF_SEARCH_PORT, else 8787). Any other build with it stops here.
    #if PREMIUM_DEV_SERVER
    #if !DEBUG || !targetEnvironment(simulator)
    #error("PREMIUM_DEV_SERVER is for a Debug build in the Simulator only")
    #endif
    static let base = URL(string: "http://127.0.0.1:\(ProcessInfo.processInfo.environment["TF_SEARCH_PORT"].flatMap(Int.init) ?? 8787)")!
    #else
    static let base = BuiltInSearch.base
    #endif
}
