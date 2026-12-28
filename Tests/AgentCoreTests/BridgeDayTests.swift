import XCTest
@testable import AgentCore

/// The same cases as Android's BridgeDayTest.java.
final class BridgeDayTests: XCTestCase {
    private let t = Date(timeIntervalSince1970: 1_800_000_000)
    private let h: TimeInterval = 3600

    func testTheDay() {
        XCTAssertEqual(BridgeDay.state(start: nil, latest: nil, now: t), .notStarted)
        XCTAssertEqual(BridgeDay.hoursLeft(start: nil, latest: nil, now: t), 0)
        XCTAssertEqual(BridgeDay.state(start: t, latest: t, now: t), .running)
        XCTAssertEqual(BridgeDay.hoursLeft(start: t, latest: t, now: t), 24)
        XCTAssertEqual(BridgeDay.hoursLeft(start: t, latest: t, now: t + 1), 24)
        XCTAssertEqual(BridgeDay.hoursLeft(start: t, latest: t, now: t + h), 23)
        XCTAssertEqual(BridgeDay.hoursLeft(start: t, latest: t, now: t + 24 * h - 1), 1)
        XCTAssertEqual(BridgeDay.state(start: t, latest: t, now: t + 24 * h), .over)
        XCTAssertEqual(BridgeDay.hoursLeft(start: t, latest: t, now: t + 24 * h), 0)
    }

    func testTheClockSetBack() {
        XCTAssertEqual(BridgeDay.state(start: t, latest: t + 25 * h, now: t + h), .over)
        XCTAssertEqual(BridgeDay.hoursLeft(start: t, latest: t, now: t - 5 * h), 24)
    }

    func testTheLines() {
        XCTAssertTrue(BridgeDay.line(.running, hours: 1).contains("1 hour left"))
        XCTAssertTrue(BridgeDay.line(.running, hours: 5).contains("5 hours left"))
        XCTAssertTrue(BridgeDay.line(.over, hours: 0).contains("Subscribe"))
        for state in [BridgeDay.State.notStarted, .running, .over] {
            XCTAssertTrue(BridgeDay.line(state, hours: 3).contains(BuiltInSearch.serverLive ? "accounts and built-in web search" : "accounts"), "one day for both")
        }
    }

    func testNothingIsLockedBeforePremiumIsForSale() {
        XCTAssertTrue(BridgeDay.open(tester: false, storeShown: false, premium: false, day: .over))
        XCTAssertFalse(BridgeDay.open(tester: false, storeShown: true, premium: false, day: .over))
        XCTAssertTrue(BridgeDay.open(tester: false, storeShown: true, premium: false, day: .running))
        XCTAssertTrue(BridgeDay.open(tester: false, storeShown: true, premium: false, day: .notStarted))
        XCTAssertTrue(BridgeDay.open(tester: false, storeShown: true, premium: true, day: .over))
        XCTAssertTrue(BridgeDay.open(tester: true, storeShown: true, premium: false, day: .over))
    }

    func testPremiumNamesOnlyWhatTheBuildConnects() {
        XCTAssertEqual(PremiumText.row(search: true, google: true, slack: true, outlook: true), "Web search, Gmail, Calendar, Drive, Slack and Outlook")
        XCTAssertEqual(PremiumText.row(search: true, google: true, slack: false, outlook: false), "Web search, Gmail, Calendar and Drive")
        XCTAssertEqual(PremiumText.row(search: true, google: false, slack: true, outlook: false), "Web search and Slack")
        XCTAssertEqual(PremiumText.row(search: true, google: false, slack: false, outlook: false), "Web search")
        // A testing version never has the built-in search, so it is not sold there.
        XCTAssertEqual(PremiumText.row(search: false, google: true, slack: true, outlook: false), "Gmail, Calendar, Drive and Slack")
        XCTAssertEqual(PremiumText.row(search: false, google: false, slack: true, outlook: false), "Slack")
        XCTAssertEqual(PremiumText.row(search: false, google: false, slack: false, outlook: false), "")
    }

    func testTestersAreNeverAsked() {
        XCTAssertTrue(BridgeDay.isTester(receiptName: "sandboxReceipt", sandboxStore: nil))
        XCTAssertTrue(BridgeDay.isTester(receiptName: "receipt", sandboxStore: true))
        XCTAssertTrue(BridgeDay.isTester(receiptName: nil, sandboxStore: true))
        // An App Store install, before and after the App Store has answered.
        XCTAssertFalse(BridgeDay.isTester(receiptName: "receipt", sandboxStore: nil))
        XCTAssertFalse(BridgeDay.isTester(receiptName: "receipt", sandboxStore: false))
        XCTAssertFalse(BridgeDay.isTester(receiptName: nil, sandboxStore: nil))
    }

    /// The server says the day is used: over here at once, and it stays over when the clock is set back.
    func testADayUsedElsewhereIsOver() {
        let now = Date(timeIntervalSince1970: 1_798_300_123.456)
        let start = BridgeDay.usedUpStart(now: now)
        XCTAssertEqual(BridgeDay.state(start: start, latest: now, now: now), .over)
        XCTAssertEqual(BridgeDay.state(start: start, latest: now, now: now.addingTimeInterval(-3 * 86_400)), .over)
        XCTAssertEqual(BridgeDay.hoursLeft(start: start, latest: now, now: now), 0)
        XCTAssertFalse(BridgeDay.open(tester: false, storeShown: true, premium: false, day: BridgeDay.state(start: start, latest: now, now: now)),
                       "so the next search is refused on the phone, without the words leaving it")
    }

    func testPremiumOpensOnceForAQuestion() {
        var ask = PremiumAsk()
        XCTAssertTrue(ask.take())
        XCTAssertFalse(ask.take(), "a second tool of the same answer")
        ask.newQuestion()
        XCTAssertTrue(ask.take())
    }

    /// The last question of the free day opened the screen for its used searches; the next day the end of the day still shows once.
    func testTheEndOfTheDayOpensAfterAQuestionThatAsked() {
        var ask = PremiumAsk()
        XCTAssertTrue(ask.take())
        XCTAssertTrue(ask.take(dayEnded: true), "no new question came between")
        XCTAssertFalse(ask.take(), "it counts for the question still being answered")
    }
}
