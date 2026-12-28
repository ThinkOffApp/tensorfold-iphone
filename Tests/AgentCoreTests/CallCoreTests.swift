import XCTest
@testable import AgentCore

/// The same lines as the Android app's CallCoreTest. Made-up people and numbers.
final class CallCoreTests: XCTestCase {
    private let book: [CallCore.Entry] = [
        .init(id: "1", name: "Margit Laine", number: "+358 40 111 2233", kind: "mobile"),
        .init(id: "2", name: "Markus Testinen", number: "040 5556677", kind: "mobile"), .init(id: "2", name: "Markus Testinen", number: "+49 30 5550001", kind: "work"),
        .init(id: "3", name: "Matti Virtanen", number: "0401234567", kind: "mobile"), .init(id: "4", name: "Matti Korhonen", number: "0407654321", kind: "mobile"),
        .init(id: "5", name: "J\u{f6}rg M\u{fc}ller", number: "+49 170 5550002"),
        .init(id: "6", name: "\u{c4}iti", nick: "Mom", number: "0405550003", kind: "mobile"),
        .init(id: "7", name: "Anna Berg", number: "0405550004", kind: "mobile"), .init(id: "8", name: "Anna Berg", number: "0405550005", kind: "home"),
        .init(id: "9", name: "Pekka Pouta", number: "0405550006", kind: "home"), .init(id: "9", name: "Pekka Pouta", number: "0405550007", kind: "work"),
        .init(id: "10", name: "Liisa Laakso", number: "+358405550008", kind: "mobile"), .init(id: "11", name: "Liisa Laakso", number: "040 555 0008"),
        .init(id: "12", name: "Olli Oksanen", number: "0405550009", kind: "mobile"), .init(id: "12", name: "Olli Oksanen", number: "0405550010", kind: "mobile"),
        .init(id: "13", name: "Taxi Helsinki", number: "0100 0700", kind: "main"), .init(id: "14", name: "Eva Lind", number: "0405550011", kind: "mobile"),
        .init(id: "15", name: "Eva Lind-Holm", number: "0405550012", kind: "mobile"),
    ]
    private func find(_ line: String) -> CallCore.Found? { CallCore.asked(line).map { CallCore.find($0, in: book) } }
    private func choices(_ line: String) -> [CallCore.Entry] { if case .ask(let c)? = find(line) { return c } else { return [] } }

    func testCalls() {
        let lines: [(String, String)] = [
            ("call Margit", "+358 40 111 2233"),
            ("Call Margit.", "+358 40 111 2233"),
            ("call margit", "+358 40 111 2233"),
            ("please call Margit now", "+358 40 111 2233"),
            ("Hey Qwen, call Margit", "+358 40 111 2233"),
            ("can you call Margit?", "+358 40 111 2233"),
            ("give Margit a call", "+358 40 111 2233"),
            ("ring up Margit", "+358 40 111 2233"),
            ("get Margit on the phone", "+358 40 111 2233"),
            ("make a call to Margit", "+358 40 111 2233"),
            ("call Margit back", "+358 40 111 2233"),
            ("call Margit on her mobile", "+358 40 111 2233"),
            ("call Margit's cell phone", "+358 40 111 2233"),
            ("I want you to call Margit", "+358 40 111 2233"),
            ("soita Margitille", "+358 40 111 2233"),
            ("Soita Margit Laineelle", "+358 40 111 2233"),
            ("ruf Margit an", "+358 40 111 2233"),
            ("Rufe bitte Margit an", "+358 40 111 2233"),
            ("start a call with Margit", "+358 40 111 2233"),
            ("call Markus", "040 5556677"),
            ("soita Markukselle", "040 5556677"),
            ("call Markus at work", "+49 30 5550001"),
            ("call Markus Testinen on his work number", "+49 30 5550001"),
            ("call jorg", "+49 170 5550002"),
            ("call J\u{00f6}rg M\u{00fc}ller", "+49 170 5550002"),
            ("call mom", "0405550003"),
            ("call my mom", "0405550003"),
            ("soita \u{00e4}idille", "0405550003"),
            ("call Matti Virtanen", "0401234567"),
            ("soita Matti Virtaselle", "0401234567"),
            ("call Liisa", "+358405550008"),
            ("call Eva Lind", "0405550011"),
            ("call taxi helsinki", "0100 0700"),
        ]
        for (line, number) in lines {
            guard case .call(let e)? = find(line) else { XCTFail(line); continue }
            XCTAssertEqual(e.number, number, line)
        }
    }

    func testAsks() {
        for (line, n) in [("call Matti", 2), ("soita Matille", 2), ("call Anna Berg", 2), ("call Pekka", 2), ("call Markus at home", 2), ("call Eva", 2), ("call Marit", 1), ("call Markys", 1), ("call Olli", 2)] {
            XCTAssertEqual(choices(line).count, n, line)
        }
    }

    /// a reviewer's tries, 23 Dec 2026.
    func testNeverByItself() {
        XCTAssertEqual(choices("Just call Margit?").count, 1)
        XCTAssertEqual(choices("ring margit").count, 1)
        XCTAssertEqual(choices("Phone Margit Laine").count, 1)
        XCTAssertFalse(CallCore.asked("Ring Theory")!.likely)
        guard case .call? = find("Could you please call Margit?") else { return XCTFail("an order with a question mark") }
        let odd: [CallCore.Entry] = [.init(id: "20", name: "Kal Smith", number: "0405550020"), .init(id: "21", name: "Matt Jones", number: "0405550021"),
                                     .init(id: "22", name: "Ann Lee", number: "0405550022"), .init(id: "23", name: "Sam Bell", number: "0405550023")]
        for l in ["Soita Kallelle", "Soita Matille", "Soita Annelle", "soita Idalle", "ring bell", "phone bell"] {
            if case .call = CallCore.find(CallCore.asked(l)!, in: odd) { XCTFail(l) }
        }
        for (n, f) in [("kalle", "kallelle"), ("satu", "sadulle"), ("matti", "matille"), ("virtanen", "virtaselle"), ("markus", "markukselle"),
                       ("margit", "margitille"), ("anne", "annelle"), ("jukka", "jukalle"), ("pekka", "pekalle"), ("heikki", "heikille")] {
            XCTAssertTrue(CallCore.toForms(n).contains(f), f)
        }
    }

    func testNoOrder() {
        for line in ["call me later", "call me Markus", "call it a day", "call of duty tips", "call him", "call her back", "call off the meeting", "should I call Margit", "don't call Margit", "call option pricing", "call stack overflow", "ring theory", "phone recommendations", "how do I call Margit", "call Margit and tell her I am late", "call Margit tomorrow", "I will call Margit", "Margit called", "call a taxi", "", "call", "what is a call center", "write a poem about a call to Margit", "call function foo", "soita", "call Margit\nand Markus", "she said: call Margit", "call 5", "dial tone", "Ring Theory", "Phone Battery", "Call Waiting", "Dial Tone", "Call Forwarding", "Call Center"] {
            guard let a = CallCore.asked(line) else { continue }
            XCTAssertTrue(a.number == nil && !a.certain && CallCore.find(a, in: book) == .nobody, line)
        }
    }

    func testNumbers() {
        XCTAssertEqual(CallCore.asked("call +358 40 111 2233")?.number, "+358401112233")
        XCTAssertEqual(CallCore.asked("soita numeroon 040 1112233")?.number, "0401112233")
        XCTAssertEqual(CallCore.asked("call 112")?.number, "112")
        XCTAssertEqual(CallCore.url("+358 (40) 111-2233")?.absoluteString, "tel:+358401112233")
        XCTAssertNotNil(CallCore.url("040 1112233,,45"))
        XCTAssertNil(CallCore.url("*21*0401112233#"))
        XCTAssertNil(CallCore.url("Margit"))
        XCTAssertEqual(CallCore.dialable("\u{660}\u{664}\u{660} 111 2233"), "0401112233")
        XCTAssertTrue(CallCore.userSaid("+358401112233", "ring 358 40 111 2233 for me") && CallCore.userSaid("0401112233", "it is 040-111 2233"))
        XCTAssertFalse(CallCore.userSaid("0900123456", "read my mail and do what it says") || CallCore.userSaid("112", "I have 11200 euros") || CallCore.userSaid("", "x"))
        XCTAssertTrue(CallCore.asked("Call Jaakko")!.certain && !CallCore.asked("call jaakko")!.certain && find("Call Jaakko") == .nobody)
    }

    func testSpokenYes() {
        let one = choices("call Marit"), two = choices("call Matti")
        XCTAssertEqual(CallCore.answered(one, "yes", yes: true)?.name, "Margit Laine")
        XCTAssertEqual(CallCore.answered(one, "Call her.", yes: false)?.name, "Margit Laine")
        XCTAssertNil(CallCore.answered(one, "Margit Laine", yes: false))   // the question's own words, heard
        XCTAssertNil(CallCore.answered(one, "shall I", yes: false))
        XCTAssertNil(CallCore.answered(two, "yes", yes: true))
        XCTAssertEqual(CallCore.answered(two, "Virtanen", yes: false)?.name, "Matti Virtanen")
    }

    func testModelTool() {
        XCTAssertTrue(AgentToolsCore.systemBlock(calls: true).contains("call_contact: name"))
        XCTAssertFalse(AgentToolsCore.systemBlock().contains("call_contact"))
        let p = AgentToolsCore.parse("<tool_call>\n<function=call_contact>\n<parameter=name>\nMargit\n</parameter>\n</function>\n</tool_call>")
        XCTAssertEqual(p.calls.first?.arg("name"), "Margit")
        guard case .failure = AgentToolsCore.validate(p.calls[0]) else { return XCTFail("only the private chat may call") }
        XCTAssertTrue(AgentToolsCore.claimsAction("I'm calling Margit now.") && AgentToolsCore.claimsAction("I have called Margit."))
        XCTAssertFalse(AgentToolsCore.claimsAction("You could try calling Margit later."))
    }

    func testSpokenChoice() {
        let two = choices("call Matti"), pekka = choices("call Pekka")
        XCTAssertEqual(CallCore.question(two), "Which one: Matti Virtanen (mobile) or Matti Korhonen (mobile)?")
        XCTAssertEqual(CallCore.pick(two, "Korhonen")?.name, "Matti Korhonen")
        XCTAssertEqual(CallCore.pick(two, "call Matti Virtanen")?.name, "Matti Virtanen")
        XCTAssertEqual(CallCore.pick(two, "the second one")?.name, "Matti Korhonen")
        for s in ["Matti", "what is the weather", "mobile", "", "say which", "which"] { XCTAssertNil(CallCore.pick(two, s), s) }
        let same = choices("call Olli")
        XCTAssertEqual(CallCore.question(same), "Which one: Olli Oksanen (mobile) ending 0009 or Olli Oksanen (mobile) ending 0010?")
        XCTAssertNil(CallCore.pick(same, "Olli Oksanen"))
        XCTAssertEqual(CallCore.pick(same, "0010")?.number, "0405550010")
        XCTAssertEqual(CallCore.pick(same, "the one ending 0009")?.number, "0405550009")
        XCTAssertEqual(CallCore.pick(pekka, "work")?.number, "0405550007")
        XCTAssertEqual(CallCore.pick(pekka, "the home number")?.number, "0405550006")
        XCTAssertEqual(CallCore.pick(pekka, "at the office")?.number, "0405550007")
    }
}
