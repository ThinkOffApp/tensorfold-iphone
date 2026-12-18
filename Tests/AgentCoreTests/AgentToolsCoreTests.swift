import XCTest
@testable import AgentCore

final class AgentToolsCoreTests: XCTestCase {
    func testParseStandardToolCall() {
        let reply = """
        <tool_call>
        <function=set_timer>
        <parameter=minutes>
        10
        </parameter>
        </function>
        </tool_call>
        """
        let parsed = AgentToolsCore.parse(reply)
        XCTAssertEqual(parsed.text, "")
        XCTAssertEqual(parsed.calls, [
            AgentToolsCore.Call(name: "set_timer", args: ["minutes": "10"])
        ])
    }

    func testParseBareAndMissingAngleBracket() {
        let reply = "Sure! function=set_alarm>\n<parameter=time>\n07:30\n</parameter>\n</function>"
        let parsed = AgentToolsCore.parse(reply)
        XCTAssertEqual(parsed.text, "Sure!")
        XCTAssertEqual(parsed.calls, [
            AgentToolsCore.Call(name: "set_alarm", args: ["time": "07:30"])
        ])
    }

    func testParseMultipleCalls() {
        let reply = """
        <function=save_note><parameter=text>Bike lock is 4812</parameter></function>
        <function=run_shortcut><parameter=name>Morning Briefing</parameter><parameter=input>Helsinki</parameter></function>
        """
        let parsed = AgentToolsCore.parse(reply)
        XCTAssertEqual(parsed.text, "")
        XCTAssertEqual(parsed.calls.count, 2)
        XCTAssertEqual(parsed.calls[0].name, "save_note")
        XCTAssertEqual(parsed.calls[0].arg("text"), "Bike lock is 4812")
        XCTAssertEqual(parsed.calls[1].name, "run_shortcut")
        XCTAssertEqual(parsed.calls[1].arg("name"), "Morning Briefing")
        XCTAssertEqual(parsed.calls[1].arg("input"), "Helsinki")
    }

    func testVisibleHidesFullAndPartialMarkers() {
        XCTAssertEqual(AgentToolsCore.visible("Hello world"), "Hello world")
        XCTAssertEqual(AgentToolsCore.visible("Setting it now <tool_call>\n<function=set_timer>"), "Setting it now")
        XCTAssertEqual(AgentToolsCore.visible("On it <tool_c"), "On it")
        XCTAssertEqual(AgentToolsCore.visible("On it <func"), "On it")
        XCTAssertEqual(AgentToolsCore.visible("On it function=set_ti"), "On it")
        XCTAssertEqual(AgentToolsCore.visible("<tool_call>"), "")
    }

    func testClaimsActionDetection() {
        XCTAssertTrue(AgentToolsCore.claimsAction("I've saved your bike lock code."))
        XCTAssertTrue(AgentToolsCore.claimsAction("Your timer is set for 5 minutes."))
        XCTAssertTrue(AgentToolsCore.claimsAction("The shortcut has been run."))
        XCTAssertTrue(AgentToolsCore.claimsAction("I just texted Anna."))
        XCTAssertFalse(AgentToolsCore.claimsAction("Helsinki is the capital of Finland."))
        XCTAssertFalse(AgentToolsCore.claimsAction("To set a timer, tap the Clock app."))
    }

    func testValidateTimer() {
        let ok = AgentToolsCore.validate(.init(name: "set_timer", args: ["minutes": "2,5"]))
        XCTAssertEqual(ok, .success(.setTimer(seconds: 150, label: "150 s")))

        let whole = AgentToolsCore.validate(.init(name: "set_timer", args: ["minutes": "10"]))
        XCTAssertEqual(whole, .success(.setTimer(seconds: 600, label: "10 min")))

        if case .failure = AgentToolsCore.validate(.init(name: "set_timer", args: ["minutes": "0"])) {
        } else { XCTFail("Expected failure for 0 minutes") }

        if case .failure = AgentToolsCore.validate(.init(name: "set_timer", args: ["minutes": "abc"])) {
        } else { XCTFail("Expected failure for non-numeric") }
    }

    func testValidateAlarm() {
        let ok = AgentToolsCore.validate(.init(name: "set_alarm", args: ["time": "7:05"]))
        XCTAssertEqual(ok, .success(.setAlarm(hour: 7, minute: 5, label: "07:05")))

        if case .failure = AgentToolsCore.validate(.init(name: "set_alarm", args: ["time": "25:00"])) {
        } else { XCTFail("Expected failure for 25:00") }
    }

    func testValidateEvent() {
        let tz = TimeZone(secondsFromGMT: 0)!
        let res = AgentToolsCore.validate(
            .init(name: "add_event", args: ["title": "Dentist", "start": "2026-12-12 14:30", "minutes": "45"]),
            timeZone: tz
        )
        guard case .success(.addEvent(let title, _, let mins, _)) = res else {
            return XCTFail("Expected valid event, got \(res)")
        }
        XCTAssertEqual(title, "Dentist")
        XCTAssertEqual(mins, 45)

        if case .failure = AgentToolsCore.validate(.init(name: "add_event", args: ["title": "", "start": "2026-12-12 14:30"]), timeZone: tz) {
        } else { XCTFail("Expected failure for empty title") }

        // Lengths outside 5 to 1440 minutes fall back to 60, and a huge number must not stop the app.
        for (raw, want) in [("1e300", 60), ("-1e300", 60), ("4.4", 60), ("4.5", 5), ("1440.4", 1440), ("1440.5", 60), ("90", 90)] {
            let r = AgentToolsCore.validate(.init(name: "add_event", args: ["title": "X", "start": "2026-12-12 14:30", "minutes": raw]), timeZone: tz)
            guard case .success(.addEvent(_, _, let m, _)) = r else { return XCTFail("\(raw): \(r)") }
            XCTAssertEqual(m, want, raw)
        }
    }

    func testValidateMessage() {
        let withNumber = AgentToolsCore.validate(.init(name: "send_message", args: ["to": "+358 40 123 4567", "text": "On my way"]))
        XCTAssertEqual(withNumber, .success(.sendMessage(to: "+358 40 123 4567", cleanedNumber: "+358401234567", text: "On my way")))

        let withName = AgentToolsCore.validate(.init(name: "send_message", args: ["to": "Anna", "text": "Running late"]))
        XCTAssertEqual(withName, .success(.sendMessage(to: "Anna", cleanedNumber: nil, text: "Running late")))
    }

    func testValidateRunShortcut() {
        let withInput = AgentToolsCore.validate(.init(name: "run_shortcut", args: ["name": "Log Coffee", "input": "Espresso"]))
        guard case .success(.runShortcut(let name, let input, let url)) = withInput else {
            return XCTFail("Expected valid shortcut, got \(withInput)")
        }
        XCTAssertEqual(name, "Log Coffee")
        XCTAssertEqual(input, "Espresso")
        XCTAssertEqual(url.scheme, "shortcuts")
        XCTAssertEqual(url.host, "run-shortcut")
        XCTAssertTrue(url.absoluteString.contains("name=Log%20Coffee"))
        XCTAssertTrue(url.absoluteString.contains("input=text"))
        XCTAssertTrue(url.absoluteString.contains("text=Espresso"))

        let noInput = AgentToolsCore.validate(.init(name: "run_shortcut", args: ["name": "Lights Off"]))
        guard case .success(.runShortcut(_, let emptyIn, let url2)) = noInput else {
            return XCTFail("Expected valid shortcut")
        }
        XCTAssertNil(emptyIn)
        XCTAssertFalse(url2.absoluteString.contains("input=text"))
    }

    func testCallInsideCodeBlockIsText() {
        let reply = "Example only:\n```xml\n<function=save_note>\n<parameter=text>\nmilk\n</parameter>\n</function>\n```\nThat is the format."
        let parsed = AgentToolsCore.parse(reply)
        XCTAssertTrue(parsed.calls.isEmpty)
        XCTAssertTrue(parsed.text.contains("That is the format."))
        XCTAssertTrue(AgentToolsCore.visible(reply).contains("That is the format."))
        // A real call after the example still runs.
        let both = reply + "\n<function=save_note>\n<parameter=text>\neggs\n</parameter>\n</function>"
        let p2 = AgentToolsCore.parse(both)
        XCTAssertEqual(p2.calls.count, 1)
        XCTAssertEqual(p2.calls.first?.args["text"], "eggs")
        XCTAssertFalse(AgentToolsCore.visible(both).contains("eggs"))
    }

    func testOnlyTrailingCallsRun() {
        let tilde = "Example:\n~~~xml\n<function=save_note>\n<parameter=text>\nmilk\n</parameter>\n</function>\n~~~\nDone."
        XCTAssertTrue(AgentToolsCore.parse(tilde).calls.isEmpty)
        let plain = "The format looks like <function=save_note><parameter=text>milk</parameter></function> and that is all."
        let r = AgentToolsCore.parse(plain)
        XCTAssertTrue(r.calls.isEmpty)
        XCTAssertTrue(r.text.contains("and that is all."))
        let real = "Sure.\n<function=set_timer>\n<parameter=minutes>\n10\n</parameter>\n</function>\n</tool_call>"
        let t = AgentToolsCore.parse(real)
        XCTAssertEqual(t.calls.count, 1)
        XCTAssertEqual(t.text, "Sure.")
        let two = "Okay.\n<function=set_timer><parameter=minutes>5</parameter></function>\n<function=save_note><parameter=text>x</parameter></function>"
        XCTAssertEqual(AgentToolsCore.parse(two).calls.count, 2)
    }

    func testExampleAtTheEndOfAReplyIsText() {
        let inline = "To save one, write <function=save_note><parameter=text>milk</parameter></function>"
        XCTAssertTrue(AgentToolsCore.parse(inline).calls.isEmpty)
        let tick = "Write this:\n`<function=save_note><parameter=text>milk</parameter></function>`"
        XCTAssertTrue(AgentToolsCore.parse(tick).calls.isEmpty)
        let lead = "For example:\n<function=save_note>\n<parameter=text>\nmilk\n</parameter>\n</function>"
        let u = AgentToolsCore.parse(lead)
        XCTAssertTrue(u.calls.isEmpty)
        XCTAssertTrue(u.text.contains("milk"))
        let colon = "The note command looks like this: <function=save_note><parameter=text>milk</parameter></function>"
        XCTAssertTrue(AgentToolsCore.parse(colon).calls.isEmpty)
        let wrapped = "Saving it.\n\n<tool_call>\n<function=save_note>\n<parameter=text>\neggs\n</parameter>\n</function>\n</tool_call>"
        XCTAssertEqual(AgentToolsCore.parse(wrapped).calls.count, 1)
        XCTAssertEqual(AgentToolsCore.parse("<function=save_note><parameter=text>x</parameter></function>").calls.count, 1)
    }

    func testDamagedNotesFileIsKeptAside() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tf-notes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("notes.json")
        let damaged = Data("[{\"t\":\"old note\",\"at\":1}".utf8)
        try damaged.write(to: file)
        let store = NotesStore(fileURL: file)
        let out = try store.save("new note")
        XCTAssertTrue(out.forModel.contains("kept as notes-damaged-"))
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("notes-damaged-") }
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(kept[0])), damaged)
        XCTAssertEqual(store.load().map(\.t), ["new note"])
    }

    func testNotesStoreSaveAndSearch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tf-notes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = NotesStore(fileURL: dir.appendingPathComponent("notes.json"))

        let saved1 = try store.save("My bike lock combination is 4812")
        XCTAssertEqual(saved1.forModel, "Saved.")
        XCTAssertFalse(saved1.needsAnswer)

        _ = try store.save("Wi-Fi guest password is sunbeam")

        let hit = store.search("bike combination")
        XCTAssertTrue(hit.needsAnswer)
        XCTAssertTrue(hit.forModel.contains("4812"))
        XCTAssertFalse(hit.forModel.contains("sunbeam"))

        let miss = store.search("passport")
        XCTAssertTrue(miss.needsAnswer)
        XCTAssertEqual(miss.forModel, "No saved note matches.")
    }

    func testSystemBlockStaysCompact() {
        let block = AgentToolsCore.systemBlock(now: Date(timeIntervalSince1970: 1796954400), timeZone: TimeZone(secondsFromGMT: 0)!)
        XCTAssertTrue(block.contains("set_timer: minutes"))
        XCTAssertTrue(block.contains("run_shortcut: name, input"))
        // Compactness guard: keep under 740 characters so phone prefill stays fast (650 before change_setting, 15 Dec 2026).
        XCTAssertLessThan(block.count, 740)
    }

    func testChangeSettingNamesAndValues() {
        func v(_ name: String, _ value: String) -> Result<AgentToolsCore.ValidatedAction, AgentToolsCore.ValidationError> {
            AgentToolsCore.validate(AgentToolsCore.Call(name: "change_setting", args: ["name": name, "value": value]))
        }
        XCTAssertEqual(v("Voice", "Daniel"), .success(.changeSetting(name: "voice", value: "daniel")))
        XCTAssertEqual(v("speak_answers", "OFF"), .success(.changeSetting(name: "speak", value: "off")))
        XCTAssertEqual(v("canvas", "yes"), .success(.changeSetting(name: "canvas", value: "yes")))
        XCTAssertEqual(v("temperature", "on"), .success(.changeSetting(name: "sampling", value: "on")))
        if case .success = v("canvas", "maybe") { XCTFail("canvas takes on or off") }
        if case .success = v("brightness", "on") { XCTFail("no such setting") }
        if case .success = v("voice", " ") { XCTFail("empty voice") }
        XCTAssertEqual(AgentToolsCore.onOff("Enabled"), true)
        XCTAssertEqual(AgentToolsCore.onOff("0"), false)
        XCTAssertNil(AgentToolsCore.onOff("loud"))
    }

    func testChangeSettingIsOffered() {
        let block = AgentToolsCore.systemBlock(now: Date(timeIntervalSince1970: 1796954400), timeZone: TimeZone(secondsFromGMT: 0)!)
        XCTAssertTrue(block.contains("change_setting: name (voice, speak, canvas)"))
    }

    func testPlaceToolsOnlyInSensorBuilds() {
        let date = Date(timeIntervalSince1970: 1796954400), utc = TimeZone(secondsFromGMT: 0)!
        XCTAssertFalse(AgentToolsCore.systemBlock(now: date, timeZone: utc, places: false).contains("where_am_i"))
        let with = AgentToolsCore.systemBlock(now: date, timeZone: utc, places: true)
        XCTAssertTrue(with.contains("remind_at_place: place"))
        XCTAssertEqual(AgentToolsCore.validate(AgentToolsCore.Call(name: "save_place", args: ["name": " car "])),
                       .success(.savePlace(name: "car")))
        XCTAssertEqual(AgentToolsCore.validate(AgentToolsCore.Call(name: "remind_at_place", args: ["place": "home", "text": "Water the plants"])),
                       .success(.remindAtPlace(place: "home", text: "Water the plants")))
        if case .success = AgentToolsCore.validate(AgentToolsCore.Call(name: "remind_at_place", args: ["place": "home"])) { XCTFail("needs text") }
    }
}
