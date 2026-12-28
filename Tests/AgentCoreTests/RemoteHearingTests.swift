import XCTest
@testable import AgentCore

final class RemoteHearingTests: XCTestCase {
    func testWaitsLongerWhileTheCommandIsNotFinished() {
        for heard in ["Type", "Open", "Search for", "Search", "Swipe", "Go", "Press", "Open Chrome and", "Open the", "App", "Open control",
                      "OK open", "Switch to", "Open Chrome and search for"] {
            XCTAssertEqual(RemoteHearing.pause(after: heard), 2.0, heard)
        }
        for heard in ["Type hello", "Open Chrome", "Open notifications", "Scroll down", "Swipe down.", "Go home", "Search for pizza",
                      "App switcher", "Click here", "I will go to the shop and", "Mute", ""] {
            XCTAssertEqual(RemoteHearing.pause(after: heard), 0.8, heard)
        }
    }

    func testAnAppNameHeardALittleWrong() {
        for (heard, app) in [("crome", "Chrome"), ("Krome", "Krome"), ("chrom", "Chrome"), ("Safary", "Safari"), ("Instagran", "Instagram"),
                             ("whats app", "WhatsApp"), ("Notes", "Notes"), ("Tesla", "Tesla"), ("Home", "Home"), ("Threads", "Threads"), ("Phones", "Phones")] {
            XCTAssertEqual(RemoteHearing.app(heard), app, heard)
        }
        XCTAssertEqual(PendantHIDCore.remoteOrder(for: "Open Crome."), .open("Chrome"))
        XCTAssertEqual(PendantHIDCore.remoteOrder(for: "Open Tesla"), .open("Tesla"))
        XCTAssertEqual(RemoteHearing.distance("", "ab"), 2)
        XCTAssertEqual(RemoteHearing.distance("ab", ""), 2)
    }

    /// Each of these is a scroll for the chat (ChatScroll); when the chat cannot scroll, the board has to know it as well.
    func testEveryChatScrollIsAlsoAnOrderForTheBoard() {
        let up = ["Scroll up", "scroll up a little", "Scroll back up.", "OK, scroll up again", "scroll up more", "could you scroll up please"]
        let down = ["Scroll", "Scroll down", "scroll back down", "scroll down a little", "Now scroll down again", "scroll all the way down", "Scroll to the end"]
        for (said, sign) in up.map({ ($0, 1) }) + down.map({ ($0, -1) }) {
            let call = PendantHIDCore.directCall(for: said)
            XCTAssertEqual(call?.arg("action"), "scroll", said)
            XCTAssertEqual((Int(call?.arg("dy") ?? "") ?? 0).signum(), sign, said)
        }
        XCTAssertNil(PendantHIDCore.directCall(for: "scroll wheel"))
    }
}
