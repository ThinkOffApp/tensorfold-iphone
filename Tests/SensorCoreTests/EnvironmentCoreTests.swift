import XCTest
@testable import SensorCore

final class EnvironmentCoreTests: XCTestCase {
    func testQuestionsAboutTheEnvironmentMatch() {
        XCTAssertTrue(EnvironmentQuestion.matches("How is your environment?"))
        XCTAssertTrue(EnvironmentQuestion.matches("Fold8, where are you right now?"))
        XCTAssertTrue(EnvironmentQuestion.matches("what's the temperature"))
        XCTAssertFalse(EnvironmentQuestion.matches("Talk about the current stock market."))
    }

    func testPressureAltitude() {
        XCTAssertEqual(EnvironmentReading.pressureAltitude(hPa: 1013.25), 0, accuracy: 0.5)
        XCTAssertEqual(EnvironmentReading.pressureAltitude(hPa: 899), 1000, accuracy: 15)
    }

    func testReadingForModelSaysWhatWasMeasuredAndWhatNot() {
        var r = EnvironmentReading(localTime: "11:52")
        r.place = "Helsinki, Finland"
        r.latitude = 60.17; r.longitude = 24.94
        r.gpsAltitude = 24.6; r.gpsAltitudeAccuracy = 7.8
        r.pressureHPa = 1001.3
        r.speed = 0
        r.batteryPercent = 80; r.charging = false
        r.phoneHeat = "normally"
        let t = r.forModel()
        XCTAssertTrue(t.contains("near Helsinki, Finland (60.2 N, 24.9 E)"))
        XCTAssertTrue(t.contains("GPS altitude 25 m (within 8 m)"))
        XCTAssertTrue(t.contains("air pressure 1001 hPa, about 100 m above sea level by pressure"))
        XCTAssertTrue(t.contains("not moving"))
        XCTAssertTrue(t.contains("battery 80%, not charging"))
        XCTAssertTrue(t.contains("no air thermometer"))
        XCTAssertTrue(t.contains("11:52 local time"))

        var bare = EnvironmentReading(localTime: "09:00")
        bare.latitude = -33.87; bare.longitude = 151.21
        bare.missing = ["air pressure"]
        let b = bare.forModel()
        XCTAssertTrue(b.contains("near 33.9 S, 151.2 E (no city name: Web search is off)"))
        XCTAssertTrue(b.contains("Not available: air pressure."))
    }
}
