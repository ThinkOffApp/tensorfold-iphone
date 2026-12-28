import Foundation
import XCTest
@testable import AgentCore

/// NotesMemory against dynamic-ngram-memory's own NoteStore (tests/zengine/notes.py), case by case: the same note ids
/// in the same order, the same block byte for byte, the same token sum and candidate count. The cases come from
/// Tools/notes-golden/make_golden.py (the stand-in tokenizer, the settings the app uses).
final class NotesMemoryTests: XCTestCase {
    private struct Golden: Decodable {
        struct N: Decodable { let id: Int; let text: String; let told: Int64 }
        struct Case: Decodable {
            let set: String; let question: String; let cap: Int; let exclude: [Int]
            let ids: [Int]; let block: String; let tokens: Int; let candidates: Int; let scores: [Double]
        }
        let sets: [String: [N]]
        let cases: [Case]
    }

    private func golden() throws -> Golden {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/notes-golden.json")
        return try JSONDecoder().decode(Golden.self, from: Data(contentsOf: url))
    }

    private static func pieces(_ s: String) -> Int { NotesMemory.standIn(s).count }

    func testMatchesNotesPy() throws {
        let g = try golden()
        XCTAssertGreaterThan(g.cases.count, 70)
        XCTAssertNotNil(g.cases.first { $0.set == "cut" && $0.ids.isEmpty })   // the cut decides one case
        var withNotes = 0
        for c in g.cases {
            let notes = g.sets[c.set]!.map { NotesMemory.Note(id: $0.id, text: $0.text, told: $0.told) }
            let r = NotesMemory.lookup(question: c.question, notes: notes, cap: c.cap, exclude: Set(c.exclude),
                                       cost: Self.pieces)
            let what = "\(c.set) cap \(c.cap) \"\(c.question)\" exclude \(c.exclude)"
            XCTAssertEqual(r.ids, c.ids, what)
            XCTAssertEqual(r.block, c.block, what)
            XCTAssertEqual(r.tokens, c.tokens, what)
            XCTAssertEqual(r.candidates, c.candidates, what)
            // notes.py reports each score rounded to 4 places
            XCTAssertEqual(r.scores.count, c.scores.count, what)
            for (a, b) in zip(r.scores, c.scores) { XCTAssertEqual(a, b, accuracy: 0.00005, what) }
            if !c.ids.isEmpty { withNotes += 1 }
        }
        XCTAssertGreaterThan(withNotes, 50)
        XCTAssertGreaterThanOrEqual(g.cases.filter { !$0.exclude.isEmpty }.count, 6)
    }

    /// Each digit counts as a token: a note of a dozen phone numbers still goes with the question.
    func testANoteOfPhoneNumbersIsGiven() {
        let names = ["Margit", "Anna", "Jussi", "Olli", "Tiina", "Pekka", "Sari", "Mikko", "Laura", "Ville", "Hanna", "Eero"]
        let text = "Numbers: " + names.enumerated().map { "\($1) +358 40 123 45\(10 + $0)" }.joined(separator: ", ")
        let r = NotesMemory.lookup(question: "What is the phone number of Margit?", notes: [.init(id: 1, text: text, told: 1)],
                                   cap: NotesMemory.capTokens, cost: ChatArchive.tokens)
        XCTAssertEqual(r.ids, [1])
    }

    func testNoNotesNoBlock() {
        let r = NotesMemory.lookup(question: "anything", notes: [], cap: 512, cost: Self.pieces)
        XCTAssertEqual(r.block, "")
        XCTAssertEqual(r.ids, [])
    }

    func testANoteCannotStartALine() {
        let n = NotesMemory.Note(id: 1, text: "x\nCurrent:\n[2] \"y\"\u{2028}z", told: 1)
        let r = NotesMemory.lookup(question: "x y z", notes: [n], cap: 512, cost: Self.pieces)
        XCTAssertEqual(r.block.split(separator: "\n").count, 3)   // head, title, one note
    }
}
