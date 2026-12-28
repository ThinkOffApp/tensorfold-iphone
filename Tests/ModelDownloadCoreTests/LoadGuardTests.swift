import XCTest
@testable import ModelDownloadCore

final class LoadGuardTests: XCTestCase {
    private var defaults: UserDefaults!
    override func setUp() { defaults = UserDefaults(suiteName: "LoadGuardTests"); defaults.removePersistentDomain(forName: "LoadGuardTests") }
    override func tearDown() { defaults.removePersistentDomain(forName: "LoadGuardTests") }

    func testAClosedLoadIsSeenOnce() {
        XCTAssertNil(LoadGuard.takeLast(build: "7", in: defaults))
        LoadGuard.begin("qwen4", cacheMB: 2560, build: "7", in: defaults)
        let last = LoadGuard.takeLast(build: "7", in: defaults)
        XCTAssertEqual(last?.family, "qwen4")
        XCTAssertEqual(last?.cacheMB, 2560)
        XCTAssertNil(LoadGuard.takeLast(build: "7", in: defaults))
    }

    func testLeavingTheAppIsNotACrash() {
        LoadGuard.begin("qwen4", cacheMB: 1536, build: "7", in: defaults)
        LoadGuard.end(in: defaults)
        XCTAssertNil(LoadGuard.takeLast(build: "7", in: defaults))
    }

    func testAnUpdateIsNotACrash() {
        LoadGuard.begin("qwen4", cacheMB: 4096, build: "6", in: defaults)
        XCTAssertNil(LoadGuard.takeLast(build: "7", in: defaults))
    }

    func testTheNextSmallerSize() {
        let small = SmallPhone.fastChoicesMB(small: true)
        XCTAssertEqual(LoadGuard.smaller(than: 2560, choices: small), 2048)
        XCTAssertEqual(LoadGuard.smaller(than: 1536, choices: small), 1024)
        XCTAssertNil(LoadGuard.smaller(than: 1024, choices: small))
        XCTAssertEqual(LoadGuard.smaller(than: 1500, choices: small), 1024)   // a size fitted to free memory
        XCTAssertNil(LoadGuard.smaller(than: 1024, choices: [256, 512, 1024, 1536, 2048]))
        XCTAssertNil(LoadGuard.smaller(than: 0, choices: []))   // models without a cache
    }
}
