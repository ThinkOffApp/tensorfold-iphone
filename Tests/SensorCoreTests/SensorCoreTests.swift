import XCTest
@testable import SensorCore
final class SensorCoreTests: XCTestCase {
    func testSoundGateDoesNotConsumeWhileModelBusy() {
        var gate = SoundEventGate(); let now = Date()
        XCTAssertFalse(gate.accept("doorbell", confidence: 0.99, at: now, modelReady: false))
        XCTAssertFalse(gate.accept("doorbell", confidence: 0.5, at: now, modelReady: true))
        XCTAssertTrue(gate.accept("doorbell", confidence: 0.99, at: now, modelReady: true))
        XCTAssertFalse(gate.accept("doorbell", confidence: 0.99, at: now.addingTimeInterval(59), modelReady: true))
        XCTAssertTrue(gate.accept("doorbell", confidence: 0.99, at: now.addingTimeInterval(60), modelReady: true))
        XCTAssertFalse(gate.accept("water", confidence: .nan, at: now, modelReady: true))
    }
    func testPlacePersistenceNearbyPhotoAndErase() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try PlaceStore(directory: dir)
        try store.add(PlaceNote(text: "car", latitude: 60, longitude: 25), photo: Data([1,2,3]))
        try store.add(PlaceNote(text: "far", latitude: 61, longitude: 25))
        try store.add(PlaceReminder(text: "milk", latitude: 60, longitude: 25))
        let reopened = try PlaceStore(directory: dir)
        XCTAssertEqual(reopened.nearby(latitude: 60.001, longitude: 25).map(\.text), ["car"])
        let photo = try XCTUnwrap(reopened.archive.notes.first?.photoName)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(photo)), Data([1,2,3]))
        XCTAssertEqual(reopened.archive.reminders.count, 1)
        try reopened.erase()
        XCTAssertEqual(try PlaceStore(directory: dir).archive.notes.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(photo).path))
    }
    func testRejectInvalidCoordinates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try PlaceStore(directory: dir)
        XCTAssertThrowsError(try store.add(PlaceNote(text: "bad", latitude: 91, longitude: 0)))
        XCTAssertThrowsError(try store.add(PlaceReminder(text: "bad", latitude: 0, longitude: .nan)))
        XCTAssertEqual(store.archive.notes.count, 0)
    }

    func testCompassAndDistanceWords() {
        // Helsinki Cathedral to Kamppi: west-south-west, about 1.2 km.
        let b = PlaceMath.bearing(fromLatitude: 60.1704, fromLongitude: 24.9522, toLatitude: 60.1685, toLongitude: 24.9316)
        XCTAssertEqual(PlaceMath.compass(b), "west")
        XCTAssertEqual(PlaceMath.compass(0), "north")
        XCTAssertEqual(PlaceMath.compass(359), "north")
        XCTAssertEqual(PlaceMath.compass(135), "south-east")
        XCTAssertEqual(PlaceMath.distanceText(3), "10 m")
        XCTAssertEqual(PlaceMath.distanceText(444), "440 m")
        XCTAssertEqual(PlaceMath.distanceText(1234), "1.2 km")
        XCTAssertEqual(PlaceMath.distanceText(34_600), "35 km")
    }

    func testFindPlaceTakesTheNewestMatch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PlaceStore(directory: dir)
        try store.add(PlaceNote(text: "car", latitude: 60, longitude: 24))
        try store.add(PlaceNote(text: "Home", latitude: 60.1, longitude: 24.1))
        try store.add(PlaceNote(text: "car", latitude: 61, longitude: 25))
        XCTAssertEqual(store.find("CAR")?.latitude, 61)
        XCTAssertEqual(store.find("my home")?.text, "Home")
        XCTAssertNil(store.find("bike"))
        try? FileManager.default.removeItem(at: dir)
    }
}
