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

    /// Quotation marks and letters written as codes in the JSON form: the note was cut at the first quote (24 Dec 2026).
    func testJsonArgumentsAreReadWhole() {
        let notes = [
            (#"{"name": "save_note", "arguments": {"text": "Anna said \"yes\" to the plan"}}"#, #"Anna said "yes" to the plan"#),
            (#"<function=save_note>{"text": "Anna said \"yes\" to the plan"}</function>"#, #"Anna said "yes" to the plan"#),
            (#"{"name": "save_note", "arguments": {"text": "Anna said "yes" to the plan"}}"#, #"Anna said "yes" to the plan"#),
            (#"{"name": "save_note", "arguments": {"text": "K\u00e4y kaupassa\nOsta maitoa"}}"#, "Käy kaupassa\nOsta maitoa"),
            (#"{"name": "save_note", "arguments": {"text": "the code {42}, \"a\": \"b\""}}"#, #"the code {42}, "a": "b""#),
            (#"{"name": "save_note", "arguments": {"text": "C:\\new"}}"#, #"C:\new"#),
            (#"<function=save_note>{"text": "C:\\new, \"a\": \"b\""}</function>"#, #"C:\new, "a": "b""#),
        ]
        for (reply, want) in notes { XCTAssertEqual(AgentToolsCore.parse(reply).calls.first?.args["text"], want, reply) }
        XCTAssertEqual(AgentToolsCore.parse(#"<function=save_note>{"text": "K\u00e4y \ud83d\ude00\n\"joo\""}</function>"#).calls.first?.args["text"], "K\u{e4}y \u{1F600}\n\"joo\"")
        XCTAssertEqual(AgentToolsCore.parse(#"<function=save_note>{"text": "ends in \u00"}</function>"#).calls.first?.args["text"], #"ends in \u00"#)
        for reply in [#"<function=send_message>{"to": 0401234567, "text": "hi"}</function>"#, #"{"name": "send_message", "arguments": {"to": 0401234567, "text": "hi"}}"#] {
            XCTAssertEqual(AgentToolsCore.parse(reply).calls.first?.args, ["to": "0401234567", "text": "hi"], reply)
        }
        XCTAssertTrue(AgentToolsCore.parse(#"{"name": "Anna", "arguments": {"text": "she said "yes""}}"#).calls.isEmpty)
        // Arguments on lines of their own, without commas, with a semicolon, or with a name without quotes (24 Dec 2026).
        for body in ["\"to\": \"Anna\"\n\"text\": \"I am late\"", "{\"to\": \"Anna\"\n\"text\": \"I am late\"}", "{\"to\": \"Anna\"; \"text\": \"I am late\"}",
                     "{\"to\": \"Anna\" \"text\": \"I am late\"}", "{to: \"Anna\", text: \"I am late\"}", "\"to\": \"Anna\"\ntext: \"I am late\";", "{\"to\": \"Anna\", \"text\": \"I am late\",}"] {
            XCTAssertEqual(AgentToolsCore.parse("<tool_call>\n<function=send_message>\n\(body)\n</function>\n</tool_call>").calls.first?.args, ["to": "Anna", "text": "I am late"], body)
        }
        for body in ["\"title\": \"Dentist\"\n\"start\": \"2026-12-25 10:00\"", "{\"title\": \"Dentist\"\n\"start\": \"2026-12-25 10:00\"}", "{\"title\": \"Dentist\", start:\"2026-12-25 10:00\"}"] {
            XCTAssertEqual(AgentToolsCore.parse("<function=add_event>\n\(body)\n</function>").calls.first?.args, ["title": "Dentist", "start": "2026-12-25 10:00"], body)
        }
        XCTAssertEqual(AgentToolsCore.parse("{\"name\": \"send_message\", \"arguments\": {\"to\": \"Anna\"\n\"text\": \"I am late\"}}").calls.first?.args, ["to": "Anna", "text": "I am late"])
        XCTAssertEqual(AgentToolsCore.parse("<tool_call> gmail_search: to:\"Anna\" invoice </tool_call>").calls.first?.args, ["query": "to:\"Anna\" invoice"])
        XCTAssertEqual(AgentToolsCore.parse(#"<function=save_note>{"text": "She said "no" to: Tom"}</function>"#).calls.first?.args, ["text": #"She said "no" to: Tom"#])
        // "time:" in a note or a message is its text; a time or a date without quotes is read whole.
        let loose: [(String, [String: String])] = [
            (#"<function=save_note>{"text": "Film "Dune", time: 20:00, hall 3"}</function>"#, ["text": #"Film "Dune", time: 20:00, hall 3"#]),
            ("<function=send_message>{\"to\": \"Tom\", \"text\": \"Film \"Dune\"\ntime: 20:00, hall 3\"}</function>", ["to": "Tom", "text": "Film \"Dune\"\ntime: 20:00, hall 3"]),
            (#"<function=remind_at_place>{"place": "Kino", "text": "Film "Dune", time: 20:00, hall 3"}</function>"#, ["place": "Kino", "text": #"Film "Dune", time: 20:00, hall 3"#]),
            (#"<function=run_shortcut>{"name": "Log", "input": "Film "Dune", start: 20:00"}</function>"#, ["name": "Log", "input": #"Film "Dune", start: 20:00"#]),
            ("<function=add_event>\ntitle: \"Dentist\"\nstart: 2026-12-25 10:00\n</function>", ["title": "Dentist", "start": "2026-12-25 10:00"]),
            ("<function=add_event>{\"title\": \"Dentist\", \"start\": 2026-12-25 10:00, \"minutes\": 30}</function>", ["title": "Dentist", "start": "2026-12-25 10:00", "minutes": "30"]),
            ("<function=set_alarm>\ntime: 07:30\n</function>", ["time": "07:30"]),
            ("<function=set_timer>{\"minutes\": 5 minutes}</function>", ["minutes": "5"]),
            ("<function=set_timer>minutes: 5 Minuten</function>", ["minutes": "5"]),
            ("<function=outlook_calendar>{\"days\": 3 days}</function>", ["days": "3"]),
            ("<function=slack_read>{\"id\": \"3\"\n\"text\": \"hi\"}</function>", ["id": "3", "text": "hi"]),
        ]
        for (call, args) in loose { XCTAssertEqual(AgentToolsCore.parse(call).calls.first?.args, args, call) }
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
        for s in ["Open Instagram", "open instagram.", "Please open the Instagram app", "Avaa Instagram", "open Insta"] {
            XCTAssertEqual(AgentToolsCore.openApp(s)?.url, "instagram://app", s)
        }
        XCTAssertEqual(AgentToolsCore.openApp("open WhatsApp")?.url, "whatsapp://")
        XCTAssertEqual(AgentToolsCore.openApp("open LinkedIn")?.url, "linkedin://")
        for s in ["open files and find the contract", "go to signal", "show me music", "open Instagram and post this", "how do I open Instagram"] {
            XCTAssertNil(AgentToolsCore.openApp(s), s)
        }
        for name in ["instagram", "telegram", "app store", "netflix"] {
            XCTAssertNotNil(URL(string: AgentToolsCore.openApp("open " + name)?.url ?? " "), name)
        }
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

    /// "Drive" and "mail" as plain English words (24 Dec 2026); the same sentences as BridgesCoreTest.java.
    func testServiceWordsInOrdinaryQuestions() {
        func tool(_ s: String) -> String? { AgentToolsCore.serviceTool(s, gmail: true, calendar: true, drive: true, slack: true) }
        XCTAssertEqual(tool("Search my email for the invoice, not Slack"), tool("Search my email for the invoice"))
        XCTAssertNotNil(tool("Search my email for the invoice, not Slack."))
        XCTAssertNil(tool("Do not send a message on Slack"))
        for s in ["How long does it take to drive from Helsinki to Tampere?", "Is it safe to drive after one beer?",
                  "Find a scenic drive near Munich", "Check this email for mistakes: Dear Anna, thanks", "Write a new email to my landlord about the heating",
                  "How much does it cost to mail a letter to Germany", "make a game about learning to drive", "find a 2TB hard drive",
                  "I need to buy a present on the drive home", "Show me how to write an email", "open the email app settings",
                  "Check this email for mistakes: Hi. I read your last email. Check my calendar.", "how long is my drive to work", "Find mistakes in the email below",
                  "check my email for typos", "check my email to the landlord", "what is gmail", "what is Google Drive", "find a test drive in Berlin", "draft a short email about the new office",
                  "is it bad to check email first thing in the morning", "what are the best ways to check email less often?", "list email providers",
                  "find email templates", "tell me about the latest email scams", "write a story about new mail arriving at a castle",
                  "write code to read email from an IMAP server", "get mail forwarding set up", "open a new email account", "find deleted hard drive files",
                  "find a song to play on drive home", "check whether the email is polite", "Translate this:\nCheck my inbox", "find the inventor of email", "show me the history of email",
                  "check the weather outlook for Berlin", "find the economic outlook for Germany",
                  "what is the effect of sleep on drive", "is it cheaper to go on drive or by train", "are you good at motivation and drive", "find a USB drive", "check the drive",
                  "what should I listen to on drive to work", "is it far on drive home?", "find podcasts about focus and drive",
                  "what music is good on drive", "how long is it on Drive to Rome",
                  // The film, the gear, a folder on a disk; Outlook the program.
                  "who was in Drive with Ryan Gosling?", "tell me about the actors in Drive", "My car makes a noise when it is in Drive, why?",
                  "why is my car stuck in Drive", "turn on Drive mode", "is it dangerous to leave a car in drive?", "what is a drive folder on Windows?",
                  "format the drive folder on my USB stick", "make a web page about the actors in Drive", "what song plays in Drive", "write a report on Drive", "Write me a short report on Drive",
                  // Nothing can be saved to Drive, so nothing is searched there.
                  "Save this answer to Drive", "save this chat to Drive", "upload this photo to Drive", "save it to Drive", "save this photo on Drive",
                  "Welche Schauspieler sind in Drive?", "Wer spielt in Drive mit?",
                  "does Outlook support IMAP email?", "Is Outlook better than Gmail for email?", "how is Outlook different from Apple Mail?",
                  "why can Outlook not find my email?"] {
            XCTAssertNil(tool(s), s)
            XCTAssertNil(AgentToolsCore.gmailAsk(s), s)
        }
        for s in ["search drive for the budget", "find the budget in Drive", "search my drive for the budget", "what is in my drive",
                  "open my drive", "find the contract in Google Drive", "search google docs for the plan", "list my drive files", "look in the drive for the invoice",
                  "find the presentation on Drive", "get the lease from drive", "show me what is on drive", "show my recent drive files",
                  // Plain requests for Drive (24 Dec 2026).
                  "check Drive", "What's on Drive?", "do I have a lease on Drive?", "is my lease on Drive", "search the lease on Drive and summarize it",
                  "find lease on Drive then summarize", "find the Drive document about taxes", "what's in the Drive folder Taxes?", "Search Drive: lease",
                  "whats on drive", "search drive", "Open Drive, please", "is there a lease on Drive and who signed it?", "search drive and summarize the lease",
                  "summarize the lease on Drive", "tell me what my lease on Drive says", "what files are on drive",
                  "the lease on Drive, what does it say", "Write a summary of the lease on Drive", "Write me a summary of the contract in Drive", "Please write an email based on the contract in Drive",
                  "in Drive, what does the lease say", "Is there anything about taxes on Drive?", "anything new on Drive?", "what did Anna put on Drive?", "when does the lease on Drive end", "my CV from Drive please", "do I have photos in Drive",
                  "do I have a car insurance file on Drive?", "Suche den Mietvertrag in Drive", "Was ist in Drive?", "Habe ich einen Mietvertrag in Drive?"] {
            XCTAssertEqual(tool(s), "drive_search", s)
        }
        for s in ["any new email?", "check my email", "check email", "any unread mail", "new mail from the bank", "find the email from Anna",
                  "read my latest email and write a reply", "show me my emails", "find the invoice in my email", "search mail for the invoice",
                  "is there an email from Lufthansa? check it", "read the message in my inbox", "any email about the trip?",
                  "find the flight confirmation email", "find the hotel confirmation email", "search my work email for the contract",
                  "search the web and my email for flights", "show me Anna's email", "find an email I sent to Anna last week",
                  "check whether Anna sent an email", "search my gmail account for the invoice", "Can you do this for me: check my inbox",
                  "Please do the following: search my email for the invoice"] {
            XCTAssertEqual(tool(s), "gmail_search", s)
        }
        // "This" and a colon or a first line before the request itself.
        XCTAssertEqual(tool("this is the invite:\nConcert on 22 December at 19:00\nAdd it to my calendar"), "add_event")
        XCTAssertEqual(tool("My flight is this Tuesday\nput it on my calendar"), "add_event")
        XCTAssertEqual(tool("I need this: what's on my calendar tomorrow?"), "calendar_events")
        XCTAssertEqual(tool("These are my notes:\nmeeting Anna\nPost them on slack in #team"), "slack_send")
        XCTAssertEqual(tool("Move this to 10:30 and put it on my calendar"), "add_event")
        XCTAssertEqual(tool("add this to my calendar: dentist on Friday at 10"), "add_event")
    }

    /// Outlook named, or Outlook alone connected (24 Dec 2026).
    func testOutlookTool() {
        func tool(_ s: String, gmail: Bool = true, calendar: Bool = true, outlook: Bool = true) -> String? {
            AgentToolsCore.serviceTool(s, gmail: gmail, calendar: calendar, drive: true, slack: true, outlook: outlook)
        }
        for s in ["check my Outlook inbox", "show my Outlook calendar", "find my flight in Outlook", "search my Outlook mail for the invoice"] {
            XCTAssertNil(tool(s, outlook: false), s)
            XCTAssertNil(AgentToolsCore.gmailAsk(s), s)
        }
        XCTAssertEqual(tool("add it to my Outlook calendar"), "add_event")
        let cases: [(String, String?)] = [
            ("check my Outlook inbox", "outlook_search"), ("find my flight in Outlook", "outlook_search"),
            ("search my Outlook mail for the invoice", "outlook_search"), ("show my Outlook calendar", "outlook_calendar"),
            ("what's on my outlook calendar tomorrow", "outlook_calendar"), ("show my meetings in Outlook", "outlook_calendar"),
            ("what is Outlook", nil), ("open Outlook settings", nil), ("don't use Outlook", nil), ("how do I add a signature in Outlook", nil),
            ("write an email to my boss in Outlook", nil), ("search slack for the launch", nil), ("find a scenic drive", nil),
            ("check the weather outlook for Berlin", nil), ("find the economic outlook for Germany", nil), ("show me the outlook for tech jobs", nil),
            ("check the outlook for snow this weekend", nil), ("find the change in outlook for 2027", nil),
            ("search Outlook for the invoice", "outlook_search"), ("look in Outlook for the invoice", "outlook_search"),
            ("Outlook: any new mail?", "outlook_search"), ("does Outlook have any new mail?", "outlook_search"),
            ("Any new mail? Outlook please.", "outlook_search"), ("show Outlook's inbox", "outlook_search"), ("look up my flight, Outlook", "outlook_search"),
            ("what's on my calendar tomorrow? Outlook", "outlook_calendar"),
            ("Any mail from Anna? Use Outlook", "outlook_search"), ("Outlook, when is my next flight?", "outlook_search"),
            ("check outlook", "outlook_search"), ("any new Outlook mail?", "outlook_search"), ("check my work Outlook for the contract", "outlook_search"),
        ]
        for (s, want) in cases { XCTAssertEqual(AgentToolsCore.outlookTool(s, gmail: true, calendar: true), want, s) }
        XCTAssertEqual(tool("check my Outlook inbox"), "outlook_search")
        for s in ["Outlook: any new mail?", "does Outlook have any new mail?", "Any new mail? Outlook please.", "show Outlook's inbox", "look up my flight, Outlook"] {
            XCTAssertEqual(tool(s), "outlook_search", s)
            XCTAssertNil(AgentToolsCore.gmailAsk(s), s)
        }
        XCTAssertEqual(tool("any new mail about the economic outlook?"), "gmail_search")
        XCTAssertEqual(tool("Any new mail? Don't use Outlook."), "gmail_search")
        XCTAssertEqual(tool("any mail about the outlook for 2027?"), "gmail_search")
        XCTAssertEqual(tool("any email from the bank? Outlook 2027 report"), "gmail_search")
        XCTAssertEqual(tool("find the mail: Outlook 2027"), "gmail_search")
        for s in ["Did Outlook get mail from the bank?", "can Outlook search my mail?", "can Outlook check my inbox?", "Did Outlook get an email from Anna?", "could Outlook find my email from Anna?"] {
            XCTAssertEqual(tool(s), "outlook_search", s)
        }
        // About the program, not in the mailbox: answered from what the model knows.
        for s in ["does Outlook support IMAP email?", "Is Outlook better than Gmail for email?", "how is Outlook different from Apple Mail?", "why can Outlook not find my email?"] {
            XCTAssertNil(tool(s), s)
            XCTAssertNil(tool(s, gmail: false, calendar: false), s)
        }
        XCTAssertEqual(tool("search my email for the weather outlook"), "gmail_search")
        XCTAssertEqual(tool("any new email?"), "gmail_search")
        XCTAssertEqual(tool("any new email?", gmail: false, calendar: false), "outlook_search")
        XCTAssertEqual(tool("when is my next flight", gmail: false, calendar: false), "outlook_search")
        XCTAssertEqual(tool("what's on my calendar tomorrow", gmail: false, calendar: false), "outlook_calendar")
        XCTAssertNil(tool("what's on my calendar tomorrow", gmail: false, calendar: false, outlook: false))
        XCTAssertNil(tool("search gmail for the invoice", gmail: false, calendar: false))
        XCTAssertNil(tool("what is on my Google calendar", gmail: false, calendar: false))
        XCTAssertTrue(AgentToolsCore.toolHint("outlook_calendar").contains("(days: how many days ahead)"))
    }

    /// The day and time in front of a question, once the system message's are old (24 Dec 2026: "tomorrow" was today).
    func testNowLine() {
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        var cal = Calendar(identifier: .gregorian); cal.timeZone = berlin
        let evening = cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 22))!
        _ = AgentToolsCore.systemBlock(now: evening, timeZone: berlin)
        XCTAssertEqual(AgentToolsCore.nowLine(evening.addingTimeInterval(30), timeZone: berlin), "")
        XCTAssertEqual(AgentToolsCore.nowLine(evening.addingTimeInterval(23 * 3600), timeZone: berlin), "[App: it is now Sunday 2026-12-20 21:00]\n")
    }

    /// New chat, or the end of an API answer, on an engine that keeps the message it read when the model opened: the model
    /// still has yesterday's date, so the question must bring today's.
    func testNowLineAfterAReset() {
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        var cal = Calendar(identifier: .gregorian); cal.timeZone = berlin
        let opened = cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 10))!
        let reset = opened.addingTimeInterval(24 * 3600), asked = reset.addingTimeInterval(20)
        func afterReset(readAgain: Bool) -> (line: String, canvas: Bool) {
            var held = HeldSystemMessage(readAgainAtReset: readAgain)
            _ = AgentToolsCore.systemBlock(now: opened, timeZone: berlin)
            held.opened(canvasRule: false)
            // Canvas was switched on meanwhile: the new message would have its rule.
            let canvas = held.afterReset { _ = AgentToolsCore.systemBlock(now: reset, timeZone: berlin); return true }
            return (AgentToolsCore.nowLine(asked, timeZone: berlin), canvas)
        }
        let kept = afterReset(readAgain: false)
        XCTAssertEqual(kept.line, "[App: it is now Sunday 2026-12-27 10:00]\n")
        XCTAssertFalse(kept.canvas, "the page rule still has to go with the question")
        let fresh = afterReset(readAgain: true)
        XCTAssertEqual(fresh.line, "")
        XCTAssertTrue(fresh.canvas)
    }

    /// The rule the model opened with is there again after a reset, also when Canvas was switched off since.
    func testCanvasRuleOfTheOpenedModelComesBack() {
        var held = HeldSystemMessage(readAgainAtReset: false)
        held.opened(canvasRule: true)
        XCTAssertTrue(held.afterReset { false })
        held.opened(canvasRule: false)
        XCTAssertFalse(held.afterReset { true })
    }

    func testGmailAsk() {
        XCTAssertEqual(AgentToolsCore.gmailAsk("search gmail for my next flight"), "flight")
        XCTAssertNotNil(AgentToolsCore.gmailAsk("search gmail for my next flight, no rush"))
        XCTAssertNil(AgentToolsCore.gmailAsk("find my next flight, no gmail"))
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
        // Only the user's own things that come by email, and never against their word (a reviewer's cases, 20 Dec 2026).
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

    /// Only a claim of what the user asked for makes the app ask for the call (24 Dec 2026: stories got it too). The same
    /// sentences as AgentToolsParseTest.java, and the iPhone's calls and shortcuts.
    func testClaimsNeedARequest() {
        let plainAnswers = [
            ("add more detail to the second paragraph", "I've added more detail to the second paragraph."),
            ("write a short story about a fox", "I've created a short story for you:"),
            ("when is the next Eurovision", "The event is scheduled for May 2027 in Paris."),
            ("teach me Spanish", "I have started with the basics."),
            ("how do I set a timer in Clock?", "Tap Start and the timer is set."),
            ("How do I open Clock and set a timer?", "Open Clock, tap Start and the timer is set."),
            ("Add a scene where they meet on Sunday", "I've added a scene where they meet on Sunday."),
            ("make the meeting scene funnier", "I've added more jokes to the meeting scene."),
            ("add a pause button", "I've added a pause button to the timer."),
            ("add a lap counter", "I've added a lap counter to the timer."),
            ("put the days of the week in a table, starting Monday", "I've added a row for each day."),
            ("Write an email to my boss I can send today", "I've added a polite greeting."),
            ("make a timer app", "I've created a timer app for you."),
            ("write a story about an alarm clock", "I've created a story about an alarm clock."),
            ("make a countdown timer in HTML", "I've created a countdown timer.\n```html\n<html></html>\n```"),
            ("write a poem about the sea", "I've called it 'Tide'."),
            ("what do you call a baby fox", "I have called it a kit."),
            ("Plan a day in Rome for us, starting at 9", "I've added a lunch break near the Pantheon."),
            ("Make a schedule for my study day starting at 8", "I've set aside an hour for lunch."),
            ("Tell the difference between a crow and a raven", "I've noted the main ones."),
            ("Can you keep the tone formal? Rewrite my text", "I've set a formal tone."),
            ("Keep it short", "I've noted the main points."),
            ("Rewrite the sentence in the passive voice", "I've set the voice to passive."),
            ("Write a story about two friends", "\"I've sent Mia a message,\" he said."),
            ("Add a meeting on Sunday to the story", "I've added a meeting on Sunday."),
            ("Plan a day in Rome", "I've added a visit to the Forum at 10."),
            // A question about something done before, a plan, a sentence to translate or an example.
            ("Did you add the dentist?", "Yes, I've added the dentist appointment for Friday."),
            ("Did you tell Anna?", "Yes, I've sent Anna a message."),
            ("Have you told Anna?", "Yes, I've sent Anna a message."),
            ("Is the voice male now?", "Yes, I've set the voice to male."),
            ("Make a weekly plan for my team", "I've added a meeting on Monday."),
            ("Help me plan my wedding", "I've added a visit to the venue on Friday."),
            ("Plan three days in Rome", "I've added a visit to the Vatican on Tuesday."),
            ("Create an agenda for the offsite", "I've scheduled a kick-off meeting at 9."),
            ("What is 'Ich habe Anna eine Nachricht geschickt' in English?", "It means \"I have sent Anna a message.\""),
            ("Put it in English, please", "\"I have sent Anna a message.\""),
            ("And in Finnish it is a perfect tense?", "Yes, like 'I've sent Anna a message.' in English."),
            ("Give me an example of the present perfect", "I have sent Anna a message."),
            ("Übersetze ins Englische: Ich habe Anna eine Nachricht geschickt", "I have sent Anna a message."),
            ("Käännä englanniksi: Olen lähettänyt Annalle viestin", "I have sent Anna a message."),
        ]
        for (request, reply) in plainAnswers { XCTAssertFalse(AgentToolsCore.claimsAction(request: request, reply: reply), reply) }
        let claimed = [
            ("Remember my bike lock code is 4512", "I've saved your bike lock code."),
            ("set a timer for 10 minutes", "I've started a 10 minute timer."),
            ("make it 10 minutes", "I've set the timer for 10 minutes."),
            ("add dentist tomorrow at 10", "I've added the dentist to your calendar."),
            ("Text Anna that I am late", "I've sent the message to Anna."),
            ("wake me at 7", "Your alarm is set for 7:00."),
            ("can you remind me to buy milk", "I've noted that."),
            ("yes please", "Done. The reminder has been set."),
            ("What about a timer for 10 minutes?", "I've set a timer for 10 minutes."),
            ("How about a timer for 5 minutes?", "I've started a 5 minute timer."),
            ("Is it possible to set an alarm for 7?", "Yes, I've set an alarm for 7:00."),
            ("Is it possible to set an alarm for 7?", "Yes. Your alarm is set for 7:00."),
            ("What a day. Remind me to call mum at 6", "I've set a reminder to call your mum at 6."),
            ("Tell Anna I am late", "I've texted Anna that you are late."),
            ("Let Anna know I am late", "I've sent Anna a message."),
            ("Write down my locker code 4512", "I've saved your locker code."),
            ("Keep my locker code 4512", "I've noted your locker code."),
            ("Add milk to my shopping list", "I've added milk to your shopping list."),
            ("What's the weather tomorrow, and set an alarm for 7", "It will rain. Your alarm is set for 7:00."),
            ("put milk on my shopping list", "I've added milk."),
            ("add dentist tomorrow at 10", "I've added the dentist for tomorrow."),
            ("call Margit", "I'm calling Margit now."),
            ("Please call Margit", "I've called Margit."),
            ("give Margit a call", "I'm calling Margit."),
            ("run my Morning routine", "I've run your Morning routine."),
            ("start the Lights shortcut", "The shortcut has been run."),
            // Settings, places, replies and meetings (24 Dec 2026).
            ("Set the voice to male", "I've set the voice to male."),
            ("Turn on canvas", "I've set Canvas to on."),
            ("Reply to Anna that I am late", "I've sent Anna a message."),
            ("Write to Anna that I am late", "I've sent Anna a message."),
            ("Ask Anna if she is coming", "I've sent Anna a message."),
            ("Ask Anna if she is coming", "I've messaged Anna."),
            ("Tell the team that I am late", "I've messaged the team."),
            ("Schedule a meeting with the code review team tomorrow at 10", "I've scheduled the code review meeting for tomorrow at 10:00."),
            ("Dentist on Friday at 10", "I've added your dentist appointment for Friday at 10:00."),
            ("Mark this place as home", "I've saved this place as home."),
            ("Keep the door code 4512", "I've saved the door code."),
            ("I parked here", "I've noted your parking spot."),
            ("Write a message to Anna that I'm late", "I've sent Anna a message."),
            ("Write Anna a message that I'm late", "I've sent Anna a message."),
            ("Reply to my boss that I'm ill", "I've messaged your boss."),
            ("Ask my wife if she is home", "I've messaged your wife."),
            ("plan dinner with Anna tomorrow at 7", "I've scheduled dinner with Anna for tomorrow."),
            ("create lunch with Tom at 12", "I've scheduled lunch with Tom."),
            ("make an entry for gym at 7", "I've added gym."),
            ("Tell the landlord the heating is broken", "I've messaged the landlord."),
            ("Schedule a meeting with Anna to plan the trip", "I've scheduled a meeting with Anna for Monday."),
            ("Set up a meeting to make a plan for the party on Monday at 10", "I've scheduled the meeting for Monday."),
            ("Set an appointment to make an outline with Tom", "I've scheduled the appointment for Monday."),
            ("Keep the milk on my list", "I've added milk."),
            ("I want the dentist on my schedule for Friday", "I've added your dentist appointment for Friday."),
            ("Set an alarm for 7", "\"I've set an alarm for 7.\""),
        ]
        for (request, reply) in claimed { XCTAssertTrue(AgentToolsCore.claimsAction(request: request, reply: reply), reply) }
        // After a look-up: what it found is no claim, "I've set an alarm" still is.
        XCTAssertTrue(AgentToolsCore.claimsAction(request: "What's the weather tomorrow, and set an alarm for 7", reply: "It will rain. I've set an alarm for 7:00.", lookedUp: true))
        XCTAssertFalse(AgentToolsCore.claimsAction(request: "check my calendar for the event", reply: "The event is scheduled for 10:00.", lookedUp: true))
        XCTAssertFalse(AgentToolsCore.claimsAction(request: "when is my dentist appointment", reply: "Your calendar event is set for 10:00.", lookedUp: true))
        XCTAssertFalse(AgentToolsCore.anyAction(["web_search|query=rain", "gmail_search|"]))
        XCTAssertTrue(AgentToolsCore.anyAction(["web_search|query=rain", "set_alarm|time=07:00"]))
    }

    /// The same question in other words, with something said before it, and in other languages.
    func testAskingInOtherWordsWhetherItWasDone() {
        let calendar = ["You put it on my calendar?", "So you put it on my calendar?", "Oh, did you add it to my calendar?", "Perfect, did you add it to my calendar?",
                        "Alright, did you add it to my calendar?", "Thank you, did you add it to my calendar?", "Yes, did you add it to my calendar?", "Hmm, did you add it to my calendar?",
                        "By the way, did you put it on my calendar?", "by the way did you put it on my calendar", "Just checking, did you add it to my calendar?", "And you did put it on my calendar?",
                        "Oh wait, one more thing: did you put it on my calendar?", "Great! You put it on my calendar?", "The dentist on Friday, did you add it to my calendar?",
                        "You already put it on my calendar?", "I thought you put it on my calendar", "Can I ask if you put it on my calendar?", "I want to know if you put it on my calendar",
                        "Remind me, did you put it on my calendar?", "Who put it on my calendar?", "Did it get put on my calendar?"]
        let asked = calendar + ["You added it to my calendar?", "So it's in my calendar?", "The flight is in my calendar?", "Already in my calendar?", "In my calendar already?", "Added to my calendar?",
                                "Do you know if it's in my calendar?", "Do you remember if you added it to my calendar?", "Can you confirm you added it to my calendar?", "Can you tell me when you added it?",
                                "In which calendar did you add it?", "Did you add it to my calendar? Otherwise I will forget it", "Did you add it? I need to know.", "Did you add it? I can't remember.", "Are you sure?", "Did you?",
                                "Is there an alarm for 7?", "Do I have a timer running?", "I wonder if you added it",
                                "Du hast es eingetragen?", "Lisäsit sen kalenteriin?", "Se on kalenterissa?", "Sag mal, hast du es eingetragen?", "Kiitos, tallensitko sen?",
                                "Har du lagt in det i min kalender?", "La du in det?", "Finns det i min kalender?", "¿Lo has añadido a mi calendario?", "¿Lo añadiste?", "¿Está en mi calendario?",
                                "Tu l'as ajouté à mon calendrier ?", "L’as-tu ajouté ?", "Est-ce que tu l'as ajouté ?", "Vous l'avez enregistré ?", "L'hai aggiunto al mio calendario?", "Hai salvato l'evento?", "È nel mio calendario?"]
        for s in asked {
            for reply in ["Yes, I've added it to your calendar.", "Yes. The event has been added to your calendar."] { XCTAssertFalse(AgentToolsCore.claimsAction(request: s, reply: reply), s) }
            for on in [false, true] { XCTAssertNotEqual(AgentToolsCore.serviceTool(s, gmail: on, calendar: on, drive: on, slack: on, outlook: false), "add_event", s) }
        }
        for s in calendar { XCTAssertNil(AgentToolsCore.serviceTool(s, gmail: false, calendar: false, drive: false, slack: false), s) }
        XCTAssertNil(AgentToolsCore.serviceTool("Did you add it to my calendar and will you remind me?", gmail: false, calendar: false, drive: false, slack: false))
        // A question for something, or one with a request after it.
        for s in ["Is it raining, if so set an alarm for 7", "Is it raining tomorrow and if yes wake me at 6", "Did you hear me, set an alarm for 7", "Did you hear me, alarm for 7", "Did you set the alarm? I need one for 7",
                  "Is my alarm set for 7? I need it for 6", "Didn't I tell you to set an alarm for 7?", "Is it too much to ask to have an alarm at 7?", "Is it too much to ask to have an alarm set at 7?",
                  "Hast du einen Wecker für 7 Uhr?", "Ist es spät? Dann Wecker auf 7", "Hast du es eingetragen? Dann Wecker auf 7", "Kuulitko? Herätys kello 7", "Is it raining?", "Did you add it? I'd like an alarm for 7",
                  "Did you add it and could you set an alarm for 7?", "You put an alarm for 7, ok?", "Do you remember I asked you to set an alarm for 7", "Did you add it? The alarm as well please", "¿Lo has añadido? Si no, añádelo", "Tu l'as ajouté ? Sinon ajoute-le"] {
            XCTAssertTrue(AgentToolsCore.claimsAction(request: s, reply: "I've set an alarm for 7:00."), s)
        }
        for s in ["You send Anna a message, right?", "Did you see Anna's message, reply that I'm late", "Is Anna home, if not text her that I'm late"] {
            XCTAssertTrue(AgentToolsCore.claimsAction(request: s, reply: "I've sent Anna a message."), s)
        }
        for s in ["Tell me when it is added to my calendar", "Let me know when you added it to my calendar", "See that it's put on my calendar", "Make sure you put it on my calendar", "If you know the day, put it on my calendar", "If it is on Friday, you put it on my calendar, right?"] {
            XCTAssertTrue(AgentToolsCore.claimsAction(request: s, reply: "I've added it to your calendar."), s)
        }
        XCTAssertTrue(AgentToolsCore.claimsAction(request: "Did you add it? I still need it in my calendar", reply: "Yes, I've added it to your calendar."))
        for s in ["Is my flight on Tuesday, put it on my calendar", "Did you see the invite, put it on my calendar", "Do I have a flight next week, put it on my calendar", "Is it on Friday, if so add it to my calendar",
                  "Do I have time on Friday, schedule the dentist in my calendar", "Do you have the flight, save it in my calendar", "Didn't I ask you to add it to my calendar?", "You put it on my calendar, ok?",
                  "Did you add the flight, and put the dentist on my calendar"] {
            for on in [false, true] { XCTAssertEqual(AgentToolsCore.serviceTool(s, gmail: on, calendar: on, drive: false, slack: false), "add_event", s) }
            XCTAssertTrue(AgentToolsCore.claimsAction(request: s, reply: "I've added it to your calendar."), s)
        }
        for s in ["Did Tom reply, message him on Slack that I'm late", "Do you see Tom's message, reply to him on Slack"] {
            XCTAssertEqual(AgentToolsCore.serviceTool(s, gmail: false, calendar: false, drive: false, slack: true), "slack_send", s)
        }
        XCTAssertEqual(AgentToolsCore.serviceTool("Did Tom send the message on Slack?", gmail: false, calendar: false, drive: false, slack: true), "slack_search")
    }

    /// Whatever the question and the model made of it: an event this chat has saved is not saved again.
    func testAnEventIsSavedOnce() {
        let notes = ["📅 Flight LF718 to Rome, Tue 22 Dec 14:30: adding to Calendar…", "📅 Flight LF718 to Rome, Tue 22 Dec 14:30: added to Calendar"]
        func again(_ title: String, _ start: String, _ notes: [String], _ request: String = "Zit het in mijn agenda?") -> Bool {
            AgentToolsCore.addedBefore(AgentToolsCore.Call(name: "add_event", args: ["title": title, "start": start]), request: request, notes: notes) != nil
        }
        XCTAssertTrue(again("Flight LF718 to Rome", "2026-12-22 14:30", notes))
        XCTAssertTrue(again("flight LF718", "2026-12-22 14:30", notes))
        XCTAssertTrue(again("Flight LF718 to Rome", "2026-12-22 14:30", notes, "Did you add it again?"))
        XCTAssertFalse(again("Flight LF718 to Rome", "2026-12-22 14:30", notes, "I deleted it, add it again"))
        XCTAssertFalse(again("Flight LF718 to Rome", "2026-12-23 14:30", notes))
        XCTAssertFalse(again("Dentist", "2026-12-22 14:30", notes))
        // Not saved yet: the editor was opened, or nothing was added.
        XCTAssertFalse(again("Flight LF718 to Rome", "2026-12-22 14:30", ["📅 Flight LF718 to Rome, Tue 22 Dec 14:30: opened Calendar, tap Add"]))
        XCTAssertFalse(again("Flight LF718 to Rome", "2026-12-22 14:30", []))
        XCTAssertNil(AgentToolsCore.addedBefore(AgentToolsCore.Call(name: "set_alarm", args: ["time": "14:30"]), request: "", notes: notes))
    }

    /// The event was added earlier in the chat. A question whether it was done is no reason to do it again: the app pushed
    /// the model to call add_event, or named add_event to it, and a second event was saved (24 Dec 2026).
    func testAskingWhetherItWasDoneDoesNothing() {
        let reply = "Yes, I've added it to your calendar."
        let asked = ["Did you add it?", "Have you saved it?", "Is it in my calendar?", "did you add it", "So did you add it to my calendar?", "Hey, did you add it?",
                     "Thanks! Did you add it to my calendar?", "Didn't you add it to my calendar?", "Haven’t you added it yet?", "Has it been added to my calendar?",
                     "Was the flight saved to my calendar?", "Did the event get added to my calendar?", "Did you add the dentist and set the alarm?",
                     "Are you sure you added it to my calendar?", "You added it to my calendar, right?", "It's in my calendar, right?", "Do I have it in my calendar?",
                     "Can you check if you added it to my calendar?", "Tell me if you added it", "Did you add it to my calendar? I can't see it.", "When did you add it to my calendar?",
                     "Where did you save it?", "Did you add it? Please answer yes or no", "Is it done?", "What did you add to my calendar?", "Have the flights been added to my calendar?",
                     // Finnish and German.
                     "Lisäsitkö sen?", "Lisäsitkö sen kalenteriin?", "Laitoitko sen kalenteriin", "Oletko tallentanut sen?", "Ootko lisänny sen?", "Onko se kalenterissa?", "Onks se mun kalenterissa",
                     "Kiitos! Tallensitko sen?", "Tallennettiinko se?", "Menikö se kalenteriin?", "Joko lisäsit sen?", "Lisäsit sen kalenteriin, eikö niin?", "Etkö lisännyt sitä?", "Milloin lisäsit sen?",
                     "Hast du es eingetragen?", "Hast du ihn in meinen Kalender eingetragen?", "Haben Sie es gespeichert?", "Ist es in meinem Kalender?", "Steht der Termin in meinem Kalender?",
                     "Wurde der Termin gespeichert?", "Danke! Hast du es gespeichert?", "Du hast es eingetragen, oder?", "Wann hast du es eingetragen?", "Bist du sicher, dass du es eingetragen hast?", "Hast du es schon hinzugefügt?"]
        for s in asked {
            for lookedUp in [false, true] {
                XCTAssertFalse(AgentToolsCore.claimsAction(request: s, reply: reply, lookedUp: lookedUp), s)
                XCTAssertFalse(AgentToolsCore.claimsAction(request: s, reply: "Yes, I've set an alarm for 7:00.", lookedUp: lookedUp), s)
                XCTAssertFalse(AgentToolsCore.claimsAction(request: s, reply: "Yes. The event has been added to your calendar.", lookedUp: lookedUp), s)
            }
            for connected in [false, true] {
                for outlook in [false, true] {
                    let tool = AgentToolsCore.serviceTool(s, gmail: connected, calendar: connected, drive: connected, slack: connected, outlook: outlook)
                    XCTAssertFalse(tool == "add_event" || tool == "slack_send", s)
                }
            }
        }
        // With the calendar connected it is looked up.
        XCTAssertEqual(AgentToolsCore.serviceTool("Did you add it to my calendar?", gmail: false, calendar: true, drive: false, slack: false), "calendar_events")
        XCTAssertEqual(AgentToolsCore.serviceTool("Did you send the message on Slack?", gmail: false, calendar: false, drive: false, slack: true), "slack_search")
        // More than the question: something is still to be done.
        for s in ["Did you add it? If not, add it now.", "Did you add it? Please add it to my calendar.", "Did you add it, if not do it", "Did you add it? Set an alarm for 7 too",
                  "Did you add it, and can you set an alarm for 7", "Did you hear me? Add the dentist to my calendar", "Is it possible to set an alarm for 7?", "Is it OK to add it to my calendar?",
                  "Can you add it to my calendar?", "Will you add it to my calendar?", "Have it added to my calendar", "Add it to my calendar, ok?", "Why didn't you add it to my calendar?",
                  "Have you got a timer for 10 minutes?", "Are you able to add it to my calendar?", "You didn't add it to my calendar",
                  "You can add it to my calendar, right?", "Is it too late to set an alarm for 7?", "It's on Friday at 10, add it to my calendar, right?", "Has the meeting moved? Change it in my calendar",
                  "Lisäsitkö sen? Jos et, lisää se nyt", "Voitko lisätä sen kalenteriin?", "Voisitko lisätä sen kalenteriin?", "Lisäisitkö sen kalenteriin?", "Lisäätkö sen kalenteriin?", "Laitatko herätyksen seitsemäksi?",
                  "Viitsitkö lisätä sen?", "Onko mahdollista lisätä se kalenteriin?",
                  "Hast du es eingetragen? Wenn nicht, trag es ein", "Kannst du es eintragen?", "Ist es möglich, es einzutragen?", "Trägst du es ein?", "Du trägst es ein, oder?", "Laitat sen kalenteriin, vai?"] {
            XCTAssertTrue(AgentToolsCore.claimsAction(request: s, reply: reply), s)
        }
        for s in ["Can you add it to my calendar?", "Will you add it to my calendar?", "Did you hear me? Add the dentist to my calendar", "Is it OK to add it to my calendar?"] {
            XCTAssertEqual(AgentToolsCore.serviceTool(s, gmail: false, calendar: false, drive: false, slack: false), "add_event", s)
        }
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

    func testTheFormOfACallGoesWithARequestForAPhoneTool() {
        for q in ["Remember that my test bicycle is green", "Set a timer for 3 minutes", "Wake me up at 7", "Text Anna that I am late",
                  "Add dentist tomorrow at 10 to my calendar", "Note that the door code is 4411", "Remind me to call mom at 18:00", "Tell Anna I am late",
                  "Laita ajastin viideksi minuutiksi", "Muista että autoni on kerroksessa 2", "Herätys kello 6.45", "Lähetä Annalle viesti",
                  "Kerro Annalle että olen myöhässä", "Merk dir, dass mein Fahrrad blau ist", "Weck mich um 6 Uhr 15", "Erinnere mich morgen an den Arzt"] {
            XCTAssertTrue(AgentToolsCore.mayAskTool(q), q)
        }
        for q in ["What is the capital of Finland?", "Tell me a joke", "Kerro minulle vitsi", "Miksi taivas on sininen?", "What is 17 times 23?",
                  "How long should I boil an egg?", "Was ist die Hauptstadt von Norwegen?", "Thanks!", "Who was Wakefield?"] {
            XCTAssertFalse(AgentToolsCore.mayAskTool(q), q)
        }
        let form = AgentToolsCore.callForm.replacingOccurrences(of: "function=name", with: "function=save_note")
            .replacingOccurrences(of: "parameter=name", with: "parameter=text").replacingOccurrences(of: "value", with: "My bicycle is green")
        XCTAssertEqual(AgentToolsCore.parse(form).calls.first?.args["text"], "My bicycle is green")
        for order in ["Set a timer for 3 minutes", "Please set an alarm for 6:30", "Timer 10 minutes please", "Wake me up at 7", "Remind me to call mom at 18:00", "Remember that my test bicycle is green", "Note that the door code is 4411", "Text Anna that I am late", "Add dentist tomorrow at 10 to my calendar", "Save a note: buy milk", "Jot down that the car is on level 4", "Message Tom: running late, start without me", "Laita ajastin viideksi minuutiksi", "Muista että autoni on hallissa", "Herätys kello 6.45", "Lähetä Annalle viesti että olen myöhässä", "Stell einen Timer auf 8 Minuten", "Merk dir, dass mein Fahrrad blau ist", "Weck mich um 6 Uhr 15"] {
            XCTAssertEqual(AgentToolsCore.hint(for: order), AgentToolsCore.sureHint, order)
        }
        for maybe in ["Do you remember the movie Titanic?", "Why did my timer not ring yesterday?", "What is an alarm clock?", "Write a text about dogs", "Remember the Alamo, what was it?", "How do I set a timer on an iPhone?", "Can you wake me in 20 minutes?", "Write a note about the history of alarms", "What did I ask you to remember about my bicycle?", "Send me a poem about alarms", "Text about a timer"] {
            XCTAssertEqual(AgentToolsCore.hint(for: maybe), AgentToolsCore.callHint, maybe)
        }
        XCTAssertEqual(AgentToolsCore.hint(for: "What is the capital of Finland?"), "")
        XCTAssertTrue(AgentToolsCore.callHint.contains(AgentToolsCore.callForm) && AgentToolsCore.nudge.contains(AgentToolsCore.callForm))
    }

    /// The five newest notes with "the" or "for" pushed the right one out.
    func testTheBestNoteComesBeforeNewerOnes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = NotesStore(fileURL: dir.appendingPathComponent("notes.json"))
        for note in ["The wifi password is Kiosk77", "The blue pen is for Anna", "Rent for the flat is due on the 3rd", "The dentist is on Main Street",
                     "Cake for the party", "The garage code is 1212", "Milk and bread"] { _ = try store.save(note) }
        for q in ["password for the wifi", "what is the wifi password", "wifi password"] {
            let lines = store.search(q).forModel.components(separatedBy: "\n")
            XCTAssertEqual(lines[1], "- The wifi password is Kiosk77", q)
            XCTAssertLessThanOrEqual(lines.count, 6)
            XCTAssertFalse(lines.contains("- Milk and bread"), q)
        }
        // Equal notes: the newest first. An empty query: the newest five.
        XCTAssertEqual(store.search("the").forModel.components(separatedBy: "\n")[1], "- The garage code is 1212")
        XCTAssertEqual(store.search("").forModel.components(separatedBy: "\n").dropFirst().first, "- Milk and bread")
    }

    func testAnAppSearchKeepsItsSigns() {
        XCTAssertEqual(AgentToolsCore.openApp("Open Chrome and search for black & decker")?.url, "googlechromes://www.google.com/search?q=black%20%26%20decker")
        XCTAssertEqual(AgentToolsCore.openApp("Open YouTube and search for tom & jerry")?.url, "youtube://www.youtube.com/results?search_query=tom%20%26%20jerry")
        XCTAssertEqual(AgentToolsCore.openApp("open maps and find h&m")?.url, "maps://?q=h%26m")
        XCTAssertEqual(AgentToolsCore.openApp("open Chrome and search for c++ tutorial")?.url, "googlechromes://www.google.com/search?q=c%2B%2B%20tutorial")
        XCTAssertEqual(AgentToolsCore.openApp("open google maps and find café 東京")?.url, "comgooglemaps://?q=caf%C3%A9%20%E6%9D%B1%E4%BA%AC")
    }

    func testShortWordsFindTheirNote() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = NotesStore(fileURL: dir.appendingPathComponent("notes.json"))
        _ = try store.save("The TV pin is in the drawer")
        for i in 1...6 { _ = try store.save("Shopping list number \(i) for the week") }
        XCTAssertTrue(store.search("TV").forModel.contains("drawer"))
        XCTAssertTrue(store.search("my TV").forModel.contains("drawer"))
        XCTAssertFalse(store.search("TV").forModel.contains("Shopping"))
        _ = try store.save("\u{6211}\u{7684}\u{96FB}\u{8A71}\u{865F}\u{78BC}\u{662F} 5")
        XCTAssertTrue(store.search("\u{96FB}\u{8A71}").forModel.contains("5"))
        XCTAssertTrue(store.search("\u{96FB}\u{8A71}\u{865F}\u{78BC}").forModel.contains("5"))
        _ = try store.save("Our trip to K\u{F6}ln is on Friday")
        XCTAssertFalse(store.search("\u{F6}l").forModel.contains("trip"))
        _ = try store.save("Koodi on y\u{F6}ll\u{E4} 4711")
        XCTAssertTrue(store.search("y\u{F6}").forModel.contains("4711"))
        _ = try store.save("\u{C5C4}\u{B9C8} \u{C804}\u{D654}\u{BC88}\u{D638}\u{B294} 5551234")
        XCTAssertTrue(store.search("\u{C804}\u{D654}").forModel.contains("5551234"))
        _ = try store.save("The PCs are in the cellar")
        XCTAssertTrue(store.search("PC").forModel.contains("cellar"))
        XCTAssertEqual(store.search("CD").forModel, "No saved note matches.")
        XCTAssertEqual(store.search(" ").forModel.components(separatedBy: "\n").count, 6)
    }
}
