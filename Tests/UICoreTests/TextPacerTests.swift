import XCTest
@testable import UICore

final class TextPacerTests: XCTestCase {
    /// 12 characters every 100 ms, as a step of the engine brings them.
    private func run(seconds: Double) -> (grew: [Int], lag: [Int], pacer: TextPacer, target: Int) {
        var p = TextPacer(), target = 0, last = 0, grew: [Int] = [], lag: [Int] = []
        for i in 0..<Int(seconds * 30) {
            target = (i / 3 + 1) * 12
            let n = p.step(target: target, dt: 1.0 / 30, done: false)
            grew.append(n - last); lag.append(target - n); last = n
        }
        return (grew, lag, p, target)
    }

    func testBurstsBecomeAnEvenFlow() {
        let r = run(seconds: 5)
        let steady = r.grew.dropFirst(45)
        XCTAssertGreaterThanOrEqual(steady.min()!, 2)          // 4 on average; as they arrive it is 12, 0, 0
        XCTAssertLessThanOrEqual(steady.max()!, 6)
        XCTAssertLessThanOrEqual(r.lag.dropFirst(45).max()!, 48)   // 0.4 s of text
        XCTAssertEqual(r.grew.first!, 1)
    }

    func testTheEndComesQuickly() {
        var (_, _, p, target) = run(seconds: 3), steps = 0
        while p.step(target: target, dt: 1.0 / 30, done: true) < target { steps += 1 }
        XCTAssertLessThan(steps, 8)
    }

    func testNeverPastTheTextAndNeverBack() {
        var p = TextPacer(), last = 0
        for target in [3, 3, 3, 40, 40, 41, 90, 90, 90, 90] {
            let n = p.step(target: target, dt: 0.05, done: false)
            XCTAssertLessThanOrEqual(n, target); XCTAssertGreaterThanOrEqual(n, last); last = n
        }
        XCTAssertEqual(p.step(target: 5, dt: 0.05, done: false), 5)      // the text was replaced by a shorter one
        XCTAssertEqual(p.step(target: 5000, dt: 0.05, done: false), 5000)  // an old chat
        XCTAssertEqual(p.step(target: 0, dt: 0.05, done: true), 0)
    }
}
