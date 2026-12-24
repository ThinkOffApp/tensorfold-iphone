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

    func testParseJsonCallForm() {
        let plain = AgentToolsCore.parse("{\"name\": \"gmail_search\", \"arguments\": {\"query\": \"is:unread\"}}")
        XCTAssertEqual(plain.calls.map(\.name), ["gmail_search"])
        XCTAssertEqual(plain.calls.first?.args, ["query": "is:unread"])
        XCTAssertEqual(plain.text, "")
        let tagged = AgentToolsCore.parse("Let me look.\n<tool_call>\n{\"name\": \"set_timer\", \"arguments\": {\"minutes\": 10}}\n</tool_call>")
        XCTAssertEqual(tagged.calls.first?.args, ["minutes": "10"])
        XCTAssertEqual(tagged.text, "Let me look.")
        let fenced = AgentToolsCore.parse("```json\n{\"name\": \"drive_search\", \"parameters\": {\"query\": \"budget\"}}\n```")
        XCTAssertEqual(fenced.calls.first?.name, "drive_search")
        // Not a tool the app has, JSON after prose without the tag, and plain JSON answers all stay text.
        XCTAssertTrue(AgentToolsCore.parse("{\"name\": \"delete_everything\", \"arguments\": {}}").calls.isEmpty)
        XCTAssertTrue(AgentToolsCore.parse("Here is the format: {\"name\": \"gmail_search\", \"arguments\": {}}").calls.isEmpty)
        XCTAssertTrue(AgentToolsCore.parse("{\"name\": \"Anna\", \"age\": 3}").calls.isEmpty)
        XCTAssertEqual(AgentToolsCore.callShape("gmail_search(query=\"x\")"), "no marks, a tool name, starts with a letter")
        XCTAssertNil(AgentToolsCore.callShape("Hello there."))
    }

    func testParseLooseCallForms() {
        // </function> left out, the reply ending in the call, the tool list's own line, "function" left out, JSON arguments.
        let noClose = AgentToolsCore.parse("<tool_call>\n<function=gmail_search>\n<parameter=query>\nis:unread\n</parameter>\n</tool_call>")
        XCTAssertEqual(noClose.calls, [AgentToolsCore.Call(name: "gmail_search", args: ["query": "is:unread"])])
        XCTAssertEqual(noClose.text, "")
        let cut = AgentToolsCore.parse("<tool_call>\n<function=gmail_search>\n<parameter=query>\nflight")
        XCTAssertEqual(cut.calls, [AgentToolsCore.Call(name: "gmail_search", args: ["query": "flight"])])
        let line = AgentToolsCore.parse("<tool_call> gmail_search: is:unread </tool_call>")
        XCTAssertEqual(line.calls, [AgentToolsCore.Call(name: "gmail_search", args: ["query": "is:unread"])])
        let eq = AgentToolsCore.parse("<tool_call> =drive_search <parameter=query> budget </parameter></tool_call>")
        XCTAssertEqual(eq.calls, [AgentToolsCore.Call(name: "drive_search", args: ["query": "budget"])])
        let inner = AgentToolsCore.parse("<function=web_search>{\"query\": \"weather Berlin\"}</function>")
        XCTAssertEqual(inner.calls, [AgentToolsCore.Call(name: "web_search", args: ["query": "weather Berlin"])])
        XCTAssertTrue(AgentToolsCore.parse("<tool_call> hello there </tool_call>").calls.isEmpty)
    }

    func testAsksService() {
        func asks(_ s: String, gmail: Bool = true, calendar: Bool = true, drive: Bool = true, slack: Bool = true) -> Bool {
            AgentToolsCore.asksService(s, gmail: gmail, calendar: calendar, drive: drive, slack: slack)
        }
        for s in ["search gmail for my next flight", "Search Gmail for my next flight.", "search for flight in gmail",
                  "put it on my calendar", "put this flight on my calendar", "message my team on slack about it",
                  "message slack about my flight", "message new-channel on Slack that I will be offline",
                  "what's on my calendar tomorrow", "do I have any unread email", "check my inbox",
                  "find the budget sheet in my drive", "any new mail from the bank?", "send to slack"] {
            XCTAssertTrue(asks(s), s)
        }
        for s in ["can i code without internet?", "write an email to my boss about the delay", "what is slack",
                  "draft a polite e-mail declining the offer", "how do I drive to Berlin", "tell me a story",
                  "store the event", "send", "my hard drive is full"] {
            XCTAssertFalse(asks(s), s)
        }
        // Only the connected ones count.
        XCTAssertFalse(asks("search gmail for my next flight", gmail: false))
        XCTAssertFalse(asks("message my team on slack about it", slack: false))
        XCTAssertFalse(asks("tell me a story", gmail: false, calendar: false, drive: false, slack: false))
        // Adding to the phone's own calendar needs no connection; looking events up does.
        XCTAssertTrue(asks("put it on my calendar", gmail: false, calendar: false, drive: false, slack: false))
        XCTAssertTrue(asks("add this flight to the calendar", calendar: false))
        XCTAssertFalse(asks("what's on my calendar tomorrow", gmail: false, calendar: false, drive: false, slack: false))
        XCTAssertTrue(AgentToolsCore.serviceNudge.contains("gmail_search") && AgentToolsCore.serviceNudge.contains("slack_send"))
    }

    func testLastParameterLeftOpen() {
        let reply = "<tool_call>\n<function=slack_send>\n<parameter=channel>\n#team\n</parameter>\n<parameter=text>\nHeads up, I have a flight LF402 to Vienna on Tuesday 22 December. I'll be away that afternoon.\n</tool_call>"
        let calls = AgentToolsCore.parse(reply).calls
        XCTAssertEqual(calls.first?.name, "slack_send")
        XCTAssertEqual(calls.first?.args["channel"], "#team")
        XCTAssertEqual(calls.first?.args["text"], "Heads up, I have a flight LF402 to Vienna on Tuesday 22 December. I'll be away that afternoon.")
    }

    func testOpenApp() {
        XCTAssertEqual(AgentToolsCore.openApp("Open my calendar.")?.url, "calshow:")
        XCTAssertEqual(AgentToolsCore.openApp("show me the calendar app")?.url, "calshow:")
        XCTAssertEqual(AgentToolsCore.openApp("Open Slack")?.url, "slack://open")
        XCTAssertEqual(AgentToolsCore.openApp("ok now open slack please")?.url, "slack://open")
        XCTAssertNil(AgentToolsCore.openApp("open my calendar and add the flight"))
        XCTAssertNil(AgentToolsCore.openApp("what is on my calendar"))
        XCTAssertNil(AgentToolsCore.openApp("message my team on slack about it"))
    }

    func testServiceTool() {
        func tool(_ s: String, slack: Bool = true) -> String? {
            AgentToolsCore.serviceTool(s, gmail: true, calendar: true, drive: true, slack: slack)
        }
        XCTAssertEqual(tool("put it on my calendar"), "add_event")
        XCTAssertEqual(tool("add the flight to my calendar please"), "add_event")
        XCTAssertEqual(AgentToolsCore.serviceTool("put it on my calendar", gmail: false, calendar: false, drive: false, slack: false), "add_event")
        XCTAssertEqual(tool("message my team on slack about it"), "slack_send")
        XCTAssertEqual(tool("tell the team on Slack that I land at five"), "slack_send")
        XCTAssertEqual(tool("search slack for the release notes"), "slack_search")
        XCTAssertEqual(tool("what is on my calendar tomorrow"), "calendar_events")
        XCTAssertEqual(tool("find the budget in my drive"), "drive_search")
        XCTAssertEqual(tool("check my inbox"), "gmail_search")
        XCTAssertNil(tool("can i code without internet?"))
        XCTAssertEqual(tool("Search Slack about my flight"), "slack_search")
        XCTAssertEqual(tool("Read the message on Slack"), "slack_search")
        XCTAssertNil(tool("Don't send a message on Slack"))
        XCTAssertNil(tool("Don't add this flight to my calendar"))
        XCTAssertNil(tool("Don’t send it to Slack"))
        XCTAssertNil(tool("do not put it on my calendar"))
        XCTAssertEqual(tool("Search Slack for my flight. Do not send anything."), "slack_search")
        XCTAssertNil(tool("How do I add an event to my calendar?"))
        XCTAssertEqual(tool("Put it on my calendar."), "add_event")
        XCTAssertNil(tool("message my team on slack about it", slack: false))
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let sunday = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 21))!
        XCTAssertTrue(AgentToolsCore.toolHint("slack_send", now: sunday, calendar: cal).contains("today is Sunday 20 December 2026"))
        XCTAssertTrue(AgentToolsCore.toolHint("add_event").contains("only the add_event tool call (title, start as YYYY-MM-DD HH:MM)"))
        XCTAssertTrue(AgentToolsCore.serviceNudge(tool: "slack_send").contains("slack_send tool call (channel, text)"))
        XCTAssertEqual(AgentToolsCore.serviceNudge(tool: nil), AgentToolsCore.serviceNudge)
    }

    func testGmailAsk() {
        XCTAssertEqual(AgentToolsCore.gmailAsk("search gmail for my next flight"), "flight")
        XCTAssertEqual(AgentToolsCore.gmailAsk("Search Gmail for my next flight."), "flight")
        XCTAssertEqual(AgentToolsCore.gmailAsk("search for flight in gmail"), "flight")
        XCTAssertEqual(AgentToolsCore.gmailAsk("please check my inbox for the invoice from the bank"), "invoice bank")
        XCTAssertEqual(AgentToolsCore.gmailAsk("find my next flight in my email"), "flight")
        XCTAssertEqual(AgentToolsCore.gmailAsk("look in my mail for hotel booking"), "hotel booking")
        // Without naming Gmail: something of the user's own to look up.
        XCTAssertEqual(AgentToolsCore.gmailAsk("search for my next flight"), "flight")
        XCTAssertEqual(AgentToolsCore.gmailAsk("Search for my next flight."), "flight")
        XCTAssertEqual(AgentToolsCore.gmailAsk("find my next flight"), "flight")
        XCTAssertEqual(AgentToolsCore.gmailAsk("when is my next flight?"), "flight")
        XCTAssertEqual(AgentToolsCore.gmailAsk("what's my next flight"), "flight")
        XCTAssertEqual(AgentToolsCore.gmailAsk("look up my hotel booking"), "hotel booking")
        XCTAssertEqual(AgentToolsCore.gmailAsk("what is my next flight today"), "flight")
        XCTAssertEqual(AgentToolsCore.gmailAsk("search gmail for my next flight today"), "flight")
        // Only the user's own things that come by email, and never against their word (codexmb's cases, 20 Dec 2026).
        for s in ["check my calendar", "find my phone", "search the web for my name", "search for flights to Rome",
                  "what is my name", "when is my next meeting on the calendar", "find my notes about the trip",
                  "Check my flight without using Gmail", "Check my battery", "Check my code for errors",
                  "When is my next alarm?", "don't search my email for the invoice", "find my keys",
                  "check my flight but do not use gmail"] {
            XCTAssertNil(AgentToolsCore.gmailAsk(s), s)
        }
        for s in ["message my team on slack about it", "put it on my calendar", "can i code without internet?",
                  "write an email to my boss", "search the web for flights", "search gmail", "what is gmail",
                  "search gmail for my next"] {
            XCTAssertNil(AgentToolsCore.gmailAsk(s), s)
        }
    }

    func testClaimsLookup() {
        // The Duo, 20 Dec 2026: said with no tool call.
        XCTAssertTrue(AgentToolsCore.claimsLookup("The search for flight in Gmail returned no results."))
        XCTAssertTrue(AgentToolsCore.claimsLookup("The search for flight in Slack returned no results."))
        XCTAssertTrue(AgentToolsCore.claimsLookup("I searched your inbox and found nothing about a flight."))
        XCTAssertTrue(AgentToolsCore.claimsLookup("There are no messages about that in Slack."))
        XCTAssertTrue(AgentToolsCore.claimsLookup("I couldn't find a flight in your Gmail."))
        XCTAssertTrue(AgentToolsCore.claimsLookup("I found 3 emails about your flight."))
        XCTAssertFalse(AgentToolsCore.claimsLookup("I can search your Gmail for the flight. Should I?"))
        XCTAssertFalse(AgentToolsCore.claimsLookup("Your flight leaves at 9:40 from Berlin."))
        XCTAssertFalse(AgentToolsCore.claimsLookup("Yes, you can code on the flight with no internet."))
        XCTAssertFalse(AgentToolsCore.claimsLookup("Connect Slack in Settings first."))
    }

    func testParseToolNameAsTag() {
        // Exactly what the Duo showed as text on 20 Dec 2026.
        let duo = AgentToolsCore.parse("<gmail_search>\n<query>\nor seed\n</query>\n</tool>")
        XCTAssertEqual(duo.calls, [AgentToolsCore.Call(name: "gmail_search", args: ["query": "or seed"])])
        XCTAssertEqual(duo.text, "")
        let closed = AgentToolsCore.parse("Looking.\n<tool_call>\n<calendar_read>\n<id>abc</id>\n</calendar_read>\n</tool_call>")
        XCTAssertEqual(closed.calls, [AgentToolsCore.Call(name: "calendar_read", args: ["id": "abc"])])
        XCTAssertEqual(closed.text, "Looking.")
        let bare = AgentToolsCore.parse("<web_search>weather Berlin</web_search>")
        XCTAssertEqual(bare.calls, [AgentToolsCore.Call(name: "web_search", args: ["query": "weather Berlin"])])
        // Other tags are text: HTML, an unknown name, and a tool tag with prose after it.
        XCTAssertTrue(AgentToolsCore.parse("<b>bold</b> and <query>x</query>").calls.isEmpty)
        XCTAssertTrue(AgentToolsCore.parse("<gmail_search><query>x</query></gmail_search> is how I would search.").calls.isEmpty)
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

    /// The Duo, 21 Dec 2026: "tool_call>" without its "<" stood in a bubble above the calendar card.
    func testTagWithoutItsFirstMarkIsNeitherShownNorInTheWay() {
        let call = "<function=add_event>\n<parameter=title>\nFlight LF718\n</parameter>\n<parameter=start>\n2026-12-22 10:00\n</parameter>\n</function>\n</tool_call>"
        for (reply, words) in [("tool_call>\n" + call, ""), ("tool_call>" + call, ""), ("Sure.\ntool_call>\n" + call, "Sure.")] {
            let parsed = AgentToolsCore.parse(reply)
            XCTAssertEqual(parsed.calls.map(\.name), ["add_event"], reply)
            XCTAssertEqual(parsed.text, words)
            for end in 1...reply.count {
                let shown = AgentToolsCore.visible(String(reply.prefix(end)))
                XCTAssertTrue(words.hasPrefix(shown), "showed \(shown)")
            }
        }
        // An answer about the tag keeps it.
        let about = "Qwen4 starts a call with the tag tool_call> and then the name."
        XCTAssertEqual(AgentToolsCore.parse(about).text, about)
        XCTAssertEqual(AgentToolsCore.visible(about), about)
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
