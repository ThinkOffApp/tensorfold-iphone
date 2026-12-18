import XCTest
@testable import ModelDownloadCore

/// The app section of the model list and when "LocalFrontier X is out" is shown.
final class AppUpdateTests: XCTestCase {
    static func list(app: String) -> Data {
        let entry = ModelListTests.entry(id: "demo", family: "demo", manifest: ModelListTests.demo())
        return Data("""
        {"schema":1,"generatedAt":"2026-12-14T18:00:00Z","models":[\(entry)],"app":\(app),"somethingNew":{"x":1}}
        """.utf8)
    }

    static let app = """
    {"ios":{"version":"0.5.0","notes":"https://localfrontier.app/"},
     "play":{"version":"0.5.1","notes":"https://localfrontier.app/"},
     "github":{"version":"0.5.1","notes":"https://github.com/o/r/releases/tag/v0.5.1",
               "apk":{"url":"https://github.com/o/r/releases/download/v0.5.1/a.apk","sha256":"\(UnitTests.hexA)","size":5}}}
    """

    func testTheAppSectionDoesNotDisturbTheModelList() throws {
        let data = Self.list(app: Self.app)
        XCTAssertEqual(try ModelList.parse(data).models.count, 1, "the list checks ignore keys they do not know")
        let app = try XCTUnwrap(AppReleases.parse(data))
        XCTAssertEqual(app.ios?.version, "0.5.0")
        XCTAssertEqual(app.github?.version, "0.5.1")
        // A broken app section loses only itself, or only its broken channel.
        XCTAssertEqual(try ModelList.parse(Self.list(app: "\"nonsense\"")).models.count, 1)
        XCTAssertNil(AppReleases.parse(Self.list(app: "\"nonsense\"")))
        let half = try XCTUnwrap(AppReleases.parse(Self.list(app: """
        {"ios":{"version":"0.5.x","notes":"https://localfrontier.app/"},"play":{"version":"0.5.1","notes":"http://plain"},
         "github":{"version":"0.5.1","notes":"https://github.com/o/r"}}
        """)))
        XCTAssertNil(half.ios)
        XCTAssertNil(half.play)
        XCTAssertEqual(half.github?.version, "0.5.1")
        XCTAssertNil(AppReleases.parse(Data(ModelListTests.list([ModelListTests.entry(id: "d", family: "demo", manifest: ModelListTests.demo())]))))
    }

    func testOnlyANewerVersionIsOfferedAndNotNowHoldsUntilTheNext() {
        XCTAssertEqual(AppUpdate.offer(latest: "0.4.5", running: "0.4.4", dismissed: nil, enabled: true), "0.4.5")
        XCTAssertEqual(AppUpdate.offer(latest: "0.5", running: "0.4.10", dismissed: nil, enabled: true), "0.5")
        XCTAssertNil(AppUpdate.offer(latest: "0.4.4", running: "0.4.4", dismissed: nil, enabled: true), "same")
        XCTAssertNil(AppUpdate.offer(latest: "0.4.4", running: "0.4.4.0", dismissed: nil, enabled: true), "same, written longer")
        XCTAssertNil(AppUpdate.offer(latest: "0.4.3", running: "0.4.4", dismissed: nil, enabled: true), "older")
        XCTAssertNil(AppUpdate.offer(latest: nil, running: "0.4.4", dismissed: nil, enabled: true), "no list")
        XCTAssertNil(AppUpdate.offer(latest: "0.4.5", running: "dev", dismissed: nil, enabled: true), "unreadable running version")
        XCTAssertNil(AppUpdate.offer(latest: "0.4.5", running: "0.4.4", dismissed: nil, enabled: false), "setting off")
        XCTAssertNil(AppUpdate.offer(latest: "0.4.5", running: "0.4.4", dismissed: "0.4.5", enabled: true), "not now")
        XCTAssertEqual(AppUpdate.offer(latest: "0.4.6", running: "0.4.4", dismissed: "0.4.5", enabled: true), "0.4.6", "next version")
    }

    func testTestFlightOrAppStore() {
        let base = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/X/StoreKit")
        XCTAssertEqual(AppUpdate.store(receiptURL: base.appendingPathComponent("sandboxReceipt")), .testFlight)
        XCTAssertEqual(AppUpdate.store(receiptURL: base.appendingPathComponent("receipt")), .appStore)
        XCTAssertEqual(AppUpdate.store(receiptURL: nil), .appStore)
        XCTAssertEqual(AppUpdate.updateURL(.appStore).absoluteString, "https://apps.apple.com/app/id6845725343")
        XCTAssertEqual(AppUpdate.updateURL(.testFlight).absoluteString, "itms-beta://beta.itunes.apple.com/v1/app/6845725343")
    }
}
