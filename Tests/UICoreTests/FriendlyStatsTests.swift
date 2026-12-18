import XCTest
@testable import UICore

final class FriendlyStatsTests: XCTestCase {
    func testWordsComeFromTheMeasuredSpeed() {
        XCTAssertEqual(FriendlyStats.wordsLine(decodeTokPerSec: 11.1), "about 8 words a second")   // 8.325
        XCTAssertEqual(FriendlyStats.wordsLine(decodeTokPerSec: 9.0), "about 7 words a second")    // 6.75
        XCTAssertEqual(FriendlyStats.wordsLine(decodeTokPerSec: 1.4), "about 1 word a second")     // 1.05
        XCTAssertEqual(FriendlyStats.wordsLine(decodeTokPerSec: 0.5), "less than 1 word a second") // 0.375
    }

    func testNoMeasurementNoLine() {
        XCTAssertNil(FriendlyStats.wordsLine(decodeTokPerSec: 0))
        XCTAssertNil(FriendlyStats.wordsLine(decodeTokPerSec: -1))
        XCTAssertNil(FriendlyStats.wordsLine(decodeTokPerSec: .nan))
        XCTAssertNil(FriendlyStats.wordsLine(decodeTokPerSec: .infinity))
    }

    func testHeatFromThermalState() {
        XCTAssertEqual(FriendlyStats.heat(thermalState: 0), .cool)
        XCTAssertEqual(FriendlyStats.heat(thermalState: 1), .warm)
        XCTAssertEqual(FriendlyStats.heat(thermalState: 2), .warm)
        XCTAssertEqual(FriendlyStats.heat(thermalState: 3), .hot)
        // The raw values match ProcessInfo.ThermalState's.
        XCTAssertEqual(ProcessInfo.ThermalState.nominal.rawValue, 0)
        XCTAssertEqual(ProcessInfo.ThermalState.critical.rawValue, 3)
    }
}
