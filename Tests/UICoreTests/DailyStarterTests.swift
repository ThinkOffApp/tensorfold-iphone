import XCTest
@testable import UICore

final class DailyStarterTests: XCTestCase {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func day(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Date {
        utc.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
    }

    func testTheSameAllDay() {
        let morning = DailyStarter.pick(for: day(2026, 12, 14, hour: 0), calendar: utc)
        let night = DailyStarter.pick(for: day(2026, 12, 14, hour: 23), calendar: utc)
        XCTAssertEqual(morning, night)
    }

    func testFirstDayIsTheFirstAndTheNextDayMovesOn() {
        XCTAssertEqual(DailyStarter.pick(for: day(2026, 1, 1), calendar: utc), DailyStarter.all[0])
        XCTAssertEqual(DailyStarter.pick(for: day(2026, 1, 2), calendar: utc), DailyStarter.all[1])
    }

    func testWrapsAroundTheList() {
        let n = DailyStarter.all.count
        let first = DailyStarter.pick(for: day(2026, 1, 1), calendar: utc)
        let wrapped = DailyStarter.pick(for: utc.date(byAdding: .day, value: n, to: day(2026, 1, 1))!, calendar: utc)
        XCTAssertEqual(first, wrapped)
        // The last day of a leap year (366) still picks something in the list.
        let last = DailyStarter.pick(for: day(2028, 12, 31), calendar: utc)
        XCTAssertEqual(last, DailyStarter.all[(366 - 1) % n])
    }

    func testAShortListWraps() {
        let list = [DailyStarter(prompt: "a", canvas: true), DailyStarter(prompt: "b", canvas: false)]
        XCTAssertEqual(DailyStarter.pick(for: day(2026, 1, 3), calendar: utc, from: list).prompt, "a")
        XCTAssertEqual(DailyStarter.pick(for: day(2026, 1, 4), calendar: utc, from: list).prompt, "b")
    }

    func testListIsHalfCanvasAndShort() {
        XCTAssertEqual(DailyStarter.all.count, 30)
        XCTAssertEqual(DailyStarter.all.filter(\.canvas).count, 15)
        XCTAssertEqual(Set(DailyStarter.all.map(\.prompt)).count, 30)
        XCTAssertTrue(DailyStarter.all.allSatisfy { $0.prompt.count <= 80 })
    }
}
