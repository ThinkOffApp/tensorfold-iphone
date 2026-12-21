import XCTest
@testable import CanvasCore

final class EyeRecoveryTests: XCTestCase {
    func testFallbackBeforeExpiryAcrossFrameRatesAndAfterSustainedRecovery() {
        for fps in [15, 30, 60] {
            var fallback = EyeFallback()
            for start in [0, fps] {
                if start > 0 {
                    for i in 1...4 {
                        let stamp = 1 - Double(4 - i) / Double(fps)
                        XCTAssertEqual(fallback.needsVision(at: stamp, hasUsablePoint: true), i < 4)
                    }
                }
                let first = (0..<fps).first {
                    fallback.needsVision(at: Double(start + $0) / Double(fps), hasUsablePoint: false)
                }
                XCTAssertEqual(first, Int(ceil(0.15 * Double(fps))))
            }
        }
    }

    func testFleetingNativeObservationsNeverInterruptVision() {
        var fallback = EyeFallback()
        XCTAssertFalse(fallback.needsVision(at: 0, hasUsablePoint: false))
        XCTAssertTrue(fallback.needsVision(at: 0.15, hasUsablePoint: false))
        for i in 1...120 {
            XCTAssertTrue(fallback.needsVision(at: 0.15 + Double(i) / 60, hasUsablePoint: i % 4 != 0))
        }
    }

    func testSteadyNativeInputAndShortGapsDoNotStartVision() {
        var fallback = EyeFallback()
        for i in 0..<600 {
            XCTAssertFalse(fallback.needsVision(at: Double(i) / 60, hasUsablePoint: i % 6 == 0))
        }
    }

    func testSearchReusesLastGoodOrientationAndCanSwitch() {
        var probes = EyeProbes()
        for i in 0..<5 {
            XCTAssertEqual(probes.index, i)
            probes.record(usable: i == 4, count: 5)
        }
        for i in [4,4,4,4,0,4,1,4,2,4,3,4,0] {
            XCTAssertEqual(probes.index, i)
            probes.record(usable: false, count: 5)
        }
        XCTAssertEqual(probes.index, 4)
        probes.record(usable: false, count: 5)
        XCTAssertEqual(probes.index, 1)
        probes.record(usable: true, count: 5)
        XCTAssertEqual(probes.index, 1)
    }
}
