import XCTest
@testable import UICore

final class ChristmasTests: XCTestCase {
    func testTheSeasonStartsAndEndsByItself() {
        let c = Calendar(identifier: .gregorian)
        func on(_ y: Int, _ m: Int, _ d: Int) -> Bool { Christmas.season(c.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!, calendar: c) }
        XCTAssertTrue(on(2026, 12, 1) && on(2026, 12, 24) && on(2026, 12, 30) && on(2027, 12, 1))
        XCTAssertFalse(on(2026, 11, 30) || on(2026, 12, 31) || on(2027, 1, 1) || on(2027, 2, 6) || on(2027, 6, 24))
    }
}
