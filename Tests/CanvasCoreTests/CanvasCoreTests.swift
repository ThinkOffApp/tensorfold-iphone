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
        XCTAssertEqual(CanvasCore.shownText(reply), "Here is a ball:\n\n[HTML page, 4 lines]\n\nTap to bounce.")
        XCTAssertEqual(CanvasCore.shownText("No page here."), "No page here.")
        XCTAssertEqual(CanvasCore.shownText("```html\n<html><canvas>"), "[HTML page, 1 lines]")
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
