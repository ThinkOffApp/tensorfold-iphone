import XCTest
@testable import CanvasCore

final class CanvasCoreTests: XCTestCase {
    func testFindsTheLastHTMLBlock() {
        let reply = "Here:\n```html\n<p>one</p>\n```\nand better:\n```html\n<!DOCTYPE html><html><body><canvas></canvas></body></html>\n```\nEnjoy."
        XCTAssertEqual(CanvasCore.html(in: reply), "<!DOCTYPE html><html><body><canvas></canvas></body></html>")
    }

    func testUnlabelledBlockCountsOnlyWhenItIsHTML() {
        XCTAssertNil(CanvasCore.html(in: "```\nprint('hi')\n```"))
        XCTAssertNil(CanvasCore.html(in: "```python\n<html>\n```"))
        XCTAssertEqual(CanvasCore.html(in: "```\n<html><body>x</body></html>\n```"), "<html><body>x</body></html>")
    }

    func testACutOffPageStillCounts() {
        XCTAssertEqual(CanvasCore.html(in: "```html\n<html><body><canvas id=c>"), "<html><body><canvas id=c>")
    }

    func testBarePageAndNoPage() {
        XCTAssertEqual(CanvasCore.html(in: "<!DOCTYPE html>\n<html></html>"), "<!DOCTYPE html>\n<html></html>")
        XCTAssertNil(CanvasCore.html(in: "The sky is blue because of Rayleigh scattering."))
        XCTAssertNil(CanvasCore.html(in: "Use the <canvas> element."))
    }

    func testLockedDownPutsThePolicyInTheHead() {
        let a = CanvasCore.lockedDown("<html><head><title>t</title></head><body></body></html>")
        XCTAssertTrue(a.hasPrefix("<html><head><meta http-equiv=\"Content-Security-Policy\""))
        XCTAssertTrue(a.contains("connect-src 'none'"))
        let b = CanvasCore.lockedDown("<html lang=en><body></body></html>")
        XCTAssertTrue(b.hasPrefix("<html lang=en><head><meta http-equiv="))
        let c = CanvasCore.lockedDown("<canvas></canvas>")
        XCTAssertTrue(c.hasPrefix("<!DOCTYPE html><html><head><meta http-equiv=") && c.hasSuffix("<body><canvas></canvas></body></html>"))
    }

    func testShownTextFoldsThePage() {
        let reply = "Here is a ball:\n```html\n<html>\n<body></body>\n</html>\n```\nTap to bounce."
        XCTAssertEqual(CanvasCore.shownText(reply), "Here is a ball:\n\n✅ Your page is ready: 3 lines\n\nTap to bounce.")
        XCTAssertEqual(CanvasCore.shownText("No page here."), "No page here.")
        XCTAssertEqual(CanvasCore.shownText("```html\n<html><canvas>"), "⚠️ The page isn't finished: 1 line")
    }

    /// The same cases as Android's CanvasCoreTest.
    func testPageIsToldWhileItIsWritten() {
        func w(_ s: String) -> String { CanvasCore.shownText(s, writing: true) }
        let head = "Here is a ball.\n\n"
        XCTAssertEqual(w("Just words, a < b and `code`."), "Just words, a < b and `code`.")
        XCTAssertEqual(w("```python\nprint(1)\n```"), "```python\nprint(1)\n```")
        for half in ["`", "``", "```", "```h", "```html", "<", "<!", "<!doc", "<!DOCTYPE", "<!DOCTYPE ht", "<ht", "<html"] {
            XCTAssertEqual(w(head + half).trimmingCharacters(in: .whitespacesAndNewlines), "Here is a ball.", half)
        }
        XCTAssertEqual(w(head + "```html\n<!DOCTYPE html>\n<style>"),
                       head + "🛠 Building your page: 2 lines so far\nFirst how it looks. This can take a few minutes.")
        XCTAssertEqual(w(head + "```html\n<!DOCTYPE html>\n<style></style>\n<script>\nlet a"),
                       head + "🛠 Building your page: 4 lines so far\nNow how it works.")
        XCTAssertTrue(w(head + "<!DOCTYPE html>\n<html>").hasPrefix(head + "🛠 Building your page: 2 lines"))
        let whole = head + "```html\n<html>\n<body></body>\n</html>\n```\nTap to bounce."
        XCTAssertEqual(w(whole), head + "🛠 Your page is written: 3 lines\n\nTap to bounce.")
        XCTAssertEqual(CanvasCore.pageNote(head + "```html\n<html>\n<body>"), "Building your page: 2 lines")
        XCTAssertEqual(CanvasCore.pageNote("hello"), "")
        // At no point of the writing does code reach the chat.
        for all in [whole, whole.replacingOccurrences(of: "```html", with: "```"),
                    head + "<!DOCTYPE html>\n<html>\n<body></body>\n</html>\nTap."] {
            for i in 0...all.count {
                let seen = w(String(all.prefix(i)))
                XCTAssertFalse(seen.contains("<") || seen.contains("`"), "code seen at \(i): \(seen)")
            }
        }
    }

    /// The review's cases, 23 Dec 2026; the same list as in Android's CanvasCoreTest.
    func testPageIsToldAsItIs() {
        let page = "<!DOCTYPE html>\n<html>\n<body><script>\ngo()\n</script></body>\n</html>"
        let cut = "Here:\n```html\n<!DOCTYPE html>\n<html><body><script>\n" + String(repeating: "step();\n", count: 90) + "function dr"
        XCTAssertEqual(CanvasCore.shownText(cut), "Here:\n\n⚠️ The page isn't finished: 93 lines")
        XCTAssertTrue(CanvasCore.isCutOff(cut))
        for fence in ["```html index.html\n", "```html:index.html\n", "```HTML\n", "```html\r\n"] {
            XCTAssertEqual(CanvasCore.shownText("Hi\n" + fence + page + "\n```"), "Hi\n\n✅ Your page is ready: 6 lines", fence)
            XCTAssertEqual(CanvasCore.html(in: "Hi\n" + fence + page + "\n```"), page, fence)
        }
        let example = "Hi\n```html\n" + page + "\n```\nTo change it, edit this:\n```html\n<b>x</b>\n```\nEnjoy."
        XCTAssertEqual(CanvasCore.shownText(example), "Hi\n\n✅ Your page is ready: 6 lines\n\nTo change it, edit this:\n```html\n<b>x</b>\n```\nEnjoy.")
        XCTAssertEqual(CanvasCore.html(in: example), page)
        for words in ["Use a button:\n```html\n<button>Go</button>\n```\nThat is all.",
                      "The main tags are:\n<html> is the root.\n<head> holds the title.\n<body> is what you see.",
                      "<!DOCTYPE html> says it is HTML5."] {
            XCTAssertEqual(CanvasCore.shownText(words), words)
        }
        XCTAssertNil(CanvasCore.html(in: "The main tags are:\n<html> is the root.\n<head> holds the title."))
        let tags = "The main tags are:\n<html> is the root.\n<head>"
        XCTAssertEqual(CanvasCore.shownText(tags, writing: true), tags)
        for (reply, told) in [("Here it is:\n" + page + "\n```", "Here it is:\n\n✅ Your page is ready: 6 lines"),
                              ("Here it is:\n" + page + "\n```css\na{}\n```", "Here it is:\n\n✅ Your page is ready: 6 lines\n\n```css\na{}\n```"),
                              ("```python\nx\n```\n" + page, "```python\nx\n```\n\n✅ Your page is ready: 6 lines"),
                              ("A ball.\n```html\n" + page, "A ball.\n\n✅ Your page is ready: 6 lines")] {
            XCTAssertEqual(CanvasCore.shownText(reply), told)
            XCTAssertEqual(CanvasCore.html(in: reply), page)
            XCTAssertFalse(CanvasCore.isCutOff(reply))
        }
        XCTAssertEqual(CanvasCore.shownText("```html\n<canvas id=c></canvas>\n<script>go()</script>\n```"), "✅ Your page is ready: 2 lines")
        let two = "First a draft.\n```html\n<html>\n<body>DRAFT</body>\n</html>\n```\nNow the real one:\n```html\n" + page + "\n```\nDone."
        XCTAssertEqual(CanvasCore.shownText(two), "First a draft.\n\nNow the real one:\n\n✅ Your page is ready: 6 lines\n\nDone.")
        XCTAssertEqual(CanvasCore.html(in: two), page)
        for i in 0...two.count {
            let seen = CanvasCore.shownText(String(two.prefix(i)), writing: true)
            XCTAssertFalse(seen.contains("<") || seen.contains("`"), "draft's code seen at \(i): \(seen)")
        }
    }

    func testPageWithoutAFenceAfterWordsRuns() {
        let page = "<!DOCTYPE html>\n<html><body></body></html>"
        XCTAssertEqual(CanvasCore.html(in: "Here it is:\n" + page + "\nEnjoy"), page)
        XCTAssertFalse(CanvasCore.isCutOff("Here it is:\n" + page + "\nEnjoy"))
        XCTAssertTrue(CanvasCore.isCutOff("Here it is:\n<!DOCTYPE html>\n<html><body>"))
        XCTAssertNil(CanvasCore.html(in: "Every page starts with <html> and ends with </html>."))
    }

    func testCutOffPage() {
        XCTAssertTrue(CanvasCore.isCutOff("```html\n<html><script>let a ="))
        XCTAssertFalse(CanvasCore.isCutOff("```html\n<html></html>\n```"))
        XCTAssertFalse(CanvasCore.isCutOff("No page."))
    }

    func testFixPromptNamesTheLineAndTheOneBefore() {
        let html = "<html><script>\nvar a=1,\nt=0,\nfunction go(){}\n</script></html>"
        let p = CanvasCore.fixPrompt(html: html, error: "SyntaxError: Unexpected keyword 'function'", line: 4)
        XCTAssertEqual(p, "The page does not run. The browser reports: SyntaxError: Unexpected keyword 'function' at line 4: "
            + "`function go(){}` (the line before it: `t=0,`). Fix this error, check the rest of the script for the same "
            + "kind of mistake, and reply with the full corrected page.")
    }

    func testFixPromptWithoutALineOrWithALongLine() {
        XCTAssertEqual(CanvasCore.fixPrompt(html: "<html></html>", error: "ReferenceError: Can't find variable: s", line: 0),
            "The page does not run. The browser reports: ReferenceError: Can't find variable: s. Fix this error, check the "
            + "rest of the script for the same kind of mistake, and reply with the full corrected page.")
        let long = String(repeating: "x", count: 400)
        let p = CanvasCore.fixPrompt(html: long, error: "E", line: 1)
        XCTAssertTrue(p.hasPrefix("The page does not run. The browser reports: E at line 1. Fix this error"))
        XCTAssertFalse(CanvasCore.fixPrompt(html: "a", error: "E", line: 9).contains("`"))
    }

    func testFixPromptForADrawingCheck() {
        let html = "<html><script>\nvar d=6.28;\ng.arc(1,d.u,3,0,d);\n</script></html>"
        let p = CanvasCore.fixPrompt(html: html, error: "Canvas check: arc() is called with NaN as argument 2, so it draws nothing", line: 3)
        XCTAssertEqual(p, "The page runs without a script error but does not draw right. A check of the page found: "
            + "arc() is called with NaN as argument 2, so it draws nothing at line 3: `g.arc(1,d.u,3,0,d);` "
            + "(the line before it: `var d=6.28;`). Find where that value comes from and fix it, check the rest of the "
            + "script for the same kind of mistake, and reply with the full corrected page.")
    }

    func testShareFileNameTakesTheFirstWords() {
        XCTAssertEqual(CanvasCore.shareFileName(prompt: "Make fireworks I can launch by tapping."),
                       "Make fireworks I can launch by.html")
        XCTAssertEqual(CanvasCore.shareFileName(prompt: "A snow/globe: shake it!"), "A snow globe shake it.html")
        XCTAssertEqual(CanvasCore.shareFileName(prompt: "  ?!  "), "Canvas page.html")
        XCTAssertLessThanOrEqual(CanvasCore.shareFileName(prompt: String(repeating: "x", count: 90)).count, 45)
    }

    func testSharedPageGetsTheFooterBeforeBodyEnd() {
        let shared = CanvasCore.shared("<html><body><canvas></canvas></BODY></html>")
        XCTAssertTrue(shared.contains("Made on my phone with LocalFrontier &middot; localfrontier.app</div></BODY></html>"))
        XCTAssertEqual(shared.components(separatedBy: "localfrontier.app</div>").count, 2)
        XCTAssertTrue(CanvasCore.shared("<canvas></canvas>").hasSuffix("localfrontier.app</div>\n"))
    }

    func testFollowUpsAreRemixesAndFixIt() {
        XCTAssertTrue(CanvasCore.isFollowUp("Make it a game"))
        XCTAssertTrue(CanvasCore.isFollowUp(CanvasCore.fixPrompt(html: "<p>", error: "x", line: 0)))
        XCTAssertTrue(CanvasCore.isFollowUp(CanvasCore.fixPrompt(html: "<p>", error: CanvasCore.checkPrefix + "y", line: 0)))
        XCTAssertFalse(CanvasCore.isFollowUp("Make fireworks I can launch by tapping."))
    }
}
