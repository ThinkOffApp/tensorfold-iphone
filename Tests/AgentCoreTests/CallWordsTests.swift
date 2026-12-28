import XCTest
@testable import AgentCore

final class CallWordsTests: XCTestCase {
    func testSplit() {
        for (line, call, words) in [
            ("call Margit and tell her I'm ten minutes late", "call Margit", "tell her I'm ten minutes late"),
            ("Call Margit, and ask if dinner is at seven?", "Call Margit", "ask if dinner is at seven?"),
            ("Hey Qwen, call Matti Virtanen and then wish him a happy birthday.", "Hey Qwen, call Matti Virtanen", "wish him a happy birthday."),
            ("can you call mom and let her know we landed", "can you call mom", "let her know we landed"),
            ("give Margit a call and say hi", "give Margit a call", "say hi"),
            ("soita Margitille ja kerro ett\u{e4} olen my\u{f6}h\u{e4}ss\u{e4}", "soita Margitille", "kerro ett\u{e4} olen my\u{f6}h\u{e4}ss\u{e4}"),
            ("ruf Margit an und sag ihr, dass ich sp\u{e4}ter komme", "ruf Margit an", "sag ihr, dass ich sp\u{e4}ter komme"),
        ] {
            let s = CallWords.split(line)
            XCTAssertEqual(s?.call, call, line); XCTAssertEqual(s?.words, words, line)
        }
        for line in ["call Margit", "call me and tell me a joke", "call him and tell him", "call Margit and Markus", "call Margit and tell",
                     "write a poem and tell her", "don't call Margit and tell her", "should I call Margit and tell her the truth",
                     "call Margit\nand tell her I'm late", "she said call Margit and tell her", "call Margit and remind me to buy milk", "call Margit and let me know when she answers", "call Margit and tell me what time it is", "soita Margitille ja muistuta minua maidosta", "ruf Margit an und erinnere mich an Milch", "call it a day and tell them", "", "and tell her"] {
            XCTAssertNil(CallWords.split(line), line)
        }
    }

    func testClean() {
        XCTAssertEqual(CallWords.clean("\"Markus is **ten** minutes late.\"\n\n"), "Markus is ten minutes late.")
        XCTAssertEqual(CallWords.clean("She said \"yes\""), "She said \"yes\"")
        XCTAssertEqual(CallWords.clean("\"One\" and \"two\""), "\"One\" and \"two\"")
        XCTAssertEqual(CallWords.clean("See [the page](https://x.example/a) now"), "See the page now")
        XCTAssertEqual(CallWords.clean("```html\n<p>x"), "")
        let long = CallWords.clean(String(repeating: "This is a sentence. ", count: 60))
        XCTAssertTrue(long.count <= CallWords.most && long.hasSuffix("sentence."))
    }

    func testHelloAlwaysSaysWhatItIs() {
        XCTAssertEqual(CallWords.hello("Markus", language: "en"), "Hello, this is an AI assistant calling for Markus.")
        XCTAssertEqual(CallWords.hello(" ", language: "sv"), "Hello, this is an AI assistant.")
        XCTAssertTrue(CallWords.hello("Markus", language: "fi").contains("teko\u{e4}ly") && CallWords.hello("", language: "de").contains("KI-"))
        for n in ["112", "911", "+358112", "+49112", "112,,1234", "116117", "00358112", ""] { XCTAssertFalse(CallWords.mayTalk(n), n) }
        for n in ["+358 40 111 2233", "040 1112233", "0401112233,,45", "+49 30 5550001", "0100 0700"] { XCTAssertTrue(CallWords.mayTalk(n), n) }
        XCTAssertTrue(CallWords.prompt("kerro terveisi\u{e4}", to: "Margit", owner: "").contains("in Finnish") && CallWords.prompt("ask Kerro", to: "Kerro", owner: "").contains("in English"))
        XCTAssertTrue(CallWords.prompt("tell her I'm late", to: "Margit", owner: "").contains("the caller"))
    }

    func testALongListIsCutAtAWord() {
        let list = CallWords.clean((1...60).map { "- item\($0) butter" }.joined(separator: "\n"))
        XCTAssertLessThanOrEqual(list.count, CallWords.most)
        XCTAssertTrue(list.hasSuffix("butter") || list.hasSuffix("-") || list.range(of: "item\\d+$", options: .regularExpression) != nil, list)
        let price = CallWords.clean("It is ready. " + String(repeating: "x", count: 270) + " 3.5 kilos and more words than fit in the bar")
        XCTAssertEqual(price, "It is ready.")
    }
}
