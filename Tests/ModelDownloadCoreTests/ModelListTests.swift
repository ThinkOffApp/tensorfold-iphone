import XCTest
@testable import ModelDownloadCore

/// The fetched model list: what is refused, which entry an app takes, and that a model on the phone keeps its manifest.
final class ModelListTests: XCTestCase {
    static let models = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Resources/Models")

    static func manifest(_ name: String) throws -> String {
        try String(contentsOf: models.appendingPathComponent(name + ".manifest.json"), encoding: .utf8)
    }

    static func entry(id: String, family: String, ios: String? = "0.4.4", manifest: String) -> String {
        let mins = ios.map { "{\"ios\":\"\($0)\",\"android\":\"0.4.4\"}" } ?? "{\"android\":\"0.4.4\"}"
        return "{\"id\":\"\(id)\",\"name\":\"\(id) name\",\"family\":\"\(family)\",\"minAppVersion\":\(mins),\"manifest\":\(manifest)}"
    }

    static func list(_ entries: [String], schema: Int = 1) -> Data {
        Data("{\"schema\":\(schema),\"generatedAt\":\"2026-12-14T18:00:00Z\",\"models\":[\(entries.joined(separator: ","))]}".utf8)
    }

    static func demo(revision: String = UnitTests.revision, files: String? = nil, total: Int = 30) -> String {
        String(decoding: UnitTests.manifestJSON(files: files, total: total, revision: revision), as: UTF8.self)
    }

    func testTheBundledManifestsMakeAValidList() throws {
        let list = try ModelList.parse(Self.list([
            Self.entry(id: "qwen4-35b-a3b-nvfp4", family: "qwen4", manifest: try Self.manifest("qwen4")),
            Self.entry(id: "inkling2-mini-exl3", family: "inkling2-exl3", manifest: try Self.manifest("inkling2-exl3")),
        ]))
        XCTAssertEqual(list.models.map(\.family), ["qwen4", "inkling2-exl3"])
        let both = list.usable(appVersion: "0.4.4", families: ["qwen4", "inkling2-exl3"])
        XCTAssertEqual(both["qwen4"]?.revision, "7d83fac3c8f038eebf69d6373e332853fb5001a7")
        XCTAssertEqual(both["inkling2-exl3"]?.files.count, 12)
        // No engine for Inkling in this build: its entry is dropped.
        XCTAssertEqual(Array(list.usable(appVersion: "0.4.4", families: ["qwen4"]).keys), ["qwen4"])
        // An app older than the entries gets nothing from the list.
        XCTAssertTrue(list.usable(appVersion: "0.4.3", families: ["qwen4", "inkling2-exl3"]).isEmpty)
    }

    func testFirstUsableEntryPerFamilyWins() throws {
        let newer = String(repeating: "2", count: 40)
        let list = try ModelList.parse(Self.list([
            Self.entry(id: "demo-next", family: "demo", ios: "0.5.0", manifest: Self.demo(revision: newer)),
            Self.entry(id: "demo-android-only", family: "demo", ios: nil, manifest: Self.demo(revision: newer)),
            Self.entry(id: "demo", family: "demo", manifest: Self.demo()),
        ]))
        XCTAssertEqual(list.usable(appVersion: "0.4.5", families: ["demo"])["demo"]?.revision, UnitTests.revision)
        XCTAssertEqual(list.usable(appVersion: "0.5", families: ["demo"])["demo"]?.revision, newer)
        XCTAssertEqual(list.usable(appVersion: "0.10.0", families: ["demo"])["demo"]?.revision, newer)
        XCTAssertTrue(list.usable(appVersion: "dev", families: ["demo"]).isEmpty, "an unreadable app version takes nothing")
    }

    func testTheUsersListGivesASecondQwen4() throws {
        let stock = try ModelManifest.parse(Data(try Self.manifest("qwen4").utf8))
        var other = stock
        other.repo = "someone/Other-Qwen4"
        other.instructions = "Say what is known."
        let text = String(decoding: try JSONEncoder().encode(other), as: UTF8.self)
        let list = try ModelList.parse(Self.list([
            Self.entry(id: "stock", family: "qwen4", manifest: try Self.manifest("qwen4")),
            Self.entry(id: "android-only", family: "qwen4", ios: nil, manifest: text),
            Self.entry(id: "later", family: "qwen4", ios: "9.9", manifest: text),
            Self.entry(id: "other", family: "qwen4", ios: "0.5", manifest: text),
        ]))
        let got = try XCTUnwrap(list.listedModel(appVersion: "0.5.1", own: [stock]))
        XCTAssertEqual(got.family, ModelList.listedQwen4)
        XCTAssertEqual(got.name, "other name")
        XCTAssertEqual(got.repo, "someone/Other-Qwen4")
        XCTAssertEqual(got.instructions, "Say what is known.")
        XCTAssertNotEqual(got.folder, stock.folder, "it never lands in the app's own model folder")
        XCTAssertNil(list.listedModel(appVersion: "0.4.9", own: [stock]))
        // The app's own list offers nothing extra, and an engine this app lacks is not taken.
        let own = try ModelList.parse(Self.list([
            Self.entry(id: "stock", family: "qwen4", manifest: try Self.manifest("qwen4")),
            Self.entry(id: "demo", family: "demo", manifest: Self.demo()),
        ]))
        XCTAssertNil(own.listedModel(appVersion: "0.5.1", own: [stock]))
        // Too many words refuse the list.
        other.instructions = String(repeating: "a", count: ModelManifest.maxInstructions + 1)
        let long = String(decoding: try JSONEncoder().encode(other), as: UTF8.self)
        XCTAssertThrowsError(try ModelList.parse(Self.list([Self.entry(id: "other", family: "qwen4", manifest: long)])))
    }

    func testListAddressesAreHttpsOnly() throws {
        XCTAssertEqual(try ModelList.address("  example.org/models.json\n").absoluteString, "https://example.org/models.json")
        XCTAssertEqual(try ModelList.address("HTTPS://example.org").scheme?.lowercased(), "https")
        XCTAssertThrowsError(try ModelList.address("http://example.org/models.json")) {
            XCTAssertEqual($0 as? ModelList.AddressProblem, .notSecure)
        }
        for bad in ["", "hello", "file:///etc/passwd", "https://", "https://user:pw@example.org/a", "not an address.com/x y"] {
            XCTAssertThrowsError(try ModelList.address(bad), bad)
        }
    }

    func testABadListIsRefusedWhole() {
        let good = Self.entry(id: "demo", family: "demo", manifest: Self.demo())
        let short = String(repeating: "a", count: 63)
        let cases: [(String, Data)] = [
            ("not json", Data("<html>".utf8)),
            ("future schema", Self.list([good], schema: 2)),
            ("sha256 not 64 hex", Self.list([good, Self.entry(id: "b", family: "demo", manifest: Self.demo(
                files: "[{\"path\":\"config.json\",\"size\":30,\"sha256\":\"\(short)\"}]"))])),
            ("upper case sha256", Self.list([Self.entry(id: "b", family: "demo", manifest: Self.demo(
                files: "[{\"path\":\"config.json\",\"size\":30,\"sha256\":\"\(String(repeating: "A", count: 64))\"}]"))])),
            ("empty file", Self.list([Self.entry(id: "b", family: "demo", manifest: Self.demo(
                files: "[{\"path\":\"a\",\"size\":0,\"sha256\":\"\(UnitTests.hexA)\"},{\"path\":\"b\",\"size\":30,\"sha256\":\"\(UnitTests.hexA)\"}]"))])),
            ("sizes do not add up", Self.list([Self.entry(id: "b", family: "demo", manifest: Self.demo(total: 31))])),
            ("path leaves the folder", Self.list([Self.entry(id: "b", family: "demo", manifest: Self.demo(
                files: "[{\"path\":\"../x\",\"size\":30,\"sha256\":\"\(UnitTests.hexA)\"}]"))])),
            ("not pinned", Self.list([Self.entry(id: "b", family: "demo", manifest: Self.demo(revision: "main"))])),
            ("family is not the manifest's", Self.list([Self.entry(id: "b", family: "qwen4", manifest: Self.demo())])),
            ("id twice", Self.list([good, good])),
            ("bad version", Self.list([Self.entry(id: "b", family: "demo", ios: "0.4.x", manifest: Self.demo())])),
            ("no name", Data(String(decoding: Self.list([good]), as: UTF8.self).replacingOccurrences(of: "\"demo name\"", with: "\" \"").utf8)),
        ]
        for (why, data) in cases {
            XCTAssertThrowsError(try ModelList.parse(data), why)
        }
        XCTAssertNoThrow(try ModelList.parse(Self.list([good])))
        XCTAssertThrowsError(try ModelList.parse(Data(count: ModelList.maxBytes + 1)), "too large")
    }

    func testVersionOrder() {
        XCTAssertEqual(ModelList.compare("0.4.4", "0.4.4"), 0)
        XCTAssertEqual(ModelList.compare("0.4", "0.4.0"), 0)
        XCTAssertEqual(ModelList.compare("0.4.10", "0.4.9"), 1)
        XCTAssertEqual(ModelList.compare("0.4.4", "0.5"), -1)
        XCTAssertEqual(ModelList.compare("1.0.0.1", "1"), 1)
        XCTAssertNil(ModelList.compare("0.4.4-beta", "0.4.4"))
        XCTAssertNil(ModelList.compare("", "0.4.4"))
        XCTAssertNil(ModelList.compare("1.2.3.4.5", "1"))
    }

    func testAModelOnThePhoneKeepsItsManifest() throws {
        let bundled = try ModelManifest.parse(UnitTests.manifestJSON())
        let listed = try ModelManifest.parse(UnitTests.manifestJSON(revision: String(repeating: "2", count: 40)))
        let kept = try ModelManifest.parse(UnitTests.manifestJSON(revision: String(repeating: "3", count: 40)))

        // Nothing on the phone: the list wins, then the bundled manifest. A kept one is stale.
        XCTAssertEqual(ModelList.choose(bundled: bundled, kept: kept, listed: listed, onDisk: false) { _ in false }, listed)
        XCTAssertEqual(ModelList.choose(bundled: bundled, kept: kept, listed: nil, onDisk: false) { _ in false }, bundled)
        XCTAssertNil(ModelList.choose(bundled: nil, kept: kept, listed: nil, onDisk: false) { _ in false })

        // Installed from the bundled manifest before the list existed: a newer list does not take it away.
        XCTAssertEqual(ModelList.choose(bundled: bundled, kept: nil, listed: listed, onDisk: true) { $0 == bundled }, bundled)
        // Installed from an earlier list, which has moved on since: the kept copy still describes it.
        XCTAssertEqual(ModelList.choose(bundled: bundled, kept: kept, listed: listed, onDisk: true) { $0 == kept }, kept)
        // Downloaded from the current list.
        XCTAssertEqual(ModelList.choose(bundled: bundled, kept: nil, listed: listed, onDisk: true) { $0 == listed }, listed)
        // Something on the phone that matches nothing yet (a download under way): keep going with what it began with.
        XCTAssertEqual(ModelList.choose(bundled: bundled, kept: kept, listed: listed, onDisk: true) { _ in false }, kept)
        XCTAssertEqual(ModelList.choose(bundled: bundled, kept: nil, listed: listed, onDisk: true) { _ in false }, bundled)
    }
}
