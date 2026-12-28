import XCTest
@testable import ModelDownloadCore

final class ModelStorageTests: XCTestCase {
    private let gb: Int64 = 1_000_000_000

    func testNoQuestionWithoutAnotherModel() { XCTAssertNil(ModelStorage.question(others: [])) }

    func testQuestionNamesTheLargestFirst() {
        let q = ModelStorage.question(others: [.init(name: "LFM3-1.7B", bytes: 3 * gb), .init(name: "Qwen4", bytes: 47 * gb),
                                               .init(name: "Inkling", bytes: 11 * gb)])
        XCTAssertEqual(q, "You also have Qwen4 (47.0 GB), Inkling (11.0 GB) and LFM3-1.7B (3.0 GB). Keep them, or delete what you no longer use?")
        XCTAssertEqual(ModelStorage.question(others: [.init(name: "Qwen4", bytes: 47 * gb)]),
                       "You also have Qwen4 (47.0 GB). Keep it, or delete what you no longer use?")
    }

    func testSummary() {
        XCTAssertEqual(ModelStorage.summary([], free: nil), "No model is here yet.")
        XCTAssertEqual(ModelStorage.summary([.init(name: "a", bytes: 3 * gb)], free: 80 * gb), "One model takes 3.0 GB. 80.0 GB is free.")
        XCTAssertEqual(ModelStorage.summary([.init(name: "a", bytes: 3 * gb), .init(name: "b", bytes: 47 * gb)], free: 80 * gb),
                       "2 models take 50.0 GB. 80.0 GB is free.")
    }

    func testFolderBytesCountsSubfoldersAndIsZeroWhenMissing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("storage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data(count: 1000).write(to: dir.appendingPathComponent("a.bin"))
        try Data(count: 234).write(to: dir.appendingPathComponent("sub/b.bin"))
        XCTAssertEqual(ModelStorage.folderBytes(dir), 1234)
        XCTAssertEqual(ModelStorage.folderBytes(dir.appendingPathComponent("nothing")), 0)
    }
}
