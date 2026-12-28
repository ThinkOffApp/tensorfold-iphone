import XCTest
@testable import AgentCore

final class RemoteOtherWordsTests: XCTestCase {
    private typealias Core = PendantHIDCore
    private func said(_ line: String, chat: Bool = false) -> Core.RemoteOrder? { Core.remoteOrder(for: line) ?? Core.otherOrder(for: line, atChat: chat) }

    func testTheSameCommandInOtherWords() {
        let same: [String: [String]] = [
            "Swipe up": ["Swag up", "Swab.", "Swaggob", "Wipe up", "Swipe Bob", "Sweet up"], "Swipe down": ["Swag down"],
            "Go home": ["Go to home", "Return home", "Take me home"], "App switcher": ["Recents", "Switch back"], "Go back": ["Can you go back"],
            "Scroll to the top": ["Go to the top of the page", "Jump to the start"], "Scroll to the bottom": ["Go all the way to the bottom", "Jump to the end of the page"],
            "Previous song": ["Last track"], "Open Photos": ["Show my photos", "Open gallery", "Open my pictures"], "Open Camera": ["Take a selfie", "Snap a picture"],
            "Type hello": ["Write hello", "Enter hello", "Please enter hello"], "Type hello world": ["Write hello world"],
            "Open notifications": ["Open notification shade", "Pull down the notification drawer"],
            "Open localfrontier.app": ["Open localfrontier dot app", "Visit localfrontier.app"],
        ]
        for (one, others) in same { for line in others { XCTAssertEqual(said(line), Core.remoteOrder(for: one), line); XCTAssertNotNil(said(line), line) } }
    }

    func testSites() {
        for (line, what) in ["Play cats on YouTube": "youtube.com/results?search_query=cats", "Open Spotify and play jazz": "open.spotify.com/search/jazz",
                             "Listen to Miles Davis on Spotify": "open.spotify.com/search/miles+davis", "Navigate to Helsinki": "google.com/maps/dir//helsinki",
                             "Find coffee on Google Maps": "google.com/maps/search/coffee", "How is the weather in Helsinki?": "How is the weather in Helsinki", "Weather tomorrow": "Weather tomorrow"] {
            XCTAssertEqual(said(line), .search(what, in: nil), line)
            XCTAssertNotNil(Core.typable(what), line)
        }
    }

    func testWhatAnIPhoneDoesNotAllowIsAnswered() {
        for line in ["Turn on Wi-Fi", "Bluetooth on", "Turn off dark mode", "Take a screenshot", "Lock the phone", "Max volume", "Brighter"] { XCTAssertEqual(said(line), .answer(.phone), line) }
        for line in ["Set a timer for five minutes", "Cancel the alarm", "Wake me up at 7:30", "Next alarm"] { XCTAssertEqual(said(line), .answer(.clock), line) }
    }

    func testTalkStaysTalk() {
        for line in ["Write that down", "Write me a letter", "Enter the room", "Will you go back?", "I took a photo", "My home is nice", "Take me to the kitchen", "Play it on the piano",
                     "The weather was nice yesterday", "Wipe the table", "He visits often", "The alarm went off this morning", "Walk to the shop", "Home", "Back", "What about the volume of the box"] {
            XCTAssertNil(said(line), line)
        }
    }

    func testInFrontOfTheChatTheseAreForTheModel() {
        for line in ["Write hello world", "Weather tomorrow", "Take a photo", "Set a timer for five minutes", "Navigate to Helsinki"] { XCTAssertNil(said(line, chat: true), line) }
        XCTAssertNotNil(said("Swag up", chat: true))
    }

    func testTheNamedBrowserAndSiteAreNotPartOfTheQuestion() {
        func said(_ line: String) -> PendantHIDCore.RemoteOrder? { PendantHIDCore.remoteOrder(for: line) ?? PendantHIDCore.otherOrder(for: line, atChat: false) }
        XCTAssertEqual(said("Look up ramen on Chrome"), .search("ramen", in: "Chrome"))
        XCTAssertEqual(said("Search for ramen in Safari."), .search("ramen", in: "Safari"))
        XCTAssertEqual(said("Search for lions on safari in Kenya"), .search("lions on safari in Kenya", in: nil))
        XCTAssertEqual(said("Search YouTube for cats"), .search("youtube.com/results?search_query=cats", in: nil))
        XCTAssertEqual(said("Search for YouTube"), .search("YouTube", in: nil))
        XCTAssertEqual(said("Walk to Helsinki"), .search("google.com/maps/dir/?api=1&travelmode=walking&destination=helsinki", in: nil))
        XCTAssertNil(said("Walk to the shop"))
    }
}
