import XCTest
@testable import UICore

final class PhotoGridTests: XCTestCase {
    func testAnOrdinaryPhotoKeepsItsOldSize() {
        for (tokens, long, short) in [(108, 384, 288), (192, 512, 384)] {
            XCTAssert(PhotoGrid.size(width: 4032, height: 3024, tokens: tokens) == (long, short))
            XCTAssert(PhotoGrid.size(width: 3024, height: 4032, tokens: tokens) == (short, long))
        }
    }

    func testEveryShapeStaysWholeAndWithinTheTokens() {
        for tokens in [108, 192] {
            for (w, h) in [(1000.0, 4000.0), (1206, 2622), (2622, 1206), (1000, 1000), (1920, 1080), (4000, 900), (100, 3000), (1, 1), (0, 0)] {
                let s = PhotoGrid.size(width: w, height: h, tokens: tokens)
                XCTAssertEqual(s.width % 32, 0); XCTAssertEqual(s.height % 32, 0)
                XCTAssertGreaterThanOrEqual(min(s.width, s.height), 64)
                XCTAssertLessThanOrEqual(s.width / 32 * (s.height / 32), tokens)
                if w >= 900, h >= 900 {
                    XCTAssertLessThan(abs(log(Double(s.width) / Double(s.height) / (w / h))), 0.12, "\(w)x\(h) in \(tokens): \(s)")
                    XCTAssertGreaterThan(s.width / 32 * (s.height / 32), tokens * 3 / 4, "\(w)x\(h) in \(tokens): \(s)")
                }
            }
        }
    }
}
