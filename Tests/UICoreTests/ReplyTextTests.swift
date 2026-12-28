import XCTest
@testable import UICore

final class ReplyTextTests: XCTestCase {
    private func p(_ s: String, writing: Bool = false) -> [ReplyText.Piece] { ReplyText.pieces(s, writing: writing) }
    private func shown(_ s: String, writing: Bool = false) -> String { p(s, writing: writing).map(\.text).joined() }

    func testBoldHeadingsPointsAndCode() {
        XCTAssertEqual(p("**The Fibonacci Sequence hides in unexpected places.**\n\nIt appears"),
                       [.init("The Fibonacci Sequence hides in unexpected places.", .bold), .init("\n\nIt appears")])
        XCTAssertEqual(p("Use `ls` now"), [.init("Use "), .init("ls", .code), .init(" now")])
        XCTAssertEqual(p("### Why **this**\nyes"), [.init("Why this", .bold), .init("\nyes")])
        XCTAssertEqual(shown("- one\n  * two\n+ **three**: x"), "•  one\n  •  two\n•  three: x")
        XCTAssertEqual(p("a\n```swift\nlet x = 2 ** 3\n# no\n- no\n```\nb"),
                       [.init("a\n"), .init("swift", .label), .init("\n"), .init("let x = 2 ** 3\n# no\n- no", .block), .init("\nb")])
    }

    func testItalic() {
        XCTAssertEqual(p("but *busy* streets"), [.init("but "), .init("busy", .italic), .init(" streets")])
        XCTAssertEqual(p("*Note*: (*a b*)."), [.init("Note", .italic), .init(": ("), .init("a b", .italic), .init(").")])
        XCTAssertEqual(shown("- *One* and **two**"), "•  One and two")
        for s in ["a*b*c", "*.txt and *.md", "*.txt,*.md", "5 * 3 *4", "*open", "x*2 or y*2"] { XCTAssertEqual(shown(s), s, s) }
    }

    func testMarksWithoutPartnerStay() {
        for s in ["2 ** 3 is 8", "2*3*4", "a ` b", "-5 degrees", "#1 of 3", "#hashtag", "**", "****", "- ", "---", "* * *", "**open", "well-known", "plain", "", "a\n\n", "```", "C++ and C#"] {
            XCTAssertEqual(shown(s), s == "* * *" ? "•  * *" : s, s)
        }
    }

    /// Letter by letter, no stars flash up inside an opened bold word, and the finished text is the same either way.
    func testWhileItIsWritten() {
        let s = "Hi **big news** and `code`.\n\n## Next\n- **One**: yes\n```js\nlet a = 1\n```\nend"
        for n in 1...s.count {
            let text = shown(String(s.prefix(n)), writing: true)
            XCTAssertFalse(text.contains("**"), text)
        }
        XCTAssertEqual(p(s, writing: true), p(s))
        XCTAssertEqual(p("Hi **big ne", writing: true), [.init("Hi "), .init("big ne", .bold)])
        XCTAssertEqual(p("Hi **big news*", writing: true), [.init("Hi "), .init("big news", .bold)])
    }

    func testLongAnswersAreQuick() {
        let s = String(repeating: "- **Point** with `code` and words that go on for a while.\n", count: 400)
        let start = Date()
        _ = p(s)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }
}
