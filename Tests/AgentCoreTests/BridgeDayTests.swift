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
}
