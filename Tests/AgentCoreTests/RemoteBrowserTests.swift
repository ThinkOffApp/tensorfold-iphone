import XCTest
@testable import AgentCore

final class RemoteBrowserTests: XCTestCase {
    typealias Core = PendantHIDCore

    private func tool(_ action: String, _ text: String) -> AgentToolsCore.Call {
        AgentToolsCore.Call(name: Core.toolName, args: ["action": action, "text": text])
    }

    /// The steps for what was said, in short: "cmd+l, 400, type ramen, enter".
    private func steps(_ said: String, _ front: Core.RemoteFront, at now: Date? = nil) -> String? {
        Core.remoteOrder(for: said).map { order in
            front.steps(for: order, at: now ?? clock).map { step in
                switch step {
                case .open(let app): return "open \(app)"
                case .wait(let ms): return "\(ms)"
                case .call(let c):
                    guard case .success(let cmd) = Core.wireCommand(for: c) else { return "refused" }
                    return cmd.wire.hasPrefix("key ") ? String(cmd.wire.dropFirst(4)) : cmd.wire
                }
            }.joined(separator: ", ")
        }
    }

    private var clock = Date(timeIntervalSinceReferenceDate: 0)

    /// As VoiceRemote does it, `after` seconds after the last order: every step works, or none (`ok`), and the memory follows.
    @discardableResult
    private func say(_ said: String, _ front: inout Core.RemoteFront, after: Double = 5, ok: Bool = true) -> String? {
        clock += after
        guard let order = Core.remoteOrder(for: said) else { return nil }
        let out = steps(said, front)
        for step in front.steps(for: order, at: clock) {
            if case .open(let app) = step { if ok { front.opened(app, at: clock) } else { front.left() } }
            if case .call(let c) = step { front.did(c, ok: ok) }
            if !ok, step != .wait(Core.RemoteFront.barWait) { return out }
        }
        if case .search = order { front.searched(at: clock) }
        return out
    }

    // MARK: What is a search

    func testSearchOrders() {
        for (said, what) in [
            "Search for ramen.": "ramen", "search ramen in Berlin": "ramen in Berlin", "Google ramen near me.": "ramen near me",
            "Google for ramen": "ramen", "Search the web for cheap flights to Tokyo": "cheap flights to Tokyo",
            "Search Google for St. Pauli.": "St. Pauli.", "search online for iPhone 17": "iPhone 17",
            "Search for how tall is the Eiffel Tower?": "how tall is the Eiffel Tower?", "Search for pizza please.": "pizza",
            "Search for pizza, please": "pizza", "Google Taylor Swift": "Taylor Swift", "Search for U.S. history": "U.S. history",
            "Search for: ramen": "ramen", "Search for, ramen": "ramen", "Search: ramen": "ramen", "Search, ramen.": "ramen", "Google: ramen": "ramen",
            "Google for: ramen": "ramen", "Search for “ramen”.": "ramen", "Search for \"ramen.\"": "ramen", "Search for Köln": "Köln",
            "Google used cars": "used cars", "Google Maps of Berlin": "Maps of Berlin", "Google for Google Maps app": "Google Maps app",
            "Search for that 70s show": "that 70s show", "Search the best ramen in Berlin": "the best ramen in Berlin",
            "Google photos of cats": "photos of cats", "Search for my name": "my name",
            "Search for the best ramen restaurants in Berlin that are open on Sunday evening": "the best ramen restaurants in Berlin that are open on Sunday evening",
        ] {
            XCTAssertEqual(Core.remoteOrder(for: said), .search(what, in: nil), said)
        }
    }

    func testOpenABrowserAndSearch() {
        for (said, app) in [
            "Open Chrome and search for ramen.": "Chrome", "open Google Chrome and google ramen": "Google Chrome", "Open Safari and look up ramen": "Safari",
            "Open Chrome, and search for ramen": "Chrome", "Open Chrome. Search for ramen.": "Chrome", "Launch Firefox and then search ramen": "Firefox",
            "Switch to Microsoft Edge and search for ramen": "Microsoft Edge", "Open the Brave browser and search for ramen": "Brave",
            "Open Duck Duck Go and search for ramen": "DuckDuckGo", "Open Opera and find ramen": "Opera", "Open Edge to search for ramen": "Edge",
            "Open up Chrome and search for ramen": "Chrome", "Open Chrome and search for: ramen": "Chrome",
        ] {
            XCTAssertEqual(Core.remoteOrder(for: said), .search("ramen", in: app), said)
        }
        // This app in front: Chrome is opened with the search in its address, as before.
        XCTAssertEqual(AgentToolsCore.openApp("open Chrome and search for tom & jerry")?.url, "googlechromes://www.google.com/search?q=tom%20%26%20jerry")
        XCTAssertNil(Core.remoteOrder(for: "Open Notes and search for ramen"))
        XCTAssertNil(Core.remoteOrder(for: "Open Chrome and search"))
    }

    func testTalkIsNoSearch() {
        for talk in [
            "Search", "Search for", "Google", "Search for it", "Search for it later", "Search it", "Google it", "Google that.", "google him",
            "I will search for it later", "We should google that", "Let me search for my keys", "You can search for flights there", "He googled ramen",
            "Searching for ramen", "Research for school", "Google is a big company", "Google has announced a new phone", "Google announced a new phone",
            "Google Maps", "Google Maps is wrong again", "Google Photos", "Google Chrome", "Google's new phone", "Search is hard", "Search and you will find",
            "Search party", "Search engine optimization is boring", "Search in the drawer", "Search my bag", "Search Gmail for tickets", "Search my mail",
            "Search Slack for the invoice", "Search for the keys. Then we can go home.",
            "Search for what I told you yesterday when we were at the station and the train was late again and nobody knew why",
            "Search for " + String(repeating: "a", count: 200),
            "Google that for me.", "Google it for me when you get home", "Search that for me", "Search for it on the table",
            "Google Maps told me to turn left", "Google Docs crashed again", "Google Home, turn on the lights", "Google used to be good",
            "Google owns YouTube", "Google Maps app", "Google please", "Search the house again", "Search the house", "Search the whole flat",
            "Search for them later when we are back", "Google this and tell me", "Google, turn on the lights", "Search: it", "Search for: that",
        ] {
            XCTAssertNil(Core.remoteOrder(for: talk), talk)
        }
    }

    func testTheOtherOrdersStayAsTheyWere() {
        XCTAssertEqual(Core.remoteOrder(for: "Type search for ramen."), .tool(tool("type", "search for ramen")))
        XCTAssertEqual(Core.remoteOrder(for: "Type how are you?"), .tool(tool("type", "how are you?")))
        XCTAssertEqual(Core.remoteOrder(for: "Open Chrome."), .open("Chrome"))
        XCTAssertEqual(Core.remoteOrder(for: "Open Duck Duck Go."), .open("DuckDuckGo"))
        XCTAssertEqual(Core.remoteOrder(for: "Stop listening"), .stop)
        XCTAssertNil(Core.remoteOrder(for: "Type ."))
    }

    func testAPauseAfterTypeIsHeardAsAColon() {
        for said in ["Type: hello", "Type, hello.", "type hello"] { XCTAssertEqual(Core.remoteOrder(for: said), .tool(tool("type", "hello")), said) }
        XCTAssertEqual(Core.remoteOrder(for: "Type a: b"), .tool(tool("type", "a: b")))
    }

    func testOpenUpAndAnUnfinishedOrder() {
        for (said, app) in [
            "Open up Chrome": "Chrome", "Open up Google Chrome.": "Google Chrome", "open up the Safari app": "Safari", "Open up Duck Duck Go": "DuckDuckGo",
            "Open Chrome and": "Chrome", "Open Chrome and...": "Chrome", "Open Chrome, and": "Chrome", "Open Chrome and then": "Chrome",
            "Open Google Chrome and": "Google Chrome", "Open Safari to": "Safari", "Open up Chrome and": "Chrome", "Open Notes and": "Notes",
            "Open up Tesla": "Tesla", "Open Tesla": "Tesla", "Open Sand": "Sand",
        ] {
            XCTAssertEqual(Core.remoteOrder(for: said), .open(app), said)
        }
        for talk in ["Open up your mind", "Open your mind and", "Open up", "Open and", "Open it and", "Open up and"] {
            XCTAssertNil(Core.remoteOrder(for: talk), talk)
        }
        var front = Core.RemoteFront()
        say("Open up Chrome", &front)
        XCTAssertEqual(say("Type hello", &front), "cmd+l, 400, type hello")
        say("Go home", &front); say("Open Chrome and", &front)
        XCTAssertEqual(say("search for ramen", &front), "cmd+l, 400, type ramen, enter")
    }

    // MARK: Which apps are browsers

    func testBrowsers() {
        for name in ["Safari", "chrome", "Google Chrome", "Firefox", "Edge", "Microsoft Edge", "Brave", "Brave Browser", "DuckDuckGo", "Duck Duck Go",
                     "Opera", "Chrome browser"] {
            XCTAssertNotNil(Core.browser(name), name)
        }
        for name in ["Google", "Notes", "Google Maps", "Browser", "Settings", "", "Chromecast"] { XCTAssertNil(Core.browser(name), name) }
    }

    // MARK: Typing in a browser

    func testTheFirstTextGoesIntoTheAddressBar() {
        for app in ["Chrome", "Safari", "Google Chrome", "DuckDuckGo"] {
            var front = Core.RemoteFront()
            say("Open \(app)", &front)
            XCTAssertEqual(say("Type hello.", &front), "cmd+l, 400, type hello", app)
            XCTAssertEqual(say("Type world", &front), "type world", app)   // where the cursor is
        }
    }

    func testScrollingAndThePointerLeaveTheCursorNowhere() {
        var front = Core.RemoteFront()
        say("Open Chrome", &front)
        for said in ["Scroll down", "Scroll up", "Move right", "Pointer home", "Swipe up", "Volume up", "Mute"] { XCTAssertNotNil(say(said, &front), said) }
        XCTAssertEqual(say("Type hello", &front), "cmd+l, 400, type hello")
    }

    func testAfterAClickOrAKeyTextGoesWhereTheCursorIs() {
        for said in ["Click", "Tap here", "Press enter", "Press escape"] {
            var front = Core.RemoteFront()
            say("Open Chrome", &front)
            say(said, &front)
            XCTAssertEqual(say("Type hello", &front), "type hello", said)
        }
    }

    func testWhatTheBoardDidNotDoChangesNothing() {
        for said in ["Type hello", "Click", "Press enter"] {
            var front = Core.RemoteFront()
            say("Open Chrome", &front)
            say(said, &front, ok: false)
            XCTAssertEqual(say("Type hello", &front), "cmd+l, 400, type hello", said)
        }
        // The home flick has several parts: after a failed one nobody knows what is in front.
        var front = Core.RemoteFront()
        say("Open Chrome", &front)
        say("Go home", &front, ok: false)
        XCTAssertFalse(front.inBrowser)
    }

    func testAnOrderSaidWhileTheBrowserStillOpensWaitsForIt() {
        var front = Core.RemoteFront()
        say("Open Chrome", &front)
        XCTAssertEqual(steps("Type hello", front), "1500, cmd+l, 400, type hello")
        XCTAssertEqual(steps("Search for ramen", front, at: clock + 1), "500, cmd+l, 400, type ramen, enter")
        XCTAssertEqual(steps("Search for ramen", front, at: clock + 1.5), "cmd+l, 400, type ramen, enter")
    }

    func testAnotherAppOrTheHomeScreenEndsIt() {
        for said in ["Go home", "Open Notes", "Spotlight", "Open Google"] {
            var front = Core.RemoteFront()
            say("Open Chrome", &front)
            say(said, &front)
            XCTAssertEqual(say("Type hello", &front), "type hello", said)
        }
        var front = Core.RemoteFront()
        XCTAssertEqual(steps("Type hello", front), "type hello")   // nothing opened yet
        front.opened("Chrome", at: clock); front.left()                      // this app is in front again
        XCTAssertEqual(steps("Type hello", front), "type hello")
        say("Go home", &front); say("Open Safari", &front)
        XCTAssertEqual(steps("Type hello", front, at: clock + 5), "cmd+l, 400, type hello")
    }

    // MARK: Searching

    func testSearchInTheOpenBrowser() {
        var front = Core.RemoteFront()
        say("Open Chrome", &front)
        XCTAssertEqual(say("Search for ramen.", &front), "cmd+l, 400, type ramen, enter")
        XCTAssertEqual(say("Scroll down", &front), "scroll -5 0")
        XCTAssertEqual(say("Google sushi", &front), "cmd+l, 400, type sushi, enter")
        say("Type hello", &front); say("Click", &front)
        XCTAssertEqual(say("Search pizza", &front), "cmd+l, 400, type pizza, enter")
    }

    func testSearchOpensSafariWhenNoBrowserIsOpen() {
        for before in [nil, "Open Notes", "Go home"] {
            var front = Core.RemoteFront()
            if let before { say(before, &front) }
            XCTAssertEqual(say("Search for ramen", &front), "open Safari, 1500, cmd+l, 400, type ramen, enter")
            XCTAssertEqual(say("Search for sushi", &front), "cmd+l, 400, type sushi, enter")
        }
    }

    func testANamedBrowserIsOpenedAlsoWhenAnotherOneIs() {
        var front = Core.RemoteFront()
        say("Open Safari", &front)
        XCTAssertEqual(say("Open Firefox and search for ramen", &front), "open Firefox, 1500, cmd+l, 400, type ramen, enter")
        XCTAssertEqual(steps("Search for sushi", front, at: clock + 5), "cmd+l, 400, type sushi, enter")
    }

    /// The user may have gone to a chat by hand meanwhile, where "enter" would send the words.
    func testALateSearchOpensTheBrowserAgain() {
        var front = Core.RemoteFront()
        say("Open Chrome", &front)
        XCTAssertEqual(say("Search for ramen", &front, after: 80), "cmd+l, 400, type ramen, enter")
        XCTAssertEqual(say("Search for sushi", &front, after: 80), "cmd+l, 400, type sushi, enter")   // the last search counts
        say("Scroll down", &front, after: 60)                                                        // a scroll works anywhere
        XCTAssertEqual(say("Search for pizza", &front, after: 60), "open Chrome, 1500, cmd+l, 400, type pizza, enter")
        XCTAssertEqual(say("Search for pasta", &front), "cmd+l, 400, type pasta, enter")
    }

    func testASearchIsTypedInPlainLetters() {
        var front = Core.RemoteFront()
        say("Open Chrome", &front)
        for (said, typed) in ["Köln": "Koln", "café": "cafe", "what’s on": "what's on", "Straße": "Strasse", "smørrebrød": "smorrebrod",
                              "Ålesund – Århus": "Alesund - Arhus", "20 °C": "20 C"] {
            XCTAssertEqual(say("Search for \(said)", &front), "cmd+l, 400, type \(typed), enter", said)
        }
        XCTAssertEqual(say("Search for Москва", &front), "")   // not half of it: nothing
        XCTAssertEqual(say("Search for 東京", &front), "")
        XCTAssertEqual(Core.remoteOrder(for: "Open Chrome and search for Köln"), .search("Köln", in: "Chrome"))   // iOS opens it with all letters
    }

    func testALongSearchGoesInPieces() {
        let what = "cheap flights from Berlin to Tokyo in the first week of March"
        guard case .search(let text, nil)? = Core.remoteOrder(for: "Search for \(what)."),
              case .success(let cmd) = Core.wireCommand(for: tool("type", text)) else { return XCTFail("no search") }
        let pieces = Core.pieces(cmd.wire)
        XCTAssertGreaterThan(pieces.count, 3)
        XCTAssertEqual(pieces.map { $0.dropFirst(5) }.joined(), what)
        XCTAssertTrue(pieces.allSatisfy { !$0.hasSuffix(" ") && $0.count <= 5 + 20 })
    }
}
