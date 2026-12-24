import StoreKitTest
import XCTest
@testable import TensorFold

/// Premium against StoreKit's local test store (Resources/StoreKit/Tips.storekit): no App Store account, no money.
@MainActor
final class PremiumTests: XCTestCase {
    func testTheFreeDayThenPremium() throws {
        BridgeDayStore.forget()
        UserDefaults.standard.removeObject(forKey: "premium.entitledUntil")
        defer { BridgeDayStore.forget() }
        try XCTSkipIf(Premium.bridgesFree || Premium.testUnlock, "a build with the bridges left open")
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
        XCTAssertFalse(premium.isPremium, "nothing bought yet")
        XCTAssertTrue(premium.offerLine.hasSuffix("8.00 per month"), premium.offerLine)

        await premium.buy()
        XCTAssertNil(premium.problem)
        XCTAssertTrue(premium.isPremium, "Premium is on after the purchase")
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
