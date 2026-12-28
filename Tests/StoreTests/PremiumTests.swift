import StoreKitTest
import XCTest
@testable import TensorFold

/// Premium against StoreKit's local test store (Resources/StoreKit/Tips.storekit): no App Store account, no money.
@MainActor
final class PremiumTests: XCTestCase {
    func testTheFreeDayThenPremium() throws {
        BridgeDayStore.forget()
        UserDefaults.standard.removeObject(forKey: "premium.entitledUntil")
        let shown = Premium.storeShown
        defer { BridgeDayStore.forget(); Premium.storeShown = shown }
        try XCTSkipIf(Premium.bridgesFree || Premium.testUnlock, "a build with the bridges left open")
        // The App Store has not shown the subscription yet: no day starts, and one that is over locks nothing.
        Premium.storeShown = false
        Premium.shared.bridgeConnected()
        XCTAssertEqual(BridgeDayStore.state(), .notStarted)
        BridgeDayStore.start(now: Date().addingTimeInterval(-25 * 3600))
        XCTAssertTrue(Premium.bridgesOpen)
        XCTAssertNil(Premium.shared.bridgeLine)
        BridgeDayStore.forget()
        Premium.storeShown = true
        XCTAssertTrue(Premium.bridgesOpen, "open before anything is connected")
        BridgeDayStore.start(now: Date().addingTimeInterval(-23 * 3600))
        XCTAssertTrue(Premium.bridgesOpen, "open in the 24th hour")
        BridgeDayStore.start()
        XCTAssertTrue(BridgeDayStore.line().contains("1 hour left"), "a second connection does not restart it: \(BridgeDayStore.line())")
        BridgeDayStore.forget()
        BridgeDayStore.start(now: Date().addingTimeInterval(-25 * 3600))
        XCTAssertFalse(Premium.bridgesOpen, "closed after the day")
        XCTAssertFalse(Premium.openOrAsk())
        XCTAssertTrue(BridgeDayStore.askOnce())
        XCTAssertFalse(BridgeDayStore.askOnce(), "the app asks by itself once")
    }

    /// The search server says this Apple Account's day has been used: over here too, begun or not, and saved.
    func testADayUsedElsewhere() throws {
        try XCTSkipIf(Premium.bridgesFree || Premium.testUnlock, "a build with the bridges left open")
        let shown = Premium.storeShown
        UserDefaults.standard.removeObject(forKey: "premium.entitledUntil")
        defer { BridgeDayStore.forget(); Premium.storeShown = shown }
        Premium.storeShown = true
        for started in [false, true] {
            BridgeDayStore.forget()
            if started { BridgeDayStore.start() }
            XCTAssertTrue(Premium.bridgesOpen)
            Premium.shared.dayUsed()
            XCTAssertEqual(BridgeDayStore.state(), .over)
            XCTAssertFalse(Premium.bridgesOpen)
            BridgeDayStore.start()
            XCTAssertEqual(BridgeDayStore.state(), .over, "a new account does not start another")
        }
    }

    func testThePremiumScreenOpensOnceForAQuestion() {
        let premium = Premium.shared
        defer { premium.asking = false; premium.newQuestion(); BridgeDayStore.forget() }
        premium.newQuestion()
        premium.ask()
        XCTAssertTrue(premium.asking)
        premium.asking = false   // the screen has opened
        premium.ask()
        XCTAssertFalse(premium.asking, "a second search of the same answer")
        premium.newQuestion()
        premium.ask()
        XCTAssertTrue(premium.asking)
    }

    /// The last question of the free day opened the screen; the one at the end of the day still comes, once.
    func testTheEndOfTheDayIsNotLostToAQuestion() async throws {
        try XCTSkipIf(Premium.bridgesFree || Premium.testUnlock, "a build with the bridges left open")
        let session = try SKTestSession(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "Tips", withExtension: "storekit")))
        session.clearTransactions()
        session.resetToDefaultState()
        UserDefaults.standard.removeObject(forKey: "premium.entitledUntil")
        BridgeDayStore.forget()
        let premium = Premium.shared
        defer { premium.asking = false; premium.newQuestion(); BridgeDayStore.forget() }
        await premium.load()
        await premium.refresh()
        BridgeDayStore.start()
        premium.newQuestion()
        premium.ask()
        premium.asking = false   // the screen has opened
        BridgeDayStore.forget()
        BridgeDayStore.start(now: Date().addingTimeInterval(-25 * 3600))
        premium.bridgeDay(connected: true)
        XCTAssertTrue(premium.asking)
        premium.asking = false
        premium.bridgeDay(connected: true)
        XCTAssertFalse(premium.asking, "once")
    }

    func testBuiltInSearchIsOfferedOnceTheStoreHasShownPremium() throws {
        try XCTSkipIf(Premium.bridgesFree, "testers never get it")
        let shown = Premium.storeShown, on = BuiltInSearchStore.switchedOn
        defer { Premium.storeShown = shown; BuiltInSearchStore.switchedOn = on }
        BuiltInSearchStore.switchedOn = true
        Premium.storeShown = false
        XCTAssertFalse(BuiltInSearchStore.isOn)
        Premium.storeShown = true
        XCTAssertTrue(BuiltInSearchStore.isOn)
        XCTAssertNotEqual(BuiltInSearchStore.source(privateChat: false), .builtIn, "not for a room or another phone")
        XCTAssertEqual(BuiltInSearchStore.base.absoluteString, "https://premium.localfrontier.app")
        BuiltInSearchStore.switchedOn = false
        XCTAssertFalse(BuiltInSearchStore.isOn)
    }

    func testThePremiumScreenNamesOnlyWhatThisBuildConnects() {
        let titles = PremiumView.features(tester: false).map(\.title)
        XCTAssertEqual(titles.first, "Web search")
        XCTAssertEqual(PremiumView.features(tester: true).map(\.title), Array(titles.dropFirst()), "a testing version has no built-in search")
        XCTAssertFalse(PremiumView.row(tester: true).contains("Web search"))
        XCTAssertEqual(titles.contains("Slack"), !SlackVault.client.isEmpty)
        XCTAssertEqual(titles.contains("Gmail (read-only)"), GmailKeychain.builtInClientId)
        XCTAssertEqual(titles.contains("Outlook (read-only)"), OutlookKeychain.builtInClientId)
    }

    func testBuyRefundAndOfflineCache() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Tips", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: url)
        session.clearTransactions()
        session.resetToDefaultState()
        session.disableDialogs = true
        UserDefaults.standard.removeObject(forKey: "premium.entitledUntil")

        let premium = Premium.shared
        await premium.load()
        await premium.refresh()
        XCTAssertTrue(premium.isAvailable, "the subscription product loads")
        XCTAssertTrue(Premium.storeShown, "and that is remembered")
        XCTAssertFalse(premium.isPremium, "nothing bought yet")
        XCTAssertTrue(premium.offerLine.hasSuffix("8.00 per month"), premium.offerLine)

        await premium.buy()
        XCTAssertNil(premium.problem)
        XCTAssertTrue(premium.isPremium, "Premium is on after the purchase")
        let proof = await Premium.searchProof(.premium)
        XCTAssertEqual(proof?.split(separator: ".").count, 3, "a signed transaction for the search server")
        let saved = try XCTUnwrap(UserDefaults.standard.object(forKey: "premium.entitledUntil") as? Date)
        let days = saved.timeIntervalSinceNow / 86_400
        XCTAssertEqual(days, 30, accuracy: 2, "the first period is a paid month, kept for offline use")
        XCTAssertFalse(premium.trialEligible, "no trial offer: the free day is the app's own")

        // A refund ends the period on demand in the test store (expireSubscription left it subscribed).
        let bought = try XCTUnwrap(session.allTransactions().last { $0.productIdentifier == Premium.monthlyID })
        try session.refundTransaction(identifier: bought.identifier)
        for _ in 0..<25 {
            await premium.refresh()
            if !premium.isPremium { break }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertFalse(premium.isPremium, "Premium ends when the App Store revokes the period")
        XCTAssertNil(UserDefaults.standard.object(forKey: "premium.entitledUntil"), "and the offline copy goes too")
    }
}
