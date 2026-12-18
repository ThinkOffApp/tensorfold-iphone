import XCTest
@testable import ModelDownloadCore

final class CaramelPackTests: XCTestCase {
    private func inventory() throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Models/caramel-2.manifest.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    private func data(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    func testUnpublishedVoiceIsHiddenAndPublishedPackRequiresCompletePinnedInventory() throws {
        var object = try inventory()
        // The bundled list is the published pack (17 Dec 2026); a blank source keeps the voice hidden.
        XCTAssertEqual(try CaramelPack.publishedManifest(data(object))?.repo, "ThinkOff/Caramel-2-8bit-iPhone")
        object["repo"] = ""
        object["revision"] = ""
        XCTAssertNil(try CaramelPack.publishedManifest(data(object)))
        object["repo"] = "ThinkOff/test-voice"
        object["revision"] = String(repeating: "a", count: 40)
        let manifest = try XCTUnwrap(CaramelPack.publishedManifest(data(object)))
        XCTAssertEqual(manifest.folder, "caramel-2")
        XCTAssertEqual(Set(manifest.files.map(\.path)), CaramelPack.requiredFiles)
        XCTAssertEqual(manifest.totalBytes, 1_368_378_909)
        object["revision"] = "main"
        XCTAssertThrowsError(try CaramelPack.publishedManifest(data(object)))
    }
    func testVoiceCannotInstallToAnotherFolderOrOmitLicences() throws {
        var object = try inventory()
        object["repo"] = "ThinkOff/test-voice"
        object["revision"] = String(repeating: "b", count: 40)
        object["folder"] = "model"
        XCTAssertThrowsError(try CaramelPack.publishedManifest(data(object)))
        object["folder"] = "caramel-2"
        var files = try XCTUnwrap(object["files"] as? [[String: Any]])
        files.removeAll { $0["path"] as? String == "NOTICE" }
        object["files"] = files
        object["totalBytes"] = files.reduce(Int64(0)) { $0 + (($1["size"] as? NSNumber)?.int64Value ?? 0) }
        XCTAssertThrowsError(try CaramelPack.publishedManifest(data(object)))
    }
}
