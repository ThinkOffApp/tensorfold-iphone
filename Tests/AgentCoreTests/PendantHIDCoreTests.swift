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
}
