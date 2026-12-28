import XCTest
@testable import ModelDownloadCore

final class SmallPhoneTests: XCTestCase {
    func testWhichPhonesAreSmall() {
        XCTAssertTrue(SmallPhone.isSmall(physicalBytes: 8 << 30))
        XCTAssertTrue(SmallPhone.isSmall(physicalBytes: 7_900_000_000))
        XCTAssertFalse(SmallPhone.isSmall(physicalBytes: 12 << 30))
        XCTAssertFalse(SmallPhone.isSmall(physicalBytes: 11_800_000_000))   // a 12 GB phone reports a little less
    }

    func testLargerPhonesKeepWhatTheyHad() {
        XCTAssertEqual(SmallPhone.fastCacheMB(small: false), 4096)
        XCTAssertEqual(SmallPhone.clampFast(4096, small: false), 4096)
        XCTAssertEqual(SmallPhone.promptPass(small: false), "4096")
        XCTAssertEqual(SmallPhone.inklingCacheMB(small: false), 3840)
        XCTAssertEqual(SmallPhone.inklingRoomMB(availableMB: 8000, gpuMB: 5000, small: false), 8000)
    }

    func testSmallPhones() {
        XCTAssertEqual(SmallPhone.clampFast(4096, small: true), 1536)
        XCTAssertEqual(SmallPhone.clampFast(2560, small: true), 2560)   // picked by the user in this version
        XCTAssertEqual(SmallPhone.clampFast(1024, small: true), 1024)
        XCTAssertTrue(SmallPhone.fastChoicesMB(small: true).contains(SmallPhone.fastCacheMB(small: true)))
        XCTAssertEqual(SmallPhone.fastChoicesMB(small: true).max(), 2560)
        XCTAssertEqual(SmallPhone.inklingRoomMB(availableMB: 6089, gpuMB: 5461, small: true), 5461)
        XCTAssertEqual(SmallPhone.inklingRoomMB(availableMB: 6089, gpuMB: 0, small: true), 6089)
        XCTAssertEqual(SmallPhone.inklingRoomMB(availableMB: 0, gpuMB: 5461, small: true), 0)   // 0 means unknown
    }
}
