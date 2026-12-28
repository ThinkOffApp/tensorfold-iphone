import CryptoKit
import XCTest
@testable import ModelDownloadCore

/// A download over an installed model (the draft-head update) or over an incomplete one, stopped at every step: the
/// installed folder keeps working until each new file is there and checked, and nothing good is deleted or fetched again.
final class UpdateTests: XCTestCase {
    private let shard = "model-00010-of-00011.safetensors"
    private let head = ModelManifest.draftHeadFile
    private var root: URL!
    private var documents: URL!
    private var source: URL!
    private var manifest: ModelManifest!
    private var servers: [DownloadTests.Server] = []
    private var downloaders: [ModelDownloader] = []
    private var fm: FileManager { FileManager.default }

    override func setUpWithError() throws {
        continueAfterFailure = false
        let base = ProcessInfo.processInfo.environment["TF_TEST_SCRATCH"].map { URL(fileURLWithPath: $0) } ?? fm.temporaryDirectory
        root = base.appendingPathComponent("update-" + UUID().uuidString.prefix(8))
        documents = root.appendingPathComponent("Documents")
        source = root.appendingPathComponent("source")
        try fm.createDirectory(at: documents, withIntermediateDirectories: true)
        try fm.createDirectory(at: source.appendingPathComponent("tok"), withIntermediateDirectories: true)
        var list: [[String: Any]] = [], total = 0
        for (path, size, sourced) in [("config.json", 40, false), ("model-00001-of-00011.safetensors", 300_000, false),
                                      (shard, 200_000, true), (head, 100_000, true), ("tok/tokenizer.json", 5000, false)] {
            let data = path == "config.json" ? Data(repeating: 0x20, count: size) : DownloadTests.random(size)
            try data.write(to: source.appendingPathComponent(path))
            var file: [String: Any] = ["path": path, "size": size, "sha256": hex(data)]
            if sourced { file["repo"] = ModelManifest.draftHeadRepo; file["revision"] = DownloadTests.revision }
            list.append(file)
            total += size
        }
        manifest = try ModelManifest.parse(UnitTests.manifestJSON(
            files: String(decoding: JSONSerialization.data(withJSONObject: list), as: UTF8.self), total: total,
            revision: DownloadTests.revision, copies: #"[{"path":"tokenizer.json","from":"tok/tokenizer.json"}]"#, family: "qwen4"))
    }

    override func tearDown() {
        downloaders.forEach { $0.shutdown() }
        servers.forEach { $0.stop() }
        try? fm.removeItem(at: root)
    }

    private func hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
    private var store: ModelStore { ModelStore(manifest: manifest, documents: documents) }
    private var works: Bool { ModelStore.draftHead(dir: store.finalDir, manifest: manifest).mainOK }
    private func number(_ path: String) -> Int { manifest.files.firstIndex { $0.path == path }! }
    private func inode(_ path: String) throws -> UInt64 {
        try XCTUnwrap(fm.attributesOfItem(atPath: store.finalDir.appendingPathComponent(path).path)[.systemFileNumber] as? UInt64)
    }

    private func put(_ path: String, in dir: URL, _ data: Data? = nil) throws {
        let to = dir.appendingPathComponent(path)
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (data ?? Data(contentsOf: source.appendingPathComponent(path))).write(to: to)
    }

    /// Qwen4 as installed before the draft-head update: the older shard at the same size, no head file, a receipt
    /// that names no sha256.
    private func installOldModel() throws {
        for f in manifest.files where f.repo == nil { try put(f.path, in: store.finalDir) }
        try put("tokenizer.json", in: store.finalDir, Data(contentsOf: source.appendingPathComponent("tok/tokenizer.json")))
        try put(shard, in: store.finalDir, Data(repeating: 9, count: 200_000))
        try put("tf-resident-q8.bin", in: store.finalDir, Data("the engine's own".utf8))
        let receipt = ["repo": manifest.repo, "revision": manifest.revision]
        try JSONSerialization.data(withJSONObject: receipt).write(to: store.finalDir.appendingPathComponent(ModelStore.receiptName))
        XCTAssertTrue(works)
        XCTAssertFalse(store.finalComplete)
    }

    private func server(_ flags: [String] = []) throws -> DownloadTests.Server {
        let s = try DownloadTests.Server(root: source, log: root.appendingPathComponent("server-\(servers.count).log"), flags)
        servers.append(s)
        return s
    }

    /// What the next launch of the app makes. `free`: the bytes the phone reports.
    private func launch(_ s: DownloadTests.Server? = nil, free: Int64 = 1 << 40) -> ModelDownloader {
        downloaders.forEach { $0.shutdown() }
        var options = ModelDownloader.Options()
        options.baseURL = s?.base ?? URL(string: "http://127.0.0.1:9")!
        options.segmentBytes = 50_000
        options.tasksInFlight = 2
        options.marginBytes = 1000
        options.retryDelay = { _ in 0 }
        options.freeBytes = { _ in free }
        options.callbackQueue = DispatchQueue(label: "test.callbacks")
        let d = ModelDownloader(manifest: manifest, documents: documents, options: options)
        downloaders.append(d)
        d.restoreAndWait()
        return d
    }

    private func waitInstalled(_ d: ModelDownloader, file: StaticString = #filePath, line: UInt = #line) {
        let end = Date().addingTimeInterval(30)
        while d.snapshot.phase != .installed, Date() < end { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(d.snapshot.phase, .installed, file: file, line: line)
    }

    /// The whole current model is there, checked by content, with nothing of the download left.
    private func assertUpdated(file: StaticString = #filePath, line: UInt = #line) throws {
        for f in manifest.files {
            XCTAssertEqual(try FileHasher.sha256Hex(of: store.finalDir.appendingPathComponent(f.path)), f.sha256, f.path, file: file, line: line)
        }
        XCTAssertEqual(try Data(contentsOf: store.finalDir.appendingPathComponent("tokenizer.json")),
                       try Data(contentsOf: source.appendingPathComponent("tok/tokenizer.json")), file: file, line: line)
        XCTAssertTrue(store.finalComplete, file: file, line: line)
        XCTAssertTrue(ModelStore.draftHead(dir: store.finalDir, manifest: manifest).ready, file: file, line: line)
        XCTAssertEqual(InstalledModel.check(manifest: manifest, dir: store.finalDir), .verified, file: file, line: line)
        XCTAssertTrue(ModelStore.isExcludedFromBackup(store.finalDir), file: file, line: line)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: documents.path), [manifest.folder], file: file, line: line)
    }

    // MARK: The update

    /// The report: Update tapped with too little space removed the 47 GB model.
    func testAnUpdateThatDoesNotFitLeavesTheModelAlone() throws {
        try installOldModel()
        let before = try fm.subpathsOfDirectory(atPath: documents.path).sorted()
        let d = launch(free: 1000)
        let copies: Int64 = 5000   // tokenizer.json is made anew
        XCTAssertEqual(d.start(allowCellular: false), .notEnoughSpace(needed: 300_000 + copies + 1000, free: 1000))
        XCTAssertTrue(works, "the model still runs")
        XCTAssertEqual(launch(free: 1000).snapshot.phase, .idle)
        XCTAssertTrue(works, "and after the next launch")
        XCTAssertEqual(try fm.subpathsOfDirectory(atPath: documents.path).sorted(), before)
    }

    func testTheModelRunsWhileItsUpdateDownloadsAndAfterARelaunch() throws {
        try installOldModel()
        let first = "model-00001-of-00011.safetensors"
        let untouched = try inode(first)
        let slow = try server(["--rate", "100000"])
        let d = launch(slow)
        XCTAssertEqual(d.start(allowCellular: false), .started)
        XCTAssertTrue(works)
        XCTAssertGreaterThanOrEqual(d.snapshot.doneBytes, manifest.totalBytes - 300_000, "only the update is still to come")
        d.shutdown()   // a kill in the middle
        XCTAssertTrue(works)
        let s = try server()
        let again = launch(s)
        XCTAssertTrue(works)
        waitInstalled(again)
        try assertUpdated()
        XCTAssertEqual(try inode(first), untouched, "a good file is not moved or written again")
        XCTAssertTrue(fm.fileExists(atPath: store.finalDir.appendingPathComponent("tf-resident-q8.bin").path))
        XCTAssertEqual(Set((slow.entries() + s.entries()).map(\.path)).subtracting([shard, head]), [])
    }

    func testCancelOfAnUpdateKeepsTheModel() throws {
        try installOldModel()
        let d = launch(try server(["--rate", "100000"]))
        XCTAssertEqual(d.start(allowCellular: false), .started)
        d.cancel()
        XCTAssertEqual(d.snapshot.phase, .idle)
        XCTAssertTrue(works)
        XCTAssertFalse(store.partialExists)
    }

    func testDeletingTheModelEndsItsUpdate() throws {
        try installOldModel()
        let d = launch(try server(["--rate", "100000"]))
        XCTAssertEqual(d.start(allowCellular: false), .started)
        try d.deleteInstalled()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(d.snapshot.phase, .idle)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: documents.path), [], "nothing is left, and nothing is fetched again")
    }

    /// The files are swapped in one at a time. Stopped after any of them, the model runs and the next launch ends the
    /// swap without the network.
    func testAKillAtAnyPointOfTheSwap() throws {
        for moved in 0...3 {
            try installOldModel()
            try store.preparePartial()
            try store.writeState(DownloadState(revision: manifest.revision, allowCellular: false, paused: false))
            for path in [shard, head] { try put(path, in: store.partialDir) }
            try store.beginMerge()
            for path in [shard, head].prefix(moved) { try store.moveIn(number(path)) }
            if moved == 3 { try store.finishMerge(removePartial: false) }
            XCTAssertTrue(works, "after \(moved) files")
            waitInstalled(launch())
            try assertUpdated()
            try fm.removeItem(at: store.finalDir)
        }
    }

    func testAKillJustBeforeTheFolderTakesItsNameLosesNothing() throws {
        for withState in [true, false] {   // false: an older app version removed the state first
            for f in manifest.files { try put(f.path, in: store.partialDir) }
            try store.preparePartial()
            if withState { try store.writeState(DownloadState(revision: manifest.revision, allowCellular: false, paused: false)) }
            let d = launch()
            if withState {
                waitInstalled(d)
            } else {
                XCTAssertTrue(works)
                XCTAssertEqual(d.start(allowCellular: false), .alreadyInstalled)
            }
            for f in manifest.files { XCTAssertEqual(ModelStore.size(of: store.finalDir.appendingPathComponent(f.path)), f.size) }
            XCTAssertEqual(ModelStore.size(of: store.finalDir.appendingPathComponent("tokenizer.json")), 5000)
            XCTAssertTrue(store.finalComplete)
            XCTAssertFalse(store.partialExists)
            try fm.removeItem(at: store.finalDir)
        }
    }

    // MARK: What the version with the bug left behind

    /// It moved the good files into .partial, removed the folder, then said there was no space and wrote no state.
    /// The next launch deleted them.
    func testGoodFilesWithoutAStateAreKeptAndOnlyTheRestIsFetched() throws {
        for f in manifest.files where f.repo == nil { try put(f.path, in: store.partialDir) }
        try store.preparePartial()
        let s = try server()
        let d = launch(s)
        XCTAssertEqual(d.snapshot.phase, .idle)
        XCTAssertEqual(d.start(allowCellular: false), .started)
        waitInstalled(d)
        try assertUpdated()
        XCTAssertEqual(Set(s.entries().map(\.path)), [shard, head])
    }

    /// It was closed while it hashed the old shard: the files before it are in .partial, the rest still in the folder.
    func testAFolderLeftInTwoPartsIsPutTogether() throws {
        try installOldModel()
        try store.preparePartial()
        for path in ["config.json", "model-00001-of-00011.safetensors"] {
            try fm.moveItem(at: store.finalDir.appendingPathComponent(path), to: store.partialDir.appendingPathComponent(path))
        }
        XCTAssertFalse(works)
        XCTAssertEqual(launch(free: 0).snapshot.phase, .idle)
        XCTAssertTrue(works, "the model runs again, with no space and no network")
        XCTAssertFalse(store.partialExists)
    }

    /// The state is there but cannot be read (a launch before the first unlock): nothing is thrown away.
    func testAStateThatCannotBeReadDeletesNothing() throws {
        try store.preparePartial()
        try Data("?".utf8).write(to: store.stateURL)
        try put("config.json", in: store.partialDir)
        try put(shard + ModelStore.partSuffix, in: store.partialDir, Data(contentsOf: source.appendingPathComponent(shard)).prefix(100_000))
        let s = try server()
        let d = launch(s)
        XCTAssertEqual(d.snapshot.phase, .idle)
        XCTAssertEqual(store.partSize(number(shard)), 100_000)
        XCTAssertEqual(d.start(allowCellular: false), .started)
        waitInstalled(d)
        try assertUpdated()
        XCTAssertFalse(s.entries().contains { $0.path == "config.json" })
    }

    func testAnEmptyPartialFolderIsRemovedAndMakesNoModelFolder() throws {
        try store.preparePartial()
        XCTAssertEqual(launch().snapshot.phase, .idle)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: documents.path), [])
    }

    // MARK: Incomplete and copied folders

    /// One file is missing: only its size has to be free.
    func testCompletingAModelAsksForTheMissingFileOnly() throws {
        for f in manifest.files where f.path != "tok/tokenizer.json" { try put(f.path, in: store.finalDir) }
        try store.vouch(for: [number(shard), number(head)])
        let needed: Int64 = 5000 + 5000 + 1000   // the file, its copy and the margin
        let s = try server()
        let d = launch(s, free: needed)
        XCTAssertEqual(d.spaceDecision(), .fits(needed: needed, free: needed))
        XCTAssertEqual(d.sharedBytes(), manifest.totalBytes - 5000)
        XCTAssertEqual(d.start(allowCellular: false), .started)
        waitInstalled(d)
        try assertUpdated()
        XCTAssertEqual(s.entries().map(\.path), ["tok/tokenizer.json"])
    }

    /// Cancel leaves the files that were there before the download; they can be deleted on their own.
    func testLeftoversOfAnIncompleteModelCanBeDeleted() throws {
        try put(shard, in: store.finalDir)
        let d = launch(try server(["--rate", "100000"]))
        XCTAssertEqual(d.start(allowCellular: false), .started)
        d.cancel()
        XCTAssertGreaterThanOrEqual(ModelStorage.folderBytes(store.finalDir), 200_000)
        try d.deleteInstalled()
        XCTAssertEqual(d.snapshot.phase, .idle)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: documents.path), [])
    }

    /// Weights of another version that no file of this one replaces go once the model is complete.
    func testLeftoverWeightsGoWhenTheModelIsComplete() throws {
        try installOldModel()
        try put("model-old.safetensors", in: store.finalDir, Data("old".utf8))
        let d = launch(try server())
        XCTAssertEqual(d.start(allowCellular: false), .started)
        waitInstalled(d)
        try assertUpdated()
        XCTAssertFalse(fm.fileExists(atPath: store.finalDir.appendingPathComponent("model-old.safetensors").path))
    }

    /// The current model copied by cable, without a receipt: it is hashed once and used, whatever space is left.
    func testACableCopyOfTheCurrentModelNeedsNoDownload() throws {
        for f in manifest.files { try put(f.path, in: store.finalDir) }
        XCTAssertFalse(store.finalComplete)
        let d = launch(free: 0)
        XCTAssertEqual(d.start(allowCellular: false), .alreadyInstalled)
        XCTAssertEqual(d.snapshot.phase, .installed)
        XCTAssertEqual(ModelStore.size(of: store.finalDir.appendingPathComponent("tokenizer.json")), 5000, "the copy is made")
        XCTAssertEqual(launch().snapshot.phase, .installed)
    }
}
