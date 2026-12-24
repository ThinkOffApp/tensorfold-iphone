import XCTest
@testable import UICore

final class ChatScrollTests: XCTestCase {
    func testCommands() {
        for s in ["scroll up", "Scroll up.", "please scroll up", "Can you scroll up a bit?", "scroll up more", "scroll up again"] {
            XCTAssertEqual(ChatScroll.command(s), .up, s)
        }
        XCTAssertEqual(ChatScroll.command("Scroll down"), .down)
        XCTAssertEqual(ChatScroll.command("scroll"), .down)
        XCTAssertEqual(ChatScroll.command("scroll to the top"), .top)
        XCTAssertEqual(ChatScroll.command("scroll to the bottom, please"), .bottom)
    }

    func testOtherLinesStayQuestions() {
        for s in ["", "up", "scroll up does not scroll up", "how do I scroll up in Chrome", "scroll left", "swipe up",
                  "write a page that scrolls up", "what is a scroll"] {
            XCTAssertNil(ChatScroll.command(s), s)
        }
    }

    func testTargetStaysInside() {
        XCTAssertEqual(ChatScroll.up.target(from: 2000, screen: 500, end: 2000), 1600)
        XCTAssertEqual(ChatScroll.up.target(from: 100, screen: 500, end: 2000), 0)
        XCTAssertEqual(ChatScroll.down.target(from: 1900, screen: 500, end: 2000), 2000)
        XCTAssertEqual(ChatScroll.top.target(from: 900, screen: 500, end: 2000), 0)
        XCTAssertEqual(ChatScroll.bottom.target(from: 0, screen: 500, end: 2000), 2000)
        XCTAssertEqual(ChatScroll.up.target(from: 0, screen: 500, end: -300), 0)   // shorter than the screen
    }
}
