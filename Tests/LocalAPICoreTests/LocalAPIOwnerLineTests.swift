import XCTest
@testable import LocalAPICore

final class LocalAPIOwnerLineTests: XCTestCase {
    private typealias Line = LocalAPICore.OwnerLine

    func testNobodyThereTheLineGoesOnAtOnce() {
        var line = Line()
        XCTAssertFalse(line.holds(now: 0, talking: false))
        XCTAssertEqual(line.turnEnded(now: 10), Line.turnYield)
        XCTAssertFalse(line.holds(now: 10, talking: false))
        XCTAssertTrue(line.holds(now: 10, talking: true))
    }

    /// Several requests wait and the owner types while one is answered: the next one leaves time to tap Send, also when
    /// the last letter is long ago.
    func testAMessageTypedDuringAnotherDevicesAnswer() {
        var line = Line()
        line.typed(hasText: true, now: 100)
        XCTAssertTrue(line.holds(now: 104, talking: false))
        XCTAssertFalse(line.holds(now: 106, talking: false))
        XCTAssertEqual(line.turnEnded(now: 130), Line.typingHold)
        XCTAssertTrue(line.holds(now: 134, talking: false))
        // Left lying there, it does not stop the line for good.
        XCTAssertFalse(line.holds(now: 135, talking: false))
        XCTAssertEqual(line.turnEnded(now: 150), Line.typingHold)
        // Sent: the field is empty and the line goes on after the answer.
        line.typed(hasText: false, now: 152)
        XCTAssertFalse(line.holds(now: 152, talking: false))
        XCTAssertEqual(line.turnEnded(now: 160), Line.turnYield)
    }

    func testSendDuringAnotherDevicesAnswerIsNext() {
        var line = Line()
        line.typed(hasText: true, now: 0)
        line.sendNext()
        XCTAssertTrue(line.isNext)
        _ = line.turnEnded(now: 60)
        XCTAssertTrue(line.holds(now: 500, talking: false), "until it is sent")
        line.sentOrDropped()
        line.typed(hasText: false, now: 500)
        XCTAssertFalse(line.holds(now: 500, talking: false))
        // Changed while it waits: not sent half written.
        line.typed(hasText: true, now: 600)
        line.sendNext()
        line.typed(hasText: true, now: 601)
        XCTAssertFalse(line.isNext)
    }

    func testStopGivesTheOwnerTheTurn() {
        var line = Line()
        XCTAssertEqual(line.stopTapped(now: 10), Line.stopHold)
        XCTAssertTrue(line.holds(now: 11, talking: false))
        XCTAssertEqual(line.turnEnded(now: 11.5), Line.stopHold)
        line.typed(hasText: false, now: 11.6)
        XCTAssertTrue(line.holds(now: 13, talking: false))
        XCTAssertFalse(line.holds(now: 13.5, talking: false))
        XCTAssertEqual(line.turnEnded(now: 20), Line.turnYield, "one Stop, one hold")
    }

    func testWhatHappensToTheLine() {
        func step(failed: Bool = false, ready: Bool = true, hot: String? = nil, owner: Bool = false) -> LocalAPICore.LineStep {
            LocalAPICore.lineStep(failed: failed, ready: ready, tooHot: hot, ownerHolds: owner)
        }
        XCTAssertEqual(step(), .answerNext)
        XCTAssertEqual(step(ready: false), .wait(1), "it is always looked at again")
        XCTAssertEqual(step(ready: false, hot: "hot"), .wait(1), "the running answer decides first")
        XCTAssertEqual(step(hot: "hot", owner: true), .refuse("hot"))
        XCTAssertEqual(step(owner: true), .wait(0.5))
        XCTAssertEqual(step(failed: true, ready: false), .refuse(LocalAPICore.notReadyMessage))
    }
}
