import XCTest
@testable import AgentCore

final class LoopGuardTests: XCTestCase {
    func testFindsRepeats() {
        let block = "Your next flight is on Tuesday at 14:30. "
        let looped = "Here is what I found. " + String(repeating: block, count: 4)
        XCTAssertNotNil(LoopGuard.repeatStart(looped))
        XCTAssertEqual(LoopGuard.trimmed(looped), "Here is what I found. Your next flight is on Tuesday at 14:30. Your next flight is on Tuesday at 14:30.")
        // A loop caught mid-block still counts once three full turns are there.
        XCTAssertNotNil(LoopGuard.repeatStart(String(repeating: "- Flight LF402 to Helsinki\n", count: 3)))
        XCTAssertNotNil(LoopGuard.repeatStart("ok " + String(repeating: "ha ", count: 9)))
    }

    func testLeavesNormalTextAlone() {
        for s in ["", "Yes.", "Yes, you can code without internet. The model runs on this phone, so nothing leaves it.",
                  "1. Open Settings.\n2. Tap Voice.\n3. Choose a voice.\n4. Close Settings.",
                  "No, no, no. That is not right.", "----------------------------------------------",
                  "The cat sat on the mat. The cat sat on the mat.",
                  String(repeating: "word ", count: 3) + "and then something else entirely happens here."] {
            XCTAssertNil(LoopGuard.repeatStart(s), s)
            XCTAssertEqual(LoopGuard.trimmed(s), s)
        }
    }
}
