import CoreGraphics
import XCTest
@testable import AgentCore

final class RemoteTapTests: XCTestCase {
    private typealias Button = RemoteTap.Button

    /// Buttons below one another, each at a place of its own.
    private func screen(_ labels: String...) -> [Button] {
        labels.enumerated().map { Button(names: [$1], frame: CGRect(x: 0, y: $0 * 50, width: 200, height: 44)) }
    }

    private func press(_ said: String, _ buttons: [Button]) -> RemoteTap.Match? {
        RemoteTap.order(for: said).map { RemoteTap.match($0, among: buttons) }
    }

    func testTheNameInEveryWayOfSayingIt() {
        for (said, name) in [
            ("tap Done", "done"), ("Tap done.", "done"), ("Click Done", "done"), ("press Settings", "settings"), ("Hit Save", "save"),
            ("select Qwen", "qwen"), ("Choose Canada", "canada"), ("Tap the Done button.", "done"), ("Tap on Done", "done"),
            ("OK, could you please tap Done?", "done"), ("tap Done please", "done"), ("Tap done now, thanks.", "done"), ("tap done thank you", "done"),
            ("Tap Done, tap Done.", "done"), ("press Not Now", "not now"), ("Tap OK", "ok"), ("tap okay", "ok"), ("Press sign in", "sign in"),
            ("tap Listen in other apps", "listen in other apps"), ("click the What’s New button", "what s new"), ("press play", "play"),
        ] {
            XCTAssertEqual(RemoteTap.order(for: said)?.name, name, said)
            XCTAssertEqual(RemoteTap.order(for: said)?.isPlain, true, said)
            XCTAssertNil(PendantHIDCore.remoteOrder(for: said), said)
        }
        for said in ["", "tap", "tap the button", "press the", "Done", "I tap Done", "tapping Done", "tap it", "tap here", "press that", "open Settings",
                     "tap the big button at the very end", "please", "click this"] {
            XCTAssertNil(RemoteTap.order(for: said), said)
        }
    }

    func testWhatWasACommandBeforeStaysOne() {
        for (said, action, text) in [
            ("tap", "click", ""), ("Tap here.", "click", ""), ("click", "click", ""), ("click it", "click", ""), ("press enter", "key", "enter"),
            ("hit return", "key", "enter"), ("press home", "key", "cmd+h"), ("press escape", "key", "esc"), ("volume up", "media", "volup"),
            ("scroll down", "scroll", ""), ("type tap done", "type", "tap done"),
        ] {
            guard case .tool(let call)? = PendantHIDCore.remoteOrder(for: said) else { XCTFail(said); continue }
            XCTAssertEqual(call.arg("action"), action, said)
            XCTAssertEqual(call.arg("text"), text, said)
        }
        XCTAssertEqual(PendantHIDCore.remoteOrder(for: "open Settings"), .open("Settings"))
        XCTAssertEqual(PendantHIDCore.remoteOrder(for: "stop listening"), .stop)
    }

    func testTheRightButton() {
        let settings = screen("Settings", "Done", "Voice, Caramel", "Wi-Fi only", "Log in", "Model 1", "Not now")
        for (said, found) in [
            ("tap done", 1), ("press the settings button", 0), ("tap voice", 2), ("choose voice", 2), ("tap wifi only", 3), ("tap login", 4), ("tap model 1", 5),
            ("tap not now", 6), ("tap dune", 1), ("tap setting", 0), ("press setings", 0),
        ] { XCTAssertEqual(press(said, settings), .found([found]), said) }
        for said in ["tap send", "tap model 2", "tap only", "tap do", "tap vo", "hit dune", "choose one", "tap one", "tap zone nine"] {
            XCTAssertEqual(press(said, settings) ?? .none, RemoteTap.Match.none, said)
        }
        XCTAssertEqual(press("tap done", []), RemoteTap.Match.none)
        // The whole name wins over a longer one that begins with it.
        XCTAssertEqual(press("tap chat", screen("Chat history", "Chat")), .found([1]))
        // A second name for the same button, such as the one for a picture.
        XCTAssertEqual(press("tap photo", [Button(names: ["Attach", "Photo"], frame: .null)]), .found([0]))
    }

    func testTalkDoesNothing() {
        let page = screen("Done", "Settings", "With friends", "Load", "Watch", "Waiter", "On device", "Release notes", "Life story")
        for said in ["press on with it", "press on regardless", "hit the road", "tap water", "click bait", "press release", "choose wisely", "press him on it",
                     "tap into it", "select a few", "press ahead", "tap dance"] {
            XCTAssertEqual(press(said, page) ?? .none, RemoteTap.Match.none, said)
        }
        for said in ["press on with it", "hit the road", "tap water", "click bait", "press release", "press ahead", "choose life", "tap into it", "press on Done"] {
            XCTAssertNotEqual(RemoteTap.order(for: said)?.isClear, true, said)
        }
        // A button of exactly this name is meant.
        XCTAssertEqual(press("tap water", screen("Water")), .found([0]))
        XCTAssertEqual(press("press on Done", screen("Done")), .found([0]))
    }

    func testTwoOfTheSameNameAndOneSeenTwice() {
        XCTAssertEqual(press("tap edit", screen("Edit", "Done", "Edit")), .several)
        XCTAssertEqual(press("tap model", screen("Model one", "Model two")), .several)
        let row = CGRect(x: 0, y: 100, width: 400, height: 50)
        XCTAssertEqual(press("tap airplane", [Button(names: ["Airplane"], frame: row), Button(names: ["Airplane"], frame: CGRect(x: 330, y: 110, width: 60, height: 30)),
                                              Button(names: ["Airplane, off"], frame: row)]), .found([0, 1]))   // a switch in its row
        XCTAssertEqual(press("tap done", [Button(names: ["Done"], frame: row), Button(names: ["Done"], frame: row.insetBy(dx: 5, dy: 5))]), .found([0, 1]))
        XCTAssertEqual(press("tap done", [Button(names: ["Done"], frame: .null), Button(names: ["Done"], frame: .null)]), .several)
    }

    func testSeriousButtonsNeedTheirFullName() {
        let page = screen("Send", "Delete chat", "Buy Premium", "Share", "Publish page", "Premium, €49", "Clear history", "Log out now")
        for (said, found) in [("tap send", 0), ("press the send button", 0), ("tap delete chat", 1), ("tap buy premium", 2), ("choose share", 3)] {
            XCTAssertEqual(press(said, page), .found([found]), said)
        }
        for said in ["tap sent", "tap sand", "tap delete", "tap buy", "tap publish", "tap premium", "tap clear", "tap log out", "tap shares"] {
            XCTAssertEqual(press(said, page), .needsFullName, said)
        }
        for label in ["Sending", "Remove", "Pay now", "Subscribe", "Post", "Reply", "Allow", "Confirm", "$4.99", "Sign out", "Disconnect Pendant"] { XCTAssertTrue(RemoteTap.isSerious(label), label) }
        for label in ["Done", "Settings", "Next", "Sign in", "Log in", "Save", "Cancel", "Back"] { XCTAssertFalse(RemoteTap.isSerious(label), label) }
    }

    func testAButtonWhoseNameEndsInNow() {
        XCTAssertEqual(press("tap buy now", screen("Buy", "Buy now")), .found([1]))
        XCTAssertEqual(press("Tap pay now, please.", screen("Pay now")), .found([0]))
        XCTAssertEqual(press("tap log out now", screen("Log out now")), .found([0]))
        XCTAssertEqual(press("tap done now", screen("Done")), .found([0]))
        XCTAssertEqual(press("tap buy", screen("Buy now")), .needsFullName)
    }

    /// The app's send buttons and tips have a second name (accessibilityInputLabels).
    func testSecondNamesOfOurOwnButtons() {
        let page = [Button(names: ["Send message", "Send"], frame: CGRect(x: 0, y: 0, width: 40, height: 40)),
                    Button(names: ["Coffee, CHF 2.00", "Buy Coffee"], frame: CGRect(x: 0, y: 50, width: 200, height: 40))]
        XCTAssertEqual(press("tap send", page), .found([0]))
        XCTAssertEqual(press("press the send button", page), .found([0]))
        XCTAssertEqual(press("tap sent", page), .needsFullName)
        XCTAssertEqual(press("tap coffee", page), .needsFullName)
        XCTAssertEqual(press("tap buy coffee", page), .found([1]))
        XCTAssertEqual(press("tap start", screen("Start free trial, then 4.99 per month")), .needsFullName)
    }

    /// Every button that the app's own source marks as destructive needs more than its first words.
    func testNoDestructiveButtonOfTheAppAnswersToItsFirstWords() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil))
        var labels: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") where line.contains("Button(") && line.contains(".destructive") {
                let texts = line.split(separator: "\"", omittingEmptySubsequences: false).enumerated().filter { $0.offset % 2 == 1 }
                labels += texts.map { $0.element.replacingOccurrences(of: #"\\\([^)]*\)"#, with: "Name", options: .regularExpression) }
            }
        }
        XCTAssertGreaterThan(labels.count, 12)
        XCTAssertTrue(labels.contains("New key") && labels.contains("Disconnect Google"), "\(labels)")
        for label in labels {
            let words = label.split(separator: " ")
            for n in words.indices.dropFirst() {
                let said = "tap " + words[..<n].joined(separator: " ")
                if case .found? = press(said, screen(label)) { XCTFail("\(said): \(label)") }
            }
        }
        XCTAssertEqual(press("tap new", screen("New chat")), .found([0]))
        XCTAssertEqual(press("tap cancel", screen("Cancel")), .found([0]))
    }

    func testAPauseBeforeTheName() {
        for heard in ["Tap", "Click.", "OK, tap"] { XCTAssertEqual(RemoteHearing.pause(after: heard), 1.4, heard) }
        for heard in ["press", "Select", "choose", "tap the", "Tap on", "Press the", "click on the", "hit the"] { XCTAssertEqual(RemoteHearing.pause(after: heard), 2.0, heard) }
        for heard in ["tap Done", "tap here", "click it", "press enter", "tap OK"] { XCTAssertEqual(RemoteHearing.pause(after: heard), 0.8, heard) }
    }

    func testOtherAppsKnowOnlyAFewNames() {
        for said in ["tap done", "press Settings", "click the back button", "tap Allow"] {
            XCTAssertEqual(RemoteTap.order(for: said).map { $0.isClear && RemoteTap.elsewhere.contains($0.name) }, true, said)
        }
        for said in ["tap send", "tap Löschen", "tap Poista", "tap Lähetä", "tap Supprimer", "tap yes", "tap leave", "press buy", "tap Настройки"] {
            XCTAssertEqual(RemoteTap.order(for: said).map { RemoteTap.elsewhere.contains($0.name) }, false, said)
        }
        XCTAssertEqual(RemoteTap.elsewhere.filter(RemoteTap.isSerious), ["allow"])
        XCTAssertEqual(RemoteTap.order(for: "tap don't allow").map { RemoteTap.elsewhere.contains($0.name) }, false)
    }

    func testTheListOfOpenApps() {
        let start = Date(timeIntervalSince1970: 1_000)
        func after(_ calls: [(String, String)], _ later: Double = 1) -> Bool {
            var front = PendantHIDCore.RemoteFront()
            for (action, text) in calls {
                front.did(AgentToolsCore.Call(name: PendantHIDCore.toolName, args: ["action": action, "text": text]), at: start)
            }
            return front.inAppList(at: start.addingTimeInterval(later))
        }
        XCTAssertFalse(after([]))
        XCTAssertTrue(after([("show", "apps")]))
        XCTAssertTrue(after([("show", "apps"), ("flick", ""), ("move", "")]))
        XCTAssertFalse(after([("show", "apps")], 31))
        XCTAssertFalse(after([("flick", "")]))
        for (action, text) in [("show", "notifications"), ("click", ""), ("tap", ""), ("key", "cmd+h"), ("home", ""), ("type", "x")] {
            XCTAssertFalse(after([("show", "apps"), (action, text)]), action + text)
        }
        var front = PendantHIDCore.RemoteFront()
        front.did(AgentToolsCore.Call(name: PendantHIDCore.toolName, args: ["action": "show", "text": "apps"]), at: start)
        front.did(AgentToolsCore.Call(name: PendantHIDCore.toolName, args: ["action": "flick", "dx": "300", "dy": "0"]), at: start)
        XCTAssertTrue(front.inAppList(at: start))
        front.did(AgentToolsCore.Call(name: PendantHIDCore.toolName, args: ["action": "flick", "dx": "0", "dy": "-300"]), at: start)
        XCTAssertFalse(front.inAppList(at: start))
        front.did(AgentToolsCore.Call(name: PendantHIDCore.toolName, args: ["action": "show", "text": "apps"]), at: start)
        front.opened("Notes", at: start)
        XCTAssertFalse(front.inAppList(at: start))
    }
}
