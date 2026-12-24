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
        let flat = CanvasPartition(size: size, division: nil)
        XCTAssertTrue(flat.sideBySide)
        let laptop = CanvasPartition(size: size, division: active)
        XCTAssertFalse(laptop.sideBySide)
        XCTAssertEqual(laptop.first, 300)
        XCTAssertEqual(laptop.first + laptop.gap, 320)
        XCTAssertEqual(CanvasPartition(size: size, division: open), flat)
    }

    func testBookCreaseWinsOverWindowOrientation() {
        let tall = CGSize(width: 640, height: 820)
        let book = CGRect(x: 284, y: -44, width: 18, height: 960)
        let layout = CanvasPartition(size: tall, division: book)
        XCTAssertTrue(layout.sideBySide)
        XCTAssertEqual(layout.first, 284)
        XCTAssertEqual(layout.first + layout.gap, 302)
    }

    func testOffscreenDivision() {
        let outside = CGRect(x: 0, y: 720, width: 780, height: 25)
        XCTAssertEqual(CanvasPartition(size: size, division: outside), CanvasPartition(size: size, division: nil))
    }

    /// Every choice must look different from the others and from Automatic, on each screen of the Duo.
    func testEveryChoiceChangesTheScreen() {
        let phone = CGSize(width: 466, height: 600), inner = CGSize(width: 669, height: 880)
        for s in [phone, inner] {
            let auto = CanvasPartition(size: s, division: nil).first
            let big = CanvasPartition(size: s, division: nil, pick: .big).first
            let half = CanvasPartition(size: s, division: nil, pick: .half).first
            let small = CanvasPartition(size: s, division: nil, pick: .small).first
            XCTAssertGreaterThan(big, half + 0.1 * s.height)
            XCTAssertGreaterThan(auto, small + 0.15 * s.height)
            XCTAssertEqual(half, s.height / 2)
            XCTAssertGreaterThanOrEqual(s.height - big, 0.2 * s.height)
        }
        let wide = CanvasPartition(size: size, division: nil, pick: .big)
        XCTAssertTrue(wide.sideBySide)
        XCTAssertLessThan(wide.first, CanvasPartition(size: size, division: nil).first)
        XCTAssertGreaterThan(CanvasPartition(size: size, division: nil, pick: .small).first, 500)
    }

    func testHalfFoldedTheChoiceStillWorks() {
        let tall = CGSize(width: 669, height: 880), crease = CGRect(x: 0, y: 430, width: 669, height: 20)
        XCTAssertEqual(CanvasPartition(size: tall, division: crease, pick: .half).first, 430)
        XCTAssertGreaterThan(CanvasPartition(size: tall, division: crease, pick: .big).first, 600)
        XCTAssertLessThan(CanvasPartition(size: tall, division: crease, pick: .small).first, 250)
    }

    /// Keyboard up on the outer screen: the message box still fits.
    func testKeyboard() {
        XCTAssertEqual(CanvasPartition(size: CGSize(width: 466, height: 480), division: nil, pick: .big).first, 260)
    }

    func testDoubleTapGoesRound() {
        XCTAssertEqual(StagePick.after(nil), .big)
        XCTAssertEqual(StagePick.after(.big), .half)
        XCTAssertEqual(StagePick.after(.half), .small)
        XCTAssertNil(StagePick.after(.small))
    }
}
