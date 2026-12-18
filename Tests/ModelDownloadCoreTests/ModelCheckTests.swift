import CryptoKit
import XCTest
@testable import ModelDownloadCore

/// ModelCheck on real files: intact, damaged, stopped part way, wrong size and missing.
final class ModelCheckTests: XCTestCase {
    private func hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    private func setUp(_ dir: URL) throws -> (ModelManifest, Data, Data) {
        var big = Data(count: 9 * 1024 * 1024 + 5)
        for i in 0..<big.count { big[i] = UInt8(truncatingIfNeeded: i &* 31) }
        let small = Data("{\"x\":1}".utf8)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try big.write(to: dir.appendingPathComponent("sub/big.bin"))
        try small.write(to: dir.appendingPathComponent("config.json"))
        let files = """
        [{"path":"sub/big.bin","size":\(big.count),"sha256":"\(hex(big))"},{"path":"config.json","size":\(small.count),"sha256":"\(hex(small))"}]
        """
        let m = try ModelManifest.parse(UnitTests.manifestJSON(files: files, total: big.count + small.count))
        return (m, big, small)
    }

    private func scratch(_ name: String = #function) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("check-\(name.filter(\.isLetter))-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testIntactThenDamagedThenStopped() throws {
        let dir = try scratch()
        let (m, big, _) = try setUp(dir)
        var last: Int64 = 0
        var r = try ModelCheck.run(dir: dir, manifest: m, shouldStop: { false }) { done, total, _, _, _ in
            XCTAssert(done >= last && done <= total)
            last = done
        }
        XCTAssertTrue(r.intact, r.summary)
        XCTAssertEqual(last, m.totalBytes)
        XCTAssertTrue(r.summary.hasPrefix("All 2 model files are intact"))

        var bad = big
        bad[12345] ^= 1
        try bad.write(to: dir.appendingPathComponent("sub/big.bin"))
        r = try ModelCheck.run(dir: dir, manifest: m, shouldStop: { false }) { _, _, _, _, _ in }
        XCTAssertFalse(r.intact)
        XCTAssertEqual(r.damaged.map(\.path), ["sub/big.bin"])
        XCTAssertTrue(r.summary.contains("Damaged: sub/big.bin"), r.summary)

        // stopped after the damaged first file: says so, and is never intact
        var stop = false
        r = try ModelCheck.run(dir: dir, manifest: m, shouldStop: { stop }) { _, _, i, _, _ in if i == 2 { stop = true } }
        XCTAssertTrue(r.stopped && !r.intact)
        XCTAssertTrue(r.summary.hasPrefix("Stopped: 1 of 2 files verified, 1 damaged"), r.summary)

        // stopped inside the first file
        try big.write(to: dir.appendingPathComponent("sub/big.bin"))
        stop = false
        r = try ModelCheck.run(dir: dir, manifest: m, shouldStop: { stop }) { done, _, _, _, _ in if done >= 4 << 20 { stop = true } }
        XCTAssertTrue(r.summary.hasPrefix("Stopped: 0 of 2 files verified, none damaged so far"), r.summary)
    }

    func testWrongSizeAndMissingNeedNoHashing() throws {
        let dir = try scratch()
        let (m, _, _) = try setUp(dir)
        try Data().write(to: dir.appendingPathComponent("config.json"))
        var r = try ModelCheck.run(dir: dir, manifest: m, shouldStop: { false }) { _, _, _, _, _ in XCTFail("hashed") }
        XCTAssertEqual(r.wrongSize.map(\.path), ["config.json"])
        XCTAssertTrue(r.summary.hasPrefix("The model is incomplete"), r.summary)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("sub/big.bin"))
        r = ModelCheck.sizes(dir: dir, manifest: m)
        XCTAssertEqual(r.missing.map(\.path), ["sub/big.bin"])
        // a folder with only config.json (the old "installed" test) is not a model
        let empty = try scratch("empty")
        try Data("{}".utf8).write(to: empty.appendingPathComponent("config.json"))
        XCTAssertEqual(ModelCheck.sizes(dir: empty, manifest: m).missing.count, 1)
    }

    // MARK: Main model and draft head

    private let shard = "model-00010-of-00011.safetensors"

    /// config.json (main), a shard that carries the head's tensors among main ones (sourced), and the head's own file (sourced).
    private func headManifest(family: String = "qwen4", repo: String = ModelManifest.draftHeadRepo,
                              extra: String = "") throws -> ModelManifest {
        let rev = String(repeating: "2", count: 40), h = String(repeating: "a", count: 64)
        let files = #"[{"path":"config.json","size":3,"sha256":"\#(h)"},{"path":"\#(shard)","size":8,"sha256":"\#(h)","repo":"\#(repo)","revision":"\#(rev)"},{"path":"\#(ModelManifest.draftHeadFile)","size":4,"sha256":"\#(h)","repo":"\#(repo)","revision":"\#(rev)"}\#(extra)]"#
        return try ModelManifest.parse(UnitTests.manifestJSON(files: files, total: 15 + (extra.isEmpty ? 0 : 5), family: family))
    }

    private func put(_ dir: URL, _ name: String, _ n: Int) throws {
        try Data(count: n).write(to: dir.appendingPathComponent(name))
    }

    private func receipt(_ dir: URL, _ paths: [String]) throws {
        let h = String(repeating: "a", count: 64)
        let obj: [String: Any] = ["sha256": Dictionary(uniqueKeysWithValues: paths.map { ($0, h) })]
        try JSONSerialization.data(withJSONObject: obj).write(to: dir.appendingPathComponent(ModelStore.receiptName))
    }

    /// An install from before the update: shards of the right size, no head file, no receipt. The main model is fine,
    /// the update is both sourced files, and the missing head file alone does not make the folder a bad model.
    func testOlderInstallRunsWithoutTheDraftHead() throws {
        let dir = try scratch(), m = try headManifest()
        try put(dir, "config.json", 3); try put(dir, shard, 8)
        var d = ModelStore.draftHead(dir: dir, manifest: m)
        XCTAssertTrue(d.mainOK)
        XCTAssertFalse(d.ready)
        XCTAssertEqual(d.updateBytes, 12)
        XCTAssertEqual(ModelCheck.sizes(dir: dir, manifest: m).mainProblems, [])
        XCTAssertEqual(ModelCheck.sizes(dir: dir, manifest: m).missing.map(\.path), [ModelManifest.draftHeadFile])

        // The shard is vouched for (checked earlier) but the head file is still missing: only it is left.
        try receipt(dir, [shard])
        d = ModelStore.draftHead(dir: dir, manifest: m)
        XCTAssertTrue(d.mainOK)
        XCTAssertEqual(d.updateBytes, 4)

        // Everything there and vouched for.
        try put(dir, ModelManifest.draftHeadFile, 4); try receipt(dir, [shard, ModelManifest.draftHeadFile])
        d = ModelStore.draftHead(dir: dir, manifest: m)
        XCTAssertTrue(d.mainOK && d.ready)
        XCTAssertTrue(ModelStore.sourcedFilesConfirmed(dir: dir, manifest: m))
    }

    /// A problem in the main model keeps the blocking error, whatever the head says; the shards count as main model.
    func testMainModelProblemsStillBlock() throws {
        let dir = try scratch(), m = try headManifest()
        try put(dir, "config.json", 3); try put(dir, ModelManifest.draftHeadFile, 4); try receipt(dir, [shard, ModelManifest.draftHeadFile])
        // the shard is missing
        var d = ModelStore.draftHead(dir: dir, manifest: m)
        XCTAssertFalse(d.mainOK)
        XCTAssertEqual(ModelCheck.sizes(dir: dir, manifest: m).mainProblems.map(\.path), [shard])
        // the shard has the wrong size, and config.json too
        try put(dir, shard, 7); try put(dir, "config.json", 2)
        d = ModelStore.draftHead(dir: dir, manifest: m)
        XCTAssertFalse(d.mainOK)
        XCTAssertEqual(ModelCheck.sizes(dir: dir, manifest: m).mainProblems.count, 2)
    }

    /// Only Qwen's own draft-head files may wait for the update. A sourced file outside that set, or the same names in
    /// another model or from another repo, still has to be vouched for before the model runs.
    func testOnlyTheKnownDraftHeadFilesMayWait() throws {
        let rev = String(repeating: "2", count: 40), h = String(repeating: "a", count: 64)
        let other = #",{"path":"other.bin","size":5,"sha256":"\#(h)","repo":"ours/p","revision":"\#(rev)"}"#
        var dir = try scratch("other"), m = try headManifest(extra: other)
        try put(dir, "config.json", 3); try put(dir, shard, 8); try put(dir, "other.bin", 5)
        XCTAssertFalse(ModelStore.draftHead(dir: dir, manifest: m).mainOK)
        try receipt(dir, ["other.bin"])
        XCTAssertTrue(ModelStore.draftHead(dir: dir, manifest: m).mainOK)
        XCTAssertEqual(ModelStore.draftHead(dir: dir, manifest: m).updateBytes, 12)

        for (family, repo) in [("demo", ModelManifest.draftHeadRepo), ("qwen4", "ours/p")] {
            dir = try scratch("\(family)-\(repo.count)"); m = try headManifest(family: family, repo: repo)
            try put(dir, "config.json", 3); try put(dir, shard, 8)
            XCTAssertFalse(ModelStore.draftHead(dir: dir, manifest: m).mainOK, "\(family) \(repo)")
        }
    }
}
