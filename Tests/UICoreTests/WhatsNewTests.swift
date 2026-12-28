import XCTest
@testable import UICore

final class WhatsNewTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "whatsnew-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testShowsOnTheFirstThreeOpensOnly() {
        let d = freshDefaults()
        let shown = (0..<5).map { _ in WhatsNewGate.shouldShow(appVersion: "0.6", notesVersion: "0.6", defaults: d) }
        XCTAssertEqual(shown, [true, true, true, false, false])
    }

    func testANewVersionShowsAgain() {
        let d = freshDefaults()
        for _ in 0..<3 { _ = WhatsNewGate.shouldShow(appVersion: "0.6", notesVersion: "0.6", defaults: d) }
        XCTAssertTrue(WhatsNewGate.shouldShow(appVersion: "0.7", notesVersion: "0.7", defaults: d))
    }

    func testNotesForAnotherVersionNeverShow() {
        let d = freshDefaults()
        XCTAssertFalse(WhatsNewGate.shouldShow(appVersion: "0.6", notesVersion: "0.5", defaults: d))
        XCTAssertFalse(WhatsNewGate.shouldShow(appVersion: "0.6", notesVersion: nil, defaults: d))
        XCTAssertEqual(d.integer(forKey: WhatsNewGate.key("0.6")), 0, "a skipped open is not counted")
    }

    func testDontShowAgainStopsThisVersion() {
        let d = freshDefaults()
        XCTAssertTrue(WhatsNewGate.shouldShow(appVersion: "0.6", notesVersion: "0.6", defaults: d))
        WhatsNewGate.stop(appVersion: "0.6", defaults: d)
        XCTAssertFalse(WhatsNewGate.shouldShow(appVersion: "0.6", notesVersion: "0.6", defaults: d))
    }

    func testTheBundledNotesDecode() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/whats-new.json")
        let notes = try XCTUnwrap(WhatsNewNotes.decode(Data(contentsOf: url)))
        XCTAssertFalse(notes.title.isEmpty)
        XCTAssertTrue(notes.items.allSatisfy { !$0.title.isEmpty && !$0.text.isEmpty })
        // The store build has neither Remote nor Rooms, and the 3D view that follows the eyes waits for 0.9 (HologramCore.offered).
        let store = notes.items.map { $0.title + $0.text }.joined().lowercased()
        for word in ["remote", "rooms", "3d", "eye"] { XCTAssertFalse(store.contains(word), word) }
        let test = try XCTUnwrap(WhatsNewNotes.decode(Data(contentsOf: url), has: ["remote", "rooms"]))
        XCTAssertEqual(test.items.count, notes.items.count + 2)
        XCTAssertTrue(test.items[0].title.hasPrefix("Remote"))
    }

    func testEmptyOrBrokenNotesAreIgnored() {
        XCTAssertNil(WhatsNewNotes.decode(Data("{\"version\":\"0.6\",\"title\":\"x\",\"items\":[]}".utf8)))
        XCTAssertNil(WhatsNewNotes.decode(Data("not json".utf8)))
    }
}
