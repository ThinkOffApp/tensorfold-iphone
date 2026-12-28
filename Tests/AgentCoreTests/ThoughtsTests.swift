import XCTest
@testable import AgentCore

final class ThoughtsTests: XCTestCase {
    private let sky = "Air scatters blue light more than red. So the sky looks blue."

    func testAnswerOnly() {
        XCTAssertEqual(Thoughts.answer(sky + "\n</think>\n\n" + sky, finished: true), sky)
        XCTAssertEqual(Thoughts.answer("Tallinn? No, Finland's capital is Helsinki.</think>Helsinki", finished: true), "Helsinki")
        XCTAssertEqual(Thoughts.answer("<think>hm</think>Blue.", finished: true), "Blue.")
        XCTAssertEqual(Thoughts.answer("a</think>b</think>c", finished: true), "c")
    }

    func testNothingIsLost() {
        XCTAssertEqual(Thoughts.answer(sky, finished: true), sky)
        XCTAssertEqual(Thoughts.answer(sky + "</think>", finished: true), sky)
        XCTAssertEqual(Thoughts.answer(sky + "</think>\n ", finished: false), sky)
        XCTAssertEqual(Thoughts.answer("a</think>b</think>", finished: true), "a\nb")
        XCTAssertEqual(Thoughts.answer("<think>hm, blue", finished: false), "")
        XCTAssertEqual(Thoughts.answer("<think>hm, blue", finished: true), "hm, blue")
        XCTAssertEqual(Thoughts.answer("if a < b then", finished: false), "if a < b then")
        XCTAssertEqual(Thoughts.answer("use <b>bold</b>", finished: false), "use <b>bold</b>")
        XCTAssertEqual(Thoughts.answer("The sky is blue.</thi", finished: false), "The sky is blue.")
        XCTAssertEqual(Thoughts.answer("The sky is blue.</thi", finished: true), "The sky is blue.</thi")
    }

    /// Letter by letter: the voice's text only grows, and no tag is ever shown or read.
    func testStreaming() {
        for full in [sky + "\n</think>\n\n" + sky, sky, "<think>hm</think>Blue.", "a < b</think>c <think>d</think>e", "x</think>"] {
            var said = ""
            for k in 0...full.count {
                let part = Thoughts.flow(String(full.prefix(k)), finished: false)
                let shown = Thoughts.answer(String(full.prefix(k)), finished: false)
                XCTAssertTrue(part.hasPrefix(said), "changed at \(k) of \(full)")
                XCTAssertFalse(part.contains("think>") || shown.contains("think>") || part.contains("</") || shown.contains("</"))
                said = part
            }
            XCTAssertTrue(Thoughts.flow(full, finished: true).hasPrefix(said))
        }
    }

    /// A Local API caller gets the answer without the thinking, piece by piece and whole at the end.
    func testGrowth() {
        func sent(_ full: String, by step: Int) -> String {
            var g = Thoughts.Growth(), out = "", rest = Substring(full)
            while !rest.isEmpty { out += g.add(String(rest.prefix(step))); rest = rest.dropFirst(step) }
            return out + g.end()
        }
        for step in [1, 3, 7, 500] {
            XCTAssertEqual(sent("<think>Let me see. 2 < 3.</think>\n\nHelsinki is it.", by: step), "Helsinki is it.")
            XCTAssertEqual(sent(sky + "\n</think>\n\n" + sky, by: step), sky)
            XCTAssertEqual(sent("Moi 👨‍👩‍👧 ä < b.\n\nNew line.", by: step), "Moi 👨‍👩‍👧 ä < b.\n\nNew line.")
        }
        XCTAssertEqual(sent("Tallinn? No.</think>Helsinki", by: 1), "Tallinn? No.\nHelsinki")
    }
}
