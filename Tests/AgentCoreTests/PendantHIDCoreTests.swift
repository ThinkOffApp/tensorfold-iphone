import XCTest
@testable import AgentCore

final class PendantHIDCoreTests: XCTestCase {
    func testMoveClampsAndFormats() {
        let call = AgentToolsCore.Call(name: "phone_control", args: ["action": "move", "dx": "5000", "dy": "-40"])
        guard case .success(let cmd) = PendantHIDCore.wireCommand(for: call) else {
            return XCTFail("Expected valid move command")
        }
        XCTAssertEqual(cmd.wire, "move 2000 -40")
    }

    func testHugeAndEndlessNumbersDoNotCrash() {
        func wire(_ dy: String) -> String? {
            let call = AgentToolsCore.Call(name: "phone_control", args: ["action": "move", "dx": "0", "dy": dy])
            if case .success(let cmd) = PendantHIDCore.wireCommand(for: call) { return cmd.wire }
            return nil
        }
        XCTAssertEqual(wire("1e300"), "move 0 2000")
        XCTAssertEqual(wire("-1e20"), "move 0 -2000")
        XCTAssertEqual(wire("12.4"), "move 0 12")
        XCTAssertNil(wire("-inf"))
        XCTAssertNil(wire("nan"))
    }

    func testClickHomeResetAndType() {
        for (args, expected) in [
            (["action": "click"], "click"),
            (["action": "home"], "home"),
            (["action": "reset"], "reset"),
            (["action": "type", "text": "hello\nworld"], "type hello world"),
            (["action": "key", "text": "cmd+space"], "key cmd+space"),
        ] {
            let call = AgentToolsCore.Call(name: "phone_control", args: args)
            guard case .success(let cmd) = PendantHIDCore.wireCommand(for: call) else {
                return XCTFail("Expected success for \(args)")
            }
            XCTAssertEqual(cmd.wire, expected)
        }
    }

    func testRejectsUnknownKeyOrAction() {
        let badKey = AgentToolsCore.Call(name: "phone_control", args: ["action": "key", "text": "rm -rf"])
        if case .success = PendantHIDCore.wireCommand(for: badKey) {
            XCTFail("Expected invalid key to be rejected")
        }
        let badAction = AgentToolsCore.Call(name: "phone_control", args: ["action": "shell"])
        if case .success = PendantHIDCore.wireCommand(for: badAction) {
            XCTFail("Expected invalid action to be rejected")
        }
    }

    func testParseReplyOkAndErr() {
        XCTAssertEqual(PendantHIDCore.parseReply("7 ok"), PendantHIDCore.Reply(id: 7, ok: true, detail: ""))
        XCTAssertEqual(PendantHIDCore.parseReply("12 err Bluetooth HID not paired\n"),
                       PendantHIDCore.Reply(id: 12, ok: false, detail: "Bluetooth HID not paired"))
        XCTAssertNil(PendantHIDCore.parseReply("btn home"))
    }

    func testSystemBlockIncludesPendantOnlyWhenEnabled() {
        let without = AgentToolsCore.systemBlock(pendant: false)
        XCTAssertFalse(without.contains("phone_control:"))
        let with = AgentToolsCore.systemBlock(pendant: true)
        XCTAssertTrue(with.contains("phone_control:"))
    }

    func testDirectVoiceCommandMappingAndScrollWireOrder() {
        guard let up = PendantHIDCore.directCall(for: "Scroll up."),
              case .success(let upCmd) = PendantHIDCore.wireCommand(for: up) else {
            return XCTFail("Expected Scroll up to map to vertical scroll")
        }
        XCTAssertEqual(upCmd.wire, "scroll 5 0")

        guard let right = PendantHIDCore.directCall(for: "Move cursor right please"),
              case .success(let rightCmd) = PendantHIDCore.wireCommand(for: right) else {
            return XCTFail("Expected move cursor right to map")
        }
        XCTAssertEqual(rightCmd.wire, "move 120 0")

        guard let typed = PendantHIDCore.directCall(for: "Type Hello World"),
              case .success(let typedCmd) = PendantHIDCore.wireCommand(for: typed) else {
            return XCTFail("Expected type command to preserve casing")
        }
        XCTAssertEqual(typedCmd.wire, "type Hello World")

        XCTAssertNil(PendantHIDCore.directCall(for: "Tell me about my flight to China"))

        let chromeSearch = AgentToolsCore.openApp("Open chrome and search for Ramen")
        XCTAssertEqual(chromeSearch?.name, "Chrome")
        XCTAssertEqual(chromeSearch?.url, "googlechromes://www.google.com/search?q=ramen")
    }

    func testOpenTakesPoliteEndings() {
        for (said, app) in ["Open Google Home app": "Google Home", "Open Google Home app please": "Google Home", "Open Tesla app please.": "Tesla",
                            "Open Tesla app, please.": "Tesla", "Open Tesla app, please now": "Tesla", "Open Tesla now please": "Tesla", "Open Tesla": "Tesla"] {
            XCTAssertEqual(PendantHIDCore.directOpenAppName(for: said), app, said)
        }
        XCTAssertEqual(PendantHIDCore.remoteOrder(for: "Open Google Home app please"), .open("Google Home"))
        XCTAssertNil(PendantHIDCore.directOpenAppName(for: "Open the message, please"))
    }

    func testVoiceRemoteTakesOnlyCommands() {
        func wire(_ raw: String) -> String? {
            guard case .tool(let call)? = PendantHIDCore.remoteOrder(for: raw),
                  case .success(let cmd) = PendantHIDCore.wireCommand(for: call) else { return nil }
            return cmd.wire
        }
        XCTAssertEqual(wire("Go home."), "key cmd+h")
        XCTAssertEqual(wire("Scroll down."), "scroll -5 0")
        XCTAssertEqual(wire("Type hello from my phone."), "type hello from my phone")
        XCTAssertEqual(wire("Type how are you?"), "type how are you?")
        XCTAssertEqual(wire("Reset pendant"), "reset")
        XCTAssertEqual(PendantHIDCore.remoteOrder(for: "Open Notes."), .open("Notes"))
        XCTAssertEqual(PendantHIDCore.remoteOrder(for: "Stop listening."), .stop)
        for talk in ["show me", "go to sleep", "I opened the window", "what a nice day", "bring up the kids", "", "We should open a bottle of wine tonight"] {
            XCTAssertNil(PendantHIDCore.remoteOrder(for: talk), talk)
        }
    }

    private func sent(_ raw: String) -> [String] {
        guard case .tool(let call)? = PendantHIDCore.remoteOrder(for: raw), case .success(let cmd) = PendantHIDCore.wireCommand(for: call) else { return [] }
        return PendantHIDCore.strokes(cmd.wire)
    }

    /// The wheel moves a page 3 points, the wrong way, and swipes left the pointer at the top edge, where the next one
    /// opened Control Center (a tester's Duo, 27 Dec 2026).
    func testScrollsAndSwipesAreStrokesInsideTheWindow() {
        XCTAssertEqual(sent("Scroll down."), ["home down", "move 200 -180 40", "flick 0 -300"])
        XCTAssertEqual(sent("Swipe up."), sent("Scroll down."))
        XCTAssertEqual(sent("Scroll up."), ["home", "move 200 200 40", "flick 0 300"])
        XCTAssertEqual(sent("Swipe down"), sent("Scroll up"))
        XCTAssertEqual(sent("Scroll down more"), sent("Scroll down") + sent("Scroll down"))
        XCTAssertEqual(sent("Scroll right"), ["home down", "move 200 -300 40", "flick -180 0"])
        XCTAssertEqual(PendantHIDCore.strokes("scroll -50 0").filter { $0.hasPrefix("flick") }.count, 4)
        for other in ["type scroll 5 0", "type show apps", "key enter", "click", "move 120 0", "home down", "scroll 0 0"] {
            XCTAssertEqual(PendantHIDCore.strokes(other), [other])
        }
    }

    func testTheSystemsScreensByTheNamesPeopleSay() {
        for said in ["App switcher", "Open app switcher.", "Open the app switcher", "Show me the open apps", "Show all apps", "Recent apps", "Switch apps", "Go to app switcher"] {
            XCTAssertEqual(sent(said).last, "release", said)
            XCTAssertTrue(sent(said).contains("press_for 3000"), said)
        }
        for said in ["Open notifications", "Show my notifications", "Notification center"] { XCTAssertEqual(sent(said), PendantHIDCore.strokes("show notifications"), said) }
        for said in ["Open Control Center.", "Top tab", "Open the top tab", "Quick settings"] { XCTAssertEqual(sent(said), PendantHIDCore.strokes("show controls"), said) }
        // Another app comes from there: the next text does not go into the browser's address bar.
        var front = PendantHIDCore.RemoteFront()
        front.opened("Chrome")
        if case .tool(let call)? = PendantHIDCore.remoteOrder(for: "App switcher") { front.did(call) }
        XCTAssertFalse(front.inBrowser)
        // Apps and talk stay what they were.
        XCTAssertEqual(PendantHIDCore.remoteOrder(for: "Open Settings"), .open("Settings"))
        XCTAssertEqual(PendantHIDCore.remoteOrder(for: "Open App Store"), .open("App Store"))
        for talk in ["I like the app switcher", "the apps are slow", "we should open all the apps tonight"] { XCTAssertNil(PendantHIDCore.remoteOrder(for: talk), talk) }
    }

    func testABoardThatRestartsIsNotToldToTheChat() {
        var p = PendantHIDCore.Presence()
        XCTAssertFalse(p.down(mayReturn: true))   // never there: nothing to wait for
        XCTAssertFalse(p.waiting)
        XCTAssertTrue(p.up())
        for _ in 0..<2 {   // into the camera mode and out of it, 20 s each
            XCTAssertFalse(p.down(mayReturn: true))
            XCTAssertTrue(p.waiting && p.told)
            for _ in 0..<20 { XCTAssertFalse(p.second()) }
            XCTAssertFalse(p.up())
            XCTAssertFalse(p.waiting)
            XCTAssertFalse(p.second())
        }
    }

    func testALinkThatStaysAwayIsToldOnce() {
        var p = PendantHIDCore.Presence()
        XCTAssertTrue(p.up())
        XCTAssertFalse(p.down(mayReturn: true))
        for _ in 0..<10 { XCTAssertFalse(p.second()) }
        XCTAssertFalse(p.down(mayReturn: true))   // a failed try to connect does not start the count again
        XCTAssertEqual((0..<40).filter { _ in p.second() }, [19])
        XCTAssertFalse(p.told || p.waiting)
        XCTAssertTrue(p.up())
    }

    func testDisconnectAndBluetoothOffAreToldAtOnce() {
        var p = PendantHIDCore.Presence()
        XCTAssertTrue(p.up())
        XCTAssertTrue(p.down(mayReturn: false))
        XCTAssertFalse(p.down(mayReturn: false))
        XCTAssertTrue(p.up())
        XCTAssertFalse(p.down(mayReturn: true))
        XCTAssertTrue(p.down(mayReturn: false))   // switched off while waiting
        XCTAssertFalse(p.told || p.waiting)
    }

    func testBoardLogLineIsNotAnAnswer() {
        XCTAssertTrue(PendantHIDCore.replies("blog 50408 ble: conn 1: the app's phone (2 known)").isEmpty)
        XCTAssertEqual(PendantHIDCore.replies("1 ok").map(\.id), [1])
        XCTAssertEqual(PendantHIDCore.replies("2 err unknown key\n3 ok").map(\.ok), [false, true])
    }

    func testLongTextGoesInPieces() {
        for t in ["hello", "The quick brown fox jumps over the lazy dog again", "abcdefghijklmnopqrstuvwxyz0123456789", "a b c d e f g h i j k"] {
            let bodies = PendantHIDCore.pieces("type " + t).map { String($0.dropFirst(5)) }
            XCTAssertEqual(bodies.joined(), t)
            for b in bodies { XCTAssertEqual(b, b.trimmingCharacters(in: .whitespaces)); XCTAssertFalse(b.isEmpty) }
        }
        XCTAssertEqual(PendantHIDCore.pieces("click"), ["click"])
    }

    func testHomeFlickStartsAtTheBottomAndIsOneStroke() {
        let steps = PendantHIDCore.homeFlick
        XCTAssertEqual(steps.first, "home down")
        XCTAssertEqual(steps.filter { $0.hasPrefix("flick 0 -") }.count, 1)
        XCTAssertFalse(steps.contains { $0.hasPrefix("press") || $0.hasPrefix("click") })
    }
}
