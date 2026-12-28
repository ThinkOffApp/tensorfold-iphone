import XCTest
@testable import CanvasCore

final class CanvasChoiceTests: XCTestCase {
    func testWordsAreSpokenAndCodeIsNot() {
        let reply = "Here is a ball game.\n```html\n<!DOCTYPE html>\n<p>x</p>\n```"
        XCTAssertEqual(CanvasCore.spoken(reply), "Here is a ball game.\n")
        XCTAssertEqual(CanvasCore.codeShown(reply), "<!DOCTYPE html>\n<p>x</p>\n")
        XCTAssertEqual(CanvasCore.spoken("Hello there.\n``"), "Hello there.\n")
        XCTAssertEqual(CanvasCore.spoken("Bread rises because of gas!"), "Bread rises because of gas!")
        XCTAssertEqual(CanvasCore.codeShown("Bread rises."), "")
        XCTAssertEqual(CanvasCore.codeShown("Ok\n```html\n<html"), "<html")
    }

    func testTheLastCodeBlockIsShown() {
        let draft = "First:\n```python\nA\n```\nand now\n"
        XCTAssertEqual(CanvasCore.codeShown(draft + "```swift\nB", writing: true), "B")
        XCTAssertEqual(CanvasCore.codeShown(draft + "```sw", writing: true), "A\n")   // the new block has no line yet
        XCTAssertEqual(CanvasCore.codeShown(draft + "```swift\nB\n```"), "B\n")
        let pages = "```html\n<html><p>1</p></html>\n```\nBetter:\n```html\n<html><p>2</p></html>\n```\n"
        XCTAssertEqual(CanvasCore.codeShown(pages), "<html><p>2</p></html>\n")
        // A short block after the page does not take the page's place.
        let run = pages + "Run it:\n```bash\nopen page.html\n```"
        XCTAssertEqual(CanvasCore.codeShown(run), "<html><p>2</p></html>\n")
        XCTAssertEqual(CanvasCore.codeShown(run).trimmingCharacters(in: .whitespacesAndNewlines), CanvasCore.html(in: run))
    }
}
