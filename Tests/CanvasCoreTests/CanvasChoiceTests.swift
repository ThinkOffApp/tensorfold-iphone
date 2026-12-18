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
}
