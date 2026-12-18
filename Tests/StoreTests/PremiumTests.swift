import StoreKitTest
import XCTest
@testable import TensorFold

/// Premium against StoreKit's local test store (Resources/StoreKit/Tips.storekit): no App Store account, no money.
@MainActor
final class PremiumTests: XCTestCase {
    func testTrialBuyRefundAndOfflineCache() async throws {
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
        // isEligibleForIntroOffer is remembered by the simulator's test store across runs, so the trial is checked
        // by the length of the period bought below instead.
        XCTAssertTrue(premium.offerLine.hasSuffix("8.00 per month"), premium.offerLine)

        await premium.buy()
        XCTAssertNil(premium.problem)
        XCTAssertTrue(premium.isPremium, "Premium is on after the purchase")
        let saved = try XCTUnwrap(UserDefaults.standard.object(forKey: "premium.entitledUntil") as? Date)
        let days = saved.timeIntervalSinceNow / 86_400
        XCTAssertEqual(days, 3, accuracy: 0.1, "the first period is the 3-day free trial, kept for offline use")
        XCTAssertFalse(premium.trialEligible, "the trial is used up")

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
