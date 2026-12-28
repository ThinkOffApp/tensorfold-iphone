import XCTest
@testable import AgentCore

/// From a review of ce50312 (27 Dec 2026).
final class RemoteReviewTests: XCTestCase {
    /// Polite words come before every command, not only before the short ones.
    func testPoliteWordsBeforeAnyCommand() {
        for said in ["Please open Chrome", "Could you open Chrome?", "Can you open Chrome, please", "OK, open Chrome"] {
            XCTAssertEqual(PendantHIDCore.remoteOrder(for: said), .open("Chrome"), said)
        }
        XCTAssertEqual(PendantHIDCore.remoteOrder(for: "Could you launch Safari"), .open("Safari"))
        XCTAssertEqual(PendantHIDCore.remoteOrder(for: "Please search for pizza recipes"), PendantHIDCore.remoteOrder(for: "Search for pizza recipes"))
        XCTAssertEqual(PendantHIDCore.remoteOrder(for: "Please type hello"), PendantHIDCore.remoteOrder(for: "Type hello"))
    }

    func testThePanelsByTheirOtherNames() {
        for said in ["Open the notification panel", "Open notification panel", "Show the notifications panel"] {
            XCTAssertEqual(PendantHIDCore.remoteOrder(for: said), PendantHIDCore.remoteOrder(for: "Open notifications"), said)
        }
    }

    func testTalkThatStartsLikeACommand() {
        for said in ["Open source", "Open the door", "Open the window", "Open a window", "Do not open Chrome", "I said open Chrome"] {
            XCTAssertNil(PendantHIDCore.remoteOrder(for: said), said)
        }
    }

    func testAPoliteStartIsAlsoUnfinished() {
        for heard in ["Can you open", "Could you", "Please type", "Could you search for", "Can you please open"] {
            XCTAssertEqual(RemoteHearing.pause(after: heard), RemoteHearing.longPause, heard)
        }
    }
}
