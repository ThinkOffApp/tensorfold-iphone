import XCTest
@testable import ModelDownloadCore

/// The downloader against scripts/dev_range_server.py on 127.0.0.1, with a made-up model: a few small files,
/// an empty one, and one of 200 MB of random bytes. The manifest is written by scripts/make_manifest.py, so that
/// script is tested here too. Nothing leaves this machine.
///
/// Set TF_TEST_SCRATCH to choose where the files go, TF_TEST_PYTHON for another interpreter.
final class DownloadTests: XCTestCase {
    static let revision = "0123456789abcdef0123456789abcdef01234567"
    static let bigName = "weights/big-00001.bin"
    static let bigSize: Int64 = 200 * 1024 * 1024 + 12_345
    static let segment: Int64 = 16 << 20

    static var root: URL!
    static var source: URL!
    static var manifest: ModelManifest!
    static var repo: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
    static var python: String { ProcessInfo.processInfo.environment["TF_TEST_PYTHON"] ?? "/opt/homebrew/bin/python3.13" }

    override class func setUp() {
        super.setUp()
        do {
            let base = ProcessInfo.processInfo.environment["TF_TEST_SCRATCH"].map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.temporaryDirectory
            root = base.appendingPathComponent("download-tests-" + UUID().uuidString.prefix(8))
            source = root.appendingPathComponent("source")
            let fm = FileManager.default
            try fm.createDirectory(at: source.appendingPathComponent("weights"), withIntermediateDirectories: true)
            try fm.createDirectory(at: source.appendingPathComponent("tokenizer-compat"), withIntermediateDirectories: true)
            try Data(#"{"model_type":"demo","architectures":["Demo"]}"#.utf8).write(to: source.appendingPathComponent("config.json"))
            try random(1_048_576 + 17).write(to: source.appendingPathComponent("tokenizer-compat/tokenizer.json"))
            try random(5 * 1_048_576 + 1).write(to: source.appendingPathComponent("weights/medium.bin"))
            try Data().write(to: source.appendingPathComponent("empty.txt"))
            try Data("print('not part of the model')".utf8).write(to: source.appendingPathComponent("tool.py"))
            // Like the real Qwen folder: the name the engine opens is a link to a file in a subfolder.
            try fm.createSymbolicLink(atPath: source.appendingPathComponent("tokenizer.json").path,
                                      withDestinationPath: "tokenizer-compat/tokenizer.json")
            fm.createFile(atPath: source.appendingPathComponent(bigName).path, contents: nil)
            let out = try FileHandle(forWritingTo: source.appendingPathComponent(bigName))
            var left = Int(bigSize)
            while left > 0 {
                let n = min(left, 8 << 20)
                try out.write(contentsOf: random(n))
                left -= n
            }
            try out.close()

            let manifestURL = root.appendingPathComponent("demo.manifest.json")
            let made = try run(python, ["-I", repo.appendingPathComponent("scripts/make_manifest.py").path,
                                        "--model-dir", source.path, "--out", manifestURL.path,
                                        "--family", "demo", "--name", "Demo model", "--folder", "Demo-Model",
                                        "--repo", "test-owner/test-model", "--revision", revision,
                                        "--license-name", "Apache License 2.0", "--license-url", "https://www.apache.org/licenses/LICENSE-2.0",
                                        "--attribution", "Random bytes made for a test.",
                                        "--include", "*.json", "--include", "*.txt", "--include", "weights/*", "--include", "tokenizer-compat/*"])
            guard made.status == 0 else { fatalError("make_manifest failed: \(made.output)") }
            manifest = try ModelManifest.load(from: manifestURL)
        } catch {
            fatalError("could not build the test model: \(error)")
        }
    }

    override class func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    static func random(_ count: Int) -> Data {
        var data = Data(count: count)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, count) }
        return data
    }

    static func run(_ tool: String, _ args: [String]) throws -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    // MARK: Helpers

    /// One run of the test server. Stopped in tearDown whatever happens.
    final class Server {
        let process = Process()
        let port: Int
        let logURL: URL

        init(root: URL, log: URL, _ flags: [String] = [], port: Int = 0) throws {
            logURL = log
            process.executableURL = URL(fileURLWithPath: DownloadTests.python)
            process.arguments = ["-I", DownloadTests.repo.appendingPathComponent("scripts/dev_range_server.py").path,
                                 "--root", root.path, "--log", log.path, "--port", String(port), "--die-with-parent",
                                 "--revision", DownloadTests.revision] + flags
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            var line = ""
            while !line.hasSuffix("\n") {
                let data = pipe.fileHandleForReading.availableData
                if data.isEmpty { break }
                line += String(decoding: data, as: UTF8.self)
            }
            guard let n = Int(line.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst(5)) else {
                process.terminate()
                throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "server did not start: \(line)"])
            }
            self.port = n
        }

        var base: URL { URL(string: "http://127.0.0.1:\(port)")! }

        func stop() {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }

        struct Entry {
            let path: String?
            let range: String?
            let status: Int
            let first: Int64
            let sent: Int64
            let length: Int64
        }

        func entries() -> [Entry] {
            guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return [] }
            return text.split(separator: "\n").compactMap { line in
                guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
                return Entry(path: o["path"] as? String, range: o["range"] as? String, status: o["status"] as? Int ?? 0,
                             first: (o["first"] as? NSNumber)?.int64Value ?? 0, sent: (o["sent"] as? NSNumber)?.int64Value ?? 0,
                             length: (o["length"] as? NSNumber)?.int64Value ?? 0)
            }
        }
    }

    var servers: [Server] = []
    var downloaders: [ModelDownloader] = []
    var dir: URL!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        dir = Self.root.appendingPathComponent(name.filter { $0.isLetter || $0.isNumber })
        try? FileManager.default.removeItem(at: dir)
        try! FileManager.default.createDirectory(at: dir.appendingPathComponent("Documents"), withIntermediateDirectories: true)
    }

    override func tearDown() {
        downloaders.forEach { $0.shutdown() }
        servers.forEach { $0.stop() }
        XCTAssertTrue(servers.allSatisfy { !$0.process.isRunning }, "every test server is stopped")
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    var documents: URL { dir.appendingPathComponent("Documents") }

    func server(_ flags: [String] = [], log: String = "server.log", port: Int = 0) throws -> Server {
        let s = try Server(root: Self.source, log: dir.appendingPathComponent(log), flags, port: port)
        servers.append(s)
        return s
    }

    func downloader(_ server: Server, manifest: ModelManifest? = nil, _ change: (inout ModelDownloader.Options) -> Void = { _ in }) -> ModelDownloader {
        var options = ModelDownloader.Options()
        options.baseURL = server.base
        options.segmentBytes = Self.segment
        options.connections = 2
        options.tasksInFlight = 3
        options.marginBytes = 1 << 20
        options.retryDelay = { _ in 0 }
        options.callbackQueue = DispatchQueue(label: "test.callbacks")
        change(&options)
        let d = ModelDownloader(manifest: manifest ?? Self.manifest, documents: documents, options: options)
        downloaders.append(d)
        return d
    }

    func wait(_ what: String, timeout: TimeInterval = 120, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end {
                XCTFail("timed out waiting for: \(what)", file: file, line: line)
                return
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    /// The finished folder holds exactly the manifest's files, each with the right hash, plus the copies.
    func assertInstalled(_ m: ModelManifest? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        let m = m ?? Self.manifest!
        let store = ModelStore(manifest: m, documents: documents)
        XCTAssertTrue(store.finalExists, "the folder has its real name", file: file, line: line)
        XCTAssertFalse(store.partialExists, "no .partial folder is left", file: file, line: line)
        for f in m.files {
            let url = store.finalDir.appendingPathComponent(f.path)
            XCTAssertEqual(ModelStore.size(of: url), f.size, f.path, file: file, line: line)
            XCTAssertEqual(try FileHasher.sha256Hex(of: url), f.sha256, f.path, file: file, line: line)
        }
        for c in m.copyList {
            XCTAssertEqual(try Data(contentsOf: store.finalDir.appendingPathComponent(c.path)),
                           try Data(contentsOf: store.finalDir.appendingPathComponent(c.from)), c.path, file: file, line: line)
        }
        let present = try FileManager.default.subpathsOfDirectory(atPath: store.finalDir.path)
            .filter { ModelStore.size(of: store.finalDir.appendingPathComponent($0)) != nil }.sorted()
        XCTAssertEqual(present, (m.files.map(\.path) + m.copyList.map(\.path) + [".tf-model.json"]).sorted(), file: file, line: line)
        XCTAssertTrue(ModelStore.isExcludedFromBackup(store.finalDir), "excluded from backup", file: file, line: line)
    }

    // MARK: The cases asked for

    func testManifestScriptDescribesTheTestModel() {
        let m = Self.manifest!
        XCTAssertEqual(m.files.map(\.path), ["config.json", "empty.txt", "tokenizer-compat/tokenizer.json", Self.bigName, "weights/medium.bin"])
        XCTAssertEqual(m.copyList, [.init(path: "tokenizer.json", from: "tokenizer-compat/tokenizer.json")])
        XCTAssertEqual(m.files.first { $0.path == Self.bigName }?.size, Self.bigSize)
        XCTAssertEqual(m.totalBytes, m.files.reduce(0) { $0 + $1.size })
        XCTAssertTrue(m.isPinned)
    }

    func testCleanDownload() throws {
        let s = try server()
        let d = downloader(s)
        d.restoreAndWait()
        XCTAssertEqual(d.snapshot.phase, .idle)
        XCTAssertEqual(d.start(allowCellular: false), .started)
        // While it runs, the app's model search must not find a folder with the model's name.
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.store.finalDir.path))
        wait("installed") { d.snapshot.phase == .installed }
        try assertInstalled()
        XCTAssertEqual(d.snapshot.doneBytes, Self.manifest.totalBytes)
        XCTAssertEqual(d.snapshot.filesDone, Self.manifest.files.count)
        let log = s.entries()
        XCTAssertTrue(log.allSatisfy { $0.status == 206 }, "every request was a Range request answered with 206")
        XCTAssertTrue(log.allSatisfy { $0.sent <= Self.segment }, "no request is larger than one piece")
        XCTAssertEqual(log.filter { $0.path == Self.bigName }.count, Int((Self.bigSize + Self.segment - 1) / Self.segment))
        XCTAssertEqual(log.reduce(0) { $0 + $1.sent }, Self.manifest.totalBytes, "every byte was sent exactly once")
        XCTAssertFalse(log.contains { $0.path == "tool.py" }, "files outside the manifest are never asked for")
    }

    /// A second model whose big file is the same and whose medium one is not: only what differs is fetched.
    func testFilesAnotherModelHasAreNotDownloadedAgain() throws {
        let first = downloader(try server())
        XCTAssertEqual(first.start(allowCellular: false), .started)
        wait("installed") { first.snapshot.phase == .installed }
        var second = Self.manifest!
        second.family = ModelList.listedQwen4
        second.folder += "-second"
        let donor = ModelStore.Donor(dir: first.store.finalDir, manifest: {
            var m = Self.manifest!
            let i = m.files.firstIndex { $0.path == "weights/medium.bin" }!
            m.files[i].sha256 = String(repeating: "0", count: 64)
            return m
        }())
        // A donor file that went bad is caught by the check and fetched.
        let small = first.store.finalDir.appendingPathComponent("config.json")
        let size = try Data(contentsOf: small).count
        try Data(repeating: 7, count: size).write(to: small)
        let s = try server(log: "second.log")
        let d = downloader(s, manifest: second) { $0.donors = { [donor] } }
        let medium = second.files.first { $0.path == "weights/medium.bin" }!.size
        XCTAssertEqual(d.sharedBytes(), second.totalBytes - medium)
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("second installed") { d.snapshot.phase == .installed }
        try assertInstalled(second)
        let asked = Set(s.entries().map(\.path))
        XCTAssertEqual(asked, ["weights/medium.bin", "config.json"])
        XCTAssertTrue(ModelStore.isListedModel(dir: d.store.finalDir))
        XCTAssertFalse(ModelStore.isListedModel(dir: first.store.finalDir))
        XCTAssertTrue(first.store.finalExists)
    }

    func testKillInTheMiddleOfAFileThenResume() throws {
        let s = try server(["--rate", "30000000"])
        let first = downloader(s)
        first.restoreAndWait()
        XCTAssertEqual(first.start(allowCellular: false), .started)
        let store = first.store
        let big = Self.manifest.files.firstIndex { $0.path == Self.bigName }!
        wait("some of the big file is joined on disk") { store.partSize(big) >= 2 * Self.segment }
        // The kill: the session is torn down and the object forgotten. Only the disk remembers.
        first.shutdown()
        let partAtKill = store.partSize(big)
        XCTAssertGreaterThan(partAtKill, 0)
        XCTAssertLessThan(partAtKill, Self.bigSize, "stopped in the middle of the file")
        XCTAssertFalse(store.finalExists)
        XCTAssertTrue(store.partialExists)
        Thread.sleep(forTimeInterval: 0.3)
        let before = s.entries().count

        let second = downloader(s)
        second.restoreAndWait()
        XCTAssertEqual(second.snapshot.phase, .downloading, "an unfinished download goes on by itself after a relaunch")
        XCTAssertGreaterThanOrEqual(second.snapshot.doneBytes, partAtKill)
        wait("installed after the relaunch") { second.snapshot.phase == .installed }
        try assertInstalled()
        let after = Array(s.entries().dropFirst(before)).filter { $0.path == Self.bigName }
        XCTAssertFalse(after.isEmpty)
        XCTAssertTrue(after.allSatisfy { $0.status == 206 && $0.first >= partAtKill },
                      "after the relaunch only the missing end of the file is asked for (from byte \(partAtKill))")
        XCTAssertLessThanOrEqual(after.reduce(0) { $0 + $1.sent }, Self.bigSize - partAtKill)
    }

    func testCorruptedFileIsCaughtAndFetchedAgain() throws {
        let s = try server(["--corrupt", Self.bigName, "--corrupt", "config.json"])
        let d = downloader(s)
        d.restoreAndWait()
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("installed") { d.snapshot.phase == .installed }
        try assertInstalled()
        let log = s.entries()
        let pieces = Int((Self.bigSize + Self.segment - 1) / Self.segment)
        XCTAssertEqual(log.filter { $0.path == Self.bigName }.count, 2 * pieces, "the damaged file was fetched a second time, whole")
        XCTAssertEqual(log.filter { $0.path == "config.json" }.count, 2)
        XCTAssertEqual(log.filter { $0.path == "weights/medium.bin" }.count, 1, "a good file is fetched once")
    }

    func testAFileThatStaysCorruptStopsTheDownloadAndNeverGetsAName() throws {
        let s = try server(["--corrupt", "weights/medium.bin:99"])
        let d = downloader(s)
        d.restoreAndWait()
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("failed") { if case .failed = d.snapshot.phase { return true } else { return false } }
        guard case .failed(let why) = d.snapshot.phase else { return XCTFail() }
        XCTAssertTrue(why.contains("weights/medium.bin"), why)
        XCTAssertFalse(d.store.finalExists, "a model with a bad file is never visible")
        XCTAssertEqual(s.entries().filter { $0.path == "weights/medium.bin" }.count, 3, "three tries, then it stops")
    }

    func testServerThatIgnoresRangeStillEndsCorrect() throws {
        let s = try server(["--ignore-range"])
        let d = downloader(s)
        d.restoreAndWait()
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("installed") { d.snapshot.phase == .installed }
        try assertInstalled()
        let log = s.entries()
        XCTAssertTrue(log.allSatisfy { $0.status == 200 }, "the server never sent a partial answer")
        XCTAssertGreaterThanOrEqual(log.filter { $0.path == Self.bigName && $0.sent == Self.bigSize }.count, 1)
    }

    func testResumeAgainstAServerThatIgnoresRange() throws {
        // First half from a server with Range, then the same model from one without: the joined part is replaced
        // by the whole file, not appended to.
        let good = try server(["--rate", "30000000"])
        let first = downloader(good)
        first.restoreAndWait()
        XCTAssertEqual(first.start(allowCellular: false), .started)
        let big = Self.manifest.files.firstIndex { $0.path == Self.bigName }!
        wait("part of the big file") { first.store.partSize(big) >= 2 * Self.segment }
        first.shutdown()
        good.stop()
        let plain = try server(["--ignore-range"], log: "plain.log")
        let second = downloader(plain)
        second.restoreAndWait()
        wait("installed") { second.snapshot.phase == .installed }
        try assertInstalled()
    }

    func testNotEnoughSpaceRefusesBeforeStarting() throws {
        let s = try server()
        let free: Int64 = 50 << 20
        let d = downloader(s) { $0.freeBytes = { _ in free } }
        d.restoreAndWait()
        let needed = Self.manifest.bytesOnDisk + (1 << 20)
        XCTAssertEqual(d.spaceDecision(), .tooSmall(needed: needed, free: free))
        XCTAssertEqual(d.start(allowCellular: false), .notEnoughSpace(needed: needed, free: free))
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(d.snapshot.phase, .idle)
        XCTAssertEqual(s.entries().count, 0, "nothing was asked from the server")
        XCTAssertFalse(d.store.partialExists, "nothing was written")
        XCTAssertFalse(d.store.finalExists)
        // With room it starts.
        let roomy = downloader(s) { $0.freeBytes = { _ in needed } }
        roomy.restoreAndWait()
        XCTAssertEqual(roomy.spaceDecision(), .fits(needed: needed, free: needed))
        XCTAssertEqual(roomy.start(allowCellular: false), .started)
        wait("installed") { roomy.snapshot.phase == .installed }
    }

    func testFinishedModelIsNotDownloadedAgain() throws {
        let s = try server()
        let d = downloader(s)
        d.restoreAndWait()
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("installed") { d.snapshot.phase == .installed }
        let requests = s.entries().count
        XCTAssertEqual(d.start(allowCellular: false), .alreadyInstalled)
        // A new launch finds the folder and asks for nothing.
        let again = downloader(s)
        again.restoreAndWait()
        XCTAssertEqual(again.snapshot.phase, .installed)
        XCTAssertEqual(again.start(allowCellular: false), .alreadyInstalled)
        XCTAssertEqual(again.resume(), .alreadyInstalled)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(s.entries().count, requests, "no request after the model was complete")
        try assertInstalled()
    }

    func testAFolderCopiedByCableIsUsedAsItIs() throws {
        // The copy-by-cable path: a complete folder with the model's name is already in Documents.
        let s = try server()
        let first = downloader(s)
        first.restoreAndWait()
        XCTAssertEqual(first.start(allowCellular: false), .started)
        wait("installed") { first.snapshot.phase == .installed }
        let requests = s.entries().count
        let d = downloader(s)
        d.restoreAndWait()
        XCTAssertEqual(d.snapshot.phase, .installed)
        XCTAssertEqual(d.start(allowCellular: false), .alreadyInstalled)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(s.entries().count, requests, "nothing is asked for")
    }

    func testAnIncompleteFolderIsNotInstalledAndDownloadCompletesIt() throws {
        // An empty model folder (or one with config.json only) is not a model, and Download is not refused.
        let s = try server()
        let folder = documents.appendingPathComponent(Self.manifest.folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("config.json"))
        let d = downloader(s)
        d.restoreAndWait()
        XCTAssertEqual(d.snapshot.phase, .idle)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("config.json")), Data("{}".utf8),
                       "the folder is not touched before Download")
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("installed") { d.snapshot.phase == .installed }
        try assertInstalled()
    }

    func testACutShortFileIsFetchedAgainAndTheGoodOnesAreKept() throws {
        let s = try server()
        let first = downloader(s)
        first.restoreAndWait()
        XCTAssertEqual(first.start(allowCellular: false), .started)
        wait("installed") { first.snapshot.phase == .installed }
        let store = ModelStore(manifest: Self.manifest, documents: documents)
        let biggest = Self.manifest.files.max { $0.size < $1.size }!
        let cut = store.finalDir.appendingPathComponent(biggest.path)
        let h = try FileHandle(forWritingTo: cut)
        try h.truncate(atOffset: UInt64(biggest.size / 2))
        try h.close()
        XCTAssertFalse(store.finalComplete)
        let before = s.entries().count
        let d = downloader(s)
        d.restoreAndWait()
        XCTAssertNotEqual(d.snapshot.phase, .installed)
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("installed") { d.snapshot.phase == .installed }
        try assertInstalled()
        let asked = Set(s.entries().dropFirst(before).map { $0.path })
        XCTAssertEqual(asked.count, 1, "only the cut file is asked for again: \(asked)")
    }

    // MARK: Pause, cancel, delete

    func testPauseAndResume() throws {
        let s = try server(["--rate", "30000000"])
        let d = downloader(s)
        d.restoreAndWait()
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("some progress") { d.snapshot.doneBytes > 3 * Self.segment }
        d.pause()
        wait("paused") { d.snapshot.phase == .paused }
        Thread.sleep(forTimeInterval: 0.5)
        let requests = s.entries().count
        let bytes = d.store.bytesPresent().total
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertEqual(s.entries().count, requests, "nothing is asked for while paused")
        XCTAssertEqual(d.store.bytesPresent().total, bytes, "nothing arrives while paused")
        XCTAssertEqual(d.store.readState()?.paused, true)
        // A relaunch while paused stays paused.
        let relaunched = downloader(s)
        relaunched.restoreAndWait()
        XCTAssertEqual(relaunched.snapshot.phase, .paused)
        XCTAssertGreaterThan(relaunched.snapshot.doneBytes, 0)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(s.entries().count, requests)
        relaunched.shutdown()
        XCTAssertEqual(d.resume(), .started)
        wait("installed") { d.snapshot.phase == .installed }
        try assertInstalled()
    }

    func testCancelDeletesWhatWasDownloadedAndDeleteRemovesTheModel() throws {
        let s = try server(["--rate", "30000000"])
        let d = downloader(s)
        d.restoreAndWait()
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("some progress") { d.snapshot.doneBytes > 2 * Self.segment }
        d.cancel()
        XCTAssertEqual(d.snapshot.phase, .idle)
        XCTAssertFalse(d.store.partialExists)
        XCTAssertFalse(d.store.finalExists)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(d.store.partialExists, "a late answer does not bring the folder back")
        // Start again from nothing, finish, then delete the model.
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("installed") { d.snapshot.phase == .installed }
        try assertInstalled()
        try d.deleteInstalled()
        XCTAssertEqual(d.snapshot.phase, .idle)
        XCTAssertFalse(d.store.finalExists)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: documents.path), [])
    }

    // MARK: Network trouble

    func testRedirectToAnotherPathKeepsTheRange() throws {
        let s = try server(["--redirect"])
        let d = downloader(s)
        d.restoreAndWait()
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("installed") { d.snapshot.phase == .installed }
        try assertInstalled()
        let served = s.entries().filter { $0.status != 302 }
        XCTAssertTrue(served.allSatisfy { $0.status == 206 && $0.range != nil }, "the Range header survives the redirect")
        XCTAssertEqual(served.reduce(0) { $0 + $1.sent }, Self.manifest.totalBytes)
    }

    func testServerErrorsAreTriedAgain() throws {
        let s = try server(["--fail", "weights/medium.bin:503:2", "--fail", "config.json:429:1"])
        let d = downloader(s)
        d.restoreAndWait()
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("installed") { d.snapshot.phase == .installed }
        try assertInstalled()
        XCTAssertEqual(s.entries().filter { $0.path == "weights/medium.bin" }.map(\.status), [503, 503, 206])
    }

    func testAMissingFileStopsWithAPlainMessageAndStaysStoppedAfterRelaunch() throws {
        var m = Self.manifest!
        m.files.append(.init(path: "weights/not-on-server.bin", size: 10, sha256: String(repeating: "0", count: 64)))
        m.totalBytes += 10
        let s = try server()
        let d = downloader(s, manifest: m)
        d.restoreAndWait()
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("failed") { if case .failed = d.snapshot.phase { return true } else { return false } }
        XCTAssertEqual(d.snapshot.phase, .failed("The download stopped: the file was not found on the server."))
        XCTAssertFalse(d.store.finalExists)
        d.shutdown()
        let relaunched = downloader(s, manifest: m)
        relaunched.restoreAndWait()
        XCTAssertEqual(relaunched.snapshot.phase, .failed("The download stopped: the file was not found on the server."))
    }

    /// A piece name whose offset + length would overflow (GitHub iPhone #10) is dropped, not trapped on.
    func testACraftedPieceNameIsDroppedWithoutACrash() throws {
        let store = ModelStore(manifest: Self.manifest, documents: documents)
        try store.preparePartial()
        try FileManager.default.createDirectory(at: store.segmentsDir, withIntermediateDirectories: true)
        let bad = store.segmentsDir.appendingPathComponent("0_9223372036854775807_5.seg")
        try Data("12345".utf8).write(to: bad)
        XCTAssertTrue(store.segmentsOnDisk().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bad.path))
    }

    /// A download that stops on one file lets the pieces already coming in finish and keeps them. Before 0.4.5 every
    /// request in flight was cancelled, and with all pieces handed over at once that threw away many GB.
    func testAFailureLetsThePiecesInFlightFinishAndKeepsThem() throws {
        var m = Self.manifest!
        let big = m.files.first { $0.path == Self.bigName }!
        m.files = [.init(path: "weights/not-on-server.bin", size: 10, sha256: String(repeating: "0", count: 64)), big]
        m.totalBytes = 10 + big.size
        let s = try server(["--rate", "30000000"])
        let d = downloader(s, manifest: m)
        d.restoreAndWait()
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("failed") { if case .failed = d.snapshot.phase { return true } else { return false } }
        // The two pieces of the big file asked for next to the missing file run on to the end.
        wait("pieces finished", timeout: 30) {
            let pieces = s.entries().filter { $0.path == Self.bigName && $0.status == 206 }
            return pieces.count == 2 && pieces.allSatisfy { $0.sent == $0.length && $0.length == Self.segment }
        }
        wait("pieces kept") { d.store.bytesPresent().total == 2 * Self.segment }
        XCTAssertEqual(d.snapshot.phase, .failed("The download stopped: the file was not found on the server."))
    }

    /// While the app is open only `tasksInFlight` requests are out; in the background `backgroundTasksInFlight`.
    func testTheBackgroundHandsOverMorePieces() throws {
        var m = Self.manifest!
        m.files = [m.files.first { $0.path == Self.bigName }!]
        m.totalBytes = m.files[0].size
        let s = try server(["--rate", "2000000"])
        let d = downloader(s, manifest: m) { $0.tasksInFlight = 2; $0.backgroundTasksInFlight = 5 }
        d.restoreAndWait()
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("first requests") { s.entries().isEmpty == false || d.snapshot.doneBytes > 0 }
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(d.inFlightCount, 2)
        let handedOver = expectation(description: "handed over")
        d.setInBackground(true) { handedOver.fulfill() }
        wait(for: [handedOver], timeout: 10)
        XCTAssertEqual(d.inFlightCount, 5)
        d.setInBackground(false)
        d.pause()
    }

    func testServerGoneThenBackOnResume() throws {
        let first = try server(["--rate", "30000000"])
        let port = first.port
        let d = downloader(first)
        d.restoreAndWait()
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("some progress") { d.snapshot.doneBytes > 3 * Self.segment }
        first.stop()
        wait("failed") { if case .failed = d.snapshot.phase { return true } else { return false } }
        let kept = d.store.bytesPresent().total
        XCTAssertGreaterThan(kept, 0, "what arrived before the server went away is kept")
        _ = try server(log: "second.log", port: port)
        XCTAssertEqual(d.resume(), .started)
        wait("installed") { d.snapshot.phase == .installed }
        try assertInstalled()
    }

    func testAManifestWithoutAFixedRevisionIsNeverDownloaded() throws {
        var m = Self.manifest!
        m.revision = "UNPINNED-fill-in-the-40-character-commit-hash"
        let s = try server()
        let d = downloader(s, manifest: m)
        d.restoreAndWait()
        XCTAssertEqual(d.start(allowCellular: false), .notPinned)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(s.entries().count, 0)
        XCTAssertFalse(d.store.partialExists)
    }

    func testLeftoversOfAnotherRevisionAreNotMixedIn() throws {
        let s = try server(["--rate", "30000000"])
        let d = downloader(s)
        d.restoreAndWait()
        XCTAssertEqual(d.start(allowCellular: false), .started)
        wait("some progress") { d.snapshot.doneBytes > 2 * Self.segment }
        d.shutdown()
        var newer = Self.manifest!
        newer.revision = String(repeating: "f", count: 40)
        let other = downloader(s, manifest: newer)
        other.restoreAndWait()
        XCTAssertEqual(other.snapshot.phase, .idle)
        XCTAssertFalse(other.store.partialExists, "a partial folder of another revision is thrown away")
    }

    // MARK: A real kill

    /// The same downloader as a separate process (Tools/tfdl), stopped with SIGKILL in the middle of the big file
    /// and started again.
    func testProcessKilledWithSIGKILLThenRunAgain() throws {
        let tool = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("tfdl")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: tool.path), "tfdl was not built")
        let s = try server(["--rate", "30000000"])
        let manifestURL = Self.root.appendingPathComponent("demo.manifest.json")
        let args = ["--manifest", manifestURL.path, "--dest", documents.path, "--base-url", s.base.absoluteString, "--segment-mb", "16"]
        let p = Process()
        p.executableURL = tool
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let store = ModelStore(manifest: Self.manifest, documents: documents)
        let big = Self.manifest.files.firstIndex { $0.path == Self.bigName }!
        wait("some of the big file is joined on disk") { store.partSize(big) >= 2 * Self.segment || !p.isRunning }
        XCTAssertTrue(p.isRunning, "the tool was still downloading")
        kill(p.processIdentifier, SIGKILL)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationReason, .uncaughtSignal)
        let partAtKill = store.partSize(big)
        XCTAssertGreaterThan(partAtKill, 0)
        XCTAssertLessThan(partAtKill, Self.bigSize)
        XCTAssertFalse(store.finalExists)
        Thread.sleep(forTimeInterval: 0.3)
        let before = s.entries().count

        let again = try Self.run(tool.path, args)
        XCTAssertEqual(again.status, 0, again.output)
        try assertInstalled()
        let after = Array(s.entries().dropFirst(before)).filter { $0.path == Self.bigName }
        XCTAssertTrue(after.allSatisfy { $0.first >= partAtKill }, "the second run asked only for the missing end")
        // A third run finds the model and asks for nothing.
        let requests = s.entries().count
        let third = try Self.run(tool.path, args)
        XCTAssertEqual(third.status, 0, third.output)
        XCTAssertTrue(third.output.contains("nothing downloaded"), third.output)
        XCTAssertEqual(s.entries().count, requests)
    }

    func testToolRefusesWhenThereIsNoSpace() throws {
        let tool = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("tfdl")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: tool.path), "tfdl was not built")
        let s = try server()
        let out = try Self.run(tool.path, ["--manifest", Self.root.appendingPathComponent("demo.manifest.json").path, "--dest", documents.path,
                                           "--base-url", s.base.absoluteString, "--pretend-free-bytes", "1000000"])
        XCTAssertEqual(out.status, 3, out.output)
        XCTAssertEqual(s.entries().count, 0)
    }
}
