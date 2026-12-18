import CoreGraphics
import XCTest
@testable import CanvasCore

final class StageLayoutTests: XCTestCase {
    let size = CGSize(width: 780, height: 650)

    func testDuoBendsWithoutResizing() {
        let open = CGRect(x: 0, y: 310, width: 780, height: 0)
        let active = CGRect(x: 0, y: 300, width: 780, height: 20)
        XCTAssertEqual(StageLayout.automatic(regular: false, hasInnerDisplay: false, division: nil), .folded)
        XCTAssertEqual(StageLayout.automatic(regular: true, hasInnerDisplay: true, division: open), .open)
        XCTAssertEqual(StageLayout.automatic(regular: false, hasInnerDisplay: true, division: active), .half)
        XCTAssertEqual(StageLayout.automatic(regular: true, hasInnerDisplay: true, division: nil), .open)
        let flat = CanvasPartition(size: size, division: nil, manualHalf: false)
        XCTAssertTrue(flat.sideBySide)
        let laptop = CanvasPartition(size: size, division: active, manualHalf: false)
        XCTAssertFalse(laptop.sideBySide)
        XCTAssertEqual(laptop.first, 300)
        XCTAssertEqual(laptop.first + laptop.gap, 320)
        XCTAssertEqual(CanvasPartition(size: size, division: open, manualHalf: false), flat)
    }

    func testBookCreaseWinsOverWindowOrientation() {
        let tall = CGSize(width: 640, height: 820)
        let book = CGRect(x: 284, y: -44, width: 18, height: 960)
        let layout = CanvasPartition(size: tall, division: book, manualHalf: false)
        XCTAssertTrue(layout.sideBySide)
        XCTAssertEqual(layout.first, 284)
        XCTAssertEqual(layout.first + layout.gap, 302)
    }

    func testManualHalfAndOffscreenDivision() {
        let manual = CanvasPartition(size: size, division: nil, manualHalf: true)
        XCTAssertFalse(manual.sideBySide)
        XCTAssertEqual(manual.first, 325)
        XCTAssertEqual(StageLayout.open.next, .folded)
        XCTAssertEqual(StageLayout.folded.next, .half)
        XCTAssertEqual(StageLayout.half.next, .open)
        let outside = CGRect(x: 0, y: 720, width: 780, height: 25)
        XCTAssertEqual(CanvasPartition(size: size, division: outside, manualHalf: false),
                       CanvasPartition(size: size, division: nil, manualHalf: false))
    }
}
