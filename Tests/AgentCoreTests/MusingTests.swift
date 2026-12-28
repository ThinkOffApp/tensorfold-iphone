import XCTest
@testable import AgentCore

/// The same lines as the Android app's MusingTest.
final class MusingTests: XCTestCase {
    private let s26 = "The user just said \"hello\" - a simple greeting. No tool needed, just a friendly response. Hi Markus! How can I help?"

    /// Every beginning of `s`, as Android counts them.
    private func beginnings(_ s: String) -> [String] { (0...s.count).map { String(s.prefix($0)) } }

    func testOpenings() {
        XCTAssertEqual(Musing.strip(s26, finished: true), "Hi Markus! How can I help?")
        XCTAssertEqual(Musing.strip("Hello! How are you?"), "Hello! How are you?")
        XCTAssertEqual(Musing.strip("The user manual says to hold the button.", finished: true), "The user manual says to hold the button.")
        XCTAssertEqual(Musing.strip("The capital of Finland is Helsinki."), "The capital of Finland is Helsinki.")
        XCTAssertEqual(Musing.strip("The us"), "", "held while it may become thoughts")
        XCTAssertEqual(Musing.strip("Okay, the user wants the weather. I should check it.\nIt is 5 degrees.", finished: true), "It is 5 degrees.")
        XCTAssertEqual(Musing.strip("The user asks for a joke. Why did the chicken cross the road? To get to the other side.", finished: true),
                       "Why did the chicken cross the road? To get to the other side.")
        XCTAssertEqual(Musing.strip("The user just said hello"), "", "an opening sentence still being written is held")
        XCTAssertEqual(Musing.strip("The user just said hello.", finished: true), "", "a reply that is only thoughts shows nothing")
        XCTAssertEqual(Musing.strip("Hi! I should mention it is late.", finished: true), "Hi! I should mention it is late.")
        XCTAssertEqual(Musing.strip("The user's name is Markus. I should greet him. Hi Markus!", finished: true), "Hi Markus!")
        XCTAssertEqual(Musing.strip("Paris is t"), "Paris is t", "a name with another verb is not held back")
        XCTAssertEqual(Musing.strip("The user is in Berlin. It is 5.", finished: true, strict: true), "It is 5.")
        XCTAssertEqual(Musing.strip("The user is asking for the time. The user is in Berlin. It is 5.", finished: true), "It is 5.")
    }

    /// An answer that talks about a user or a person is an answer.
    func testAnswersStayWhole() {
        for answer in [
            "Markus is a legendary red wine from Pomerol. It is made from Merlot.", "Markus.", "User",
            "The user is authenticated with a password. Then a token is made. It ends.",
            "The person is responsible for the taxes.", "The person who invented it was Alexander Graham Bell.",
            "The user is asked for a password. The server checks it.",
            "The user's password is never stored. A hash is.", "The user needs an account. The user has one key.",
            "The user wants to log in. The server checks the password.",
            "The user is trying to log in. The server says no.", "The user's request goes to the server. It answers.",
            "The user is created. Hello World is printed.",
            "The user is authenticated. So the user has a token. It ends.", "User manual: press the button.",
            "Einstein said that God does not play dice. I must add that he was wrong.",
            "Markus wants pizza. He comes at 7.", "Markus said I should answer him. Call him at 7.",
            "Markus asked about dinner. I can give you a recipe: soup.", "It just works. No tool needed.", "Sure",
            "Berlin",
        ] { XCTAssertEqual(Musing.strip(answer, finished: true), answer) }
    }

    /// Thoughts in other words: neither shown nor read aloud, at no moment while the reply comes in.
    func testThoughts() {
        for (thought, answer) in [
            ("The user wants a joke about cats. ", "Why did the cat sit down? It was tired."),
            ("The user wants information about Rome. ", "Rome is old."),
            ("Okay, the user wants help with a poem. ", "Here it is: roses are red."),
            ("Hmm, the user is logged in. ", "Fine."),
            ("So the user has a cat. ", "Nice!"),
            ("The user's message is a simple hello. ", "Hi there!"),
            ("The user's question is about Rome. ", "Rome is old."),
            ("The user is trying to test me. ", "Yes, I can hear you."),
            ("The user needs a short answer. ", "Paris."),
            ("The user needs help. ", "What is wrong?"),
            ("The user would like a song. ", "La la."),
            ("The user is Markus and he wants a greeting. ", "Hello Markus!"),
            ("The user is Markus. ", "Hello Markus!"),
            ("The user is in Berlin. ", "Hi! It is cold."),
            ("Markus just said hello. No tool needed, just a friendly response. ", "Hi Markus!"),
            ("Anna asks for the time. I should answer briefly. ", "It is 5."),
        ] {
            XCTAssertEqual(Musing.strip(thought + answer, finished: true), answer, thought)
            for part in beginnings(thought + answer) { XCTAssertTrue(answer.hasPrefix(Musing.strip(part)), "shown at: " + part) }
        }
    }

    /// Every streamed beginning gives a beginning of the whole reply's result.
    func testGrowsOnly() {
        for full in [
            s26,
            "Hello there, Markus. Nice to see you.", "The user asks for a joke. Why? Because.",
            "The user is authenticated with a password. Then a token is made.",
            "The user's name is Markus. I should greet him. Hi!", "Markus said he wants pizza. He comes at 7.",
            "So the user manual says. Yes.", "Okay, the user has it. Yes.", "The user is in Berlin. Hi! It is cold.",
            "Sure thing. Yes.",
        ] {
            let whole = Musing.strip(full, finished: true)
            for part in beginnings(full) { XCTAssertTrue(whole.hasPrefix(Musing.strip(part)), "at: " + part) }
        }
    }

    func testOrWhole() {
        XCTAssertEqual(Musing.orWhole("The user just said hello."), "The user just said hello.", "only thoughts: shown as written")
        XCTAssertEqual(Musing.orWhole("The user said hi. Hi!"), "Hi!")
    }

    /// Thinking about the app's tools, on the RedMagic, 24 Dec 2026.
    func testTools() {
        for (reply, answer) in [
            ("The user wants to save a note. The tool to use is save_note with the text parameter.", ""),
            ("The user wants to call \"TestPerson99\". Looking at the available tools, I see send_message which sends a message (the user taps Send), but there's no \"call\" tool available. The tools are: set_timer, set_alarm, add_event, send_message, save_note, search_notes.\n\nSince there's no calling tool available, I cannot make a phone call. I should let the user know this limitation. However, I could offer to send a message instead if that's what they need. But the request is specifically to \"call\" someone, so I should inform them that calling isn't supported with the available tools.\n\nActually, let me reconsider. The user said \"Call TestPerson99\" - this is a request to make a phone call. I don't have a calling tool. I should inform the user that I can't make calls but can send a message if they'd like.\n\nI cannot make a phone call with the available tools, but I can send a message to TestPerson99 if you'd like.", "I cannot make a phone call with the available tools, but I can send a message to TestPerson99 if you'd like."),
            ("The user wants the weather. I don't have a weather tool. I'm sorry, I can't look up the weather.", "I'm sorry, I can't look up the weather."),
            ("The user asks about the lights. There's no tool for that.\n\nI can't switch lights.", "I can't switch lights."),
            // The iPhone's own tools.
            ("The user wants the lights off. The tool to use is run_shortcut.\n\nWhich shortcut turns them off?", "Which shortcut turns them off?"),
        ] {
            XCTAssertEqual(Musing.strip(reply, finished: true), answer)
            for part in beginnings(reply) { XCTAssertTrue(answer.hasPrefix(Musing.strip(part)), "shown at: " + part) }
        }
        for whole in [
            "The user wants to log in. The tool to use is ssh.", "I don't have a tool for that, sorry.",
            "There is no tool available for this. You can use the Clock app.",
            "The user is created with send_message(to, text). It returns 0.",
        ] { XCTAssertEqual(Musing.strip(whole, finished: true), whole) }
    }

    /// After a thought the answer stays, whole; when only an apology or nothing is left, so does what the app cannot do.
    func testAnswerAfterAThought() {
        for (reply, answer) in [
            ("The user wants to know who invented the telephone. The person who invented the telephone was Alexander Graham Bell. He was born in 1847.", "The person who invented the telephone was Alexander Graham Bell. He was born in 1847."),
            ("The user is asking what I can do. I can answer questions, write texts and set timers. I can also make drawings.", "I can answer questions, write texts and set timers. I can also make drawings."),
            ("The user asks if I can speak Finnish. Yes, I can reply in Finnish.", "Yes, I can reply in Finnish."),
            ("The user asks for the time. I will answer briefly. It is 5.", "It is 5."),
            ("The user is asking for the weather. I'm sorry, but I don't have any tool to check the weather.", "I'm sorry, but I don't have any tool to check the weather."),
            ("The user asked about Dr. Smith. He is a dentist.", "He is a dentist."),
            ("The user wants the weather. I don't have a weather tool.", "I don't have a weather tool."),
            ("The user wants the weather. I don't have a weather tool. I'm sorry.", "I don't have a weather tool. I'm sorry."),
            ("The user wants the weather. The tool to use is web_search.", ""),
        ] {
            XCTAssertEqual(Musing.strip(reply, finished: true), answer, reply)
            for part in beginnings(reply) { XCTAssertTrue(answer.hasPrefix(Musing.strip(part)), "shown at: " + part) }
        }
    }

    /// Quotations with more than one sentence, the app's usual orders, and abbreviations (24 Dec 2026).
    func testQuotationsAndOrders() {
        for (thought, answer) in [
            ("The user just said \"Hi there! How are you?\" ", "I'm fine, thanks!"),
            ("The user said \"Moi! Mitä kuuluu?\" ", "Hyvää, kiitos!"),
            ("The user asked \"What time is it?\" ", "It is 5."),
            ("The user said “Moi! Mitä kuuluu?” ", "Hyvää, kiitos!"),
            ("The user said „Hallo! Wie geht es dir?“ ", "Gut, danke!"),
            ("The user said \"Hi! How are you? All well?\" I should reply. ", "All well, thanks!"),
            ("Markus just said \"Hi! How are you?\" I should reply. ", "Fine, thanks!"),
            ("The user wants a 24\" screen. ", "It costs 300 euros. Buy it."),
            ("The user wants to set a timer. ", "For how long?"),
            ("The user wants to send a message to Margit but gave no text. ", "What should I write to Margit?"),
            ("The user wants to write a message to Margit but didn't say what. ", "What should I write to Margit?"),
            ("The user wants to write an email. ", "Sure, who is it for?"),
            ("The user wants the U.S. population. ", "It is 340 million."),
            ("The user asked e.g. about dogs. ", "Dogs are loyal."),
            ("The user asks about the U.S. ", "It is big."),
        ] {
            XCTAssertEqual(Musing.strip(thought + answer, finished: true), answer, thought)
            for part in beginnings(thought + answer) { XCTAssertTrue(answer.hasPrefix(Musing.strip(part)), "shown at: " + part) }
        }
        for whole in [
            "The user wants to pay. The shop shows a form.",
            "The user wants to set a password. The server saves it.",
            "The user clicks \"Save. Close?\" The box closes. It ends.",
        ] { XCTAssertEqual(Musing.strip(whole, finished: true), whole) }
        XCTAssertEqual(Musing.strip("The user said \"hi. Hello! How are you?", finished: true), "Hello! How are you?", "a quotation that never ends")
        XCTAssertEqual(Musing.strip("The user said \"Hi! How are you?\" I should not call send_message. I'm fine!", finished: true), "I'm fine!")
    }

    /// As ChatSession streams it: what the voice was told only grows, and a call that begins ends the words before it.
    func testBeforeACall() {
        for (reply, told) in [
            ("The user is logged in. <tool_call>\n<function=save_note>\n<parameter=text>\nx\n</parameter>\n</function>\n</tool_call>", "The user is logged in."),
            ("The user wants a note. I'll save it now. <function=save_note><parameter=text>x</parameter></function>", "I'll save it now."),
            ("The user wants to save a note. I should call save_note.\n<tool_call>\n<function=save_note>", ""),
        ] {
            var before = ""
            for part in beginnings(reply) {
                let now = Musing.strip(AgentToolsCore.visible(part), finished: AgentToolsCore.callBegun(part))
                XCTAssertTrue(now.hasPrefix(before) || before.hasPrefix(now), "at: " + part)
                XCTAssertTrue(told.hasPrefix(now), "shown at: " + part + " -> " + now)
                if now.count > before.count { before = now }
            }
            XCTAssertEqual(before, told)
        }
        XCTAssertFalse(AgentToolsCore.callBegun("```\n<tool_call>\n"), "an example in a code block is no call")
    }
}
