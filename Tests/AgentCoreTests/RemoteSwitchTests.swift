import XCTest
@testable import AgentCore

final class RemoteSwitchTests: XCTestCase {
    func testWords() {
        let said: [(String, RemoteSwitch)] = [
            ("Turn on the flashlight", .flashlight(true)), ("Flashlight off", .flashlight(false)), ("Switch off my torch", .flashlight(false)),
            ("Open the flashlight", .flashlight(true)), ("Turn on Wi-Fi", .wifi(true)), ("Turn the wifi off", .wifi(false)), ("Disable Wi-Fi", .wifi(false)),
            ("Brightness up", .brightness(.up)), ("Make the screen brighter", .brightness(.up)), ("Brighter", .brightness(.up)), ("Dim the screen", .brightness(.down)),
            ("Lower the brightness", .brightness(.down)), ("Max brightness", .brightness(.to(100))), ("Lowest brightness", .brightness(.to(0))),
            ("Set the brightness to 50%", .brightness(.to(50))), ("Set brightness to thirty percent", .brightness(.to(30))),
        ]
        for (line, want) in said {
            XCTAssertEqual(RemoteSwitch.order(for: line), want, line)
            // Each is a command already, never new talk that is taken for one.
            guard case .answer? = PendantHIDCore.remoteOrder(for: line) ?? PendantHIDCore.otherOrder(for: line, atChat: false) else { XCTFail(line); continue }
        }
        for line in ["Bluetooth on", "Turn off dark mode", "Set brightness to 500", "Change the brightness", "Take a screenshot", "What time is it"] { XCTAssertNil(RemoteSwitch.order(for: line), line) }
    }

    func testTheShortcutsWords() {
        XCTAssertEqual(RemoteSwitch.flashlight(true).word(now: 0), "flashlight on")
        XCTAssertEqual(RemoteSwitch.wifi(false).word(now: 0), "wifi off")
        XCTAssertEqual(RemoteSwitch.brightness(.up).word(now: 0.43), "brightness 60")
        XCTAssertEqual(RemoteSwitch.brightness(.up).word(now: 0.95), "brightness 100")
        XCTAssertEqual(RemoteSwitch.brightness(.down).word(now: 0.1), "brightness 0")
        XCTAssertEqual(RemoteSwitch.brightness(.to(47)).word(now: 1), "brightness 50")
    }

    func testAskedOnce() {
        let start = Date(timeIntervalSince1970: 1000)
        var w = RemoteSwitch.Waiting()
        XCTAssertEqual(w.take(at: start), "nothing")
        w.put("wifi on", at: start)
        XCTAssertEqual(w.take(at: start + 3), "wifi on")
        XCTAssertTrue(w.taken)
        XCTAssertEqual(w.take(at: start + 4), "nothing")
        w.put("wifi off", at: start)
        XCTAssertEqual(w.take(at: start + 60), "nothing")
        XCTAssertFalse(w.taken)
        w.put("wifi off", for: RemoteSwitch.Waiting.first, at: start)
        XCTAssertEqual(w.take(at: start + 50), "wifi off")
    }
}
