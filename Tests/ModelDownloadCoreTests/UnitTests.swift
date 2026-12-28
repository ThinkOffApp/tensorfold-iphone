import XCTest
@testable import ModelDownloadCore

/// The parts that need no server: manifest, resume arithmetic, answers, space, the partial folder.
final class UnitTests: XCTestCase {
    static let hexA = String(repeating: "a", count: 64)
    static let revision = String(repeating: "1", count: 40)

    static func manifestJSON(files: String? = nil, total: Int = 30, folder: String = "demo", revision: String = UnitTests.revision,
                             copies: String = "[]", family: String = "demo") -> Data {
        let list = files ?? """
        [{"path":"config.json","size":10,"sha256":"\(hexA)"},{"path":"sub/big.bin","size":20,"sha256":"\(hexA)"}]
        """
        return Data("""
        {"schema":1,"family":"\(family)","name":"Demo","folder":"\(folder)","repo":"owner/name","revision":"\(revision)",
         "license":{"id":"apache-2.0","name":"Apache License 2.0","url":"https://www.apache.org/licenses/LICENSE-2.0"},
         "attribution":["Made by someone."],"totalBytes":\(total),"files":\(list),"copies":\(copies)}
        """.utf8)
    }

    func scratch(_ name: String = #function) throws -> URL {
        let root = ProcessInfo.processInfo.environment["TF_TEST_SCRATCH"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        let dir = root.appendingPathComponent("unit-" + name.filter { $0.isLetter || $0.isNumber } + "-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // MARK: Manifest

    func testManifestParsesAndBuildsURLs() throws {
        let m = try ModelManifest.parse(Self.manifestJSON())
        XCTAssertTrue(m.isPinned)
        XCTAssertEqual(m.files.count, 2)
        XCTAssertEqual(m.url(for: m.files[1], base: URL(string: "https://huggingface.co")!).absoluteString,
                       "https://huggingface.co/owner/name/resolve/\(Self.revision)/sub/big.bin")
        XCTAssertEqual(m.url(for: m.files[0], base: URL(string: "http://127.0.0.1:8123")!).absoluteString,
                       "http://127.0.0.1:8123/owner/name/resolve/\(Self.revision)/config.json")
    }

    func testManifestRejectsWhatCouldLeaveTheFolderOrLie() {
        let bad: [(String, Data)] = [
            ("parent path", Self.manifestJSON(files: #"[{"path":"../x","size":30,"sha256":"\#(Self.hexA)"}]"#)),
            ("absolute path", Self.manifestJSON(files: #"[{"path":"/etc/x","size":30,"sha256":"\#(Self.hexA)"}]"#)),
            ("part suffix", Self.manifestJSON(files: #"[{"path":"x.part","size":30,"sha256":"\#(Self.hexA)"}]"#)),
            ("private name", Self.manifestJSON(files: #"[{"path":".tf-segments/x","size":30,"sha256":"\#(Self.hexA)"}]"#)),
            ("short hash", Self.manifestJSON(files: #"[{"path":"x","size":30,"sha256":"abc"}]"#)),
            ("upper case hash", Self.manifestJSON(files: #"[{"path":"x","size":30,"sha256":"\#(String(repeating: "A", count: 64))"}]"#)),
            ("twice", Self.manifestJSON(files: #"[{"path":"x","size":15,"sha256":"\#(Self.hexA)"},{"path":"x","size":15,"sha256":"\#(Self.hexA)"}]"#)),
            ("sum", Self.manifestJSON(total: 31)),
            ("folder", Self.manifestJSON(folder: "a/b")),
            ("partial folder", Self.manifestJSON(folder: "demo.partial")),
            ("copy of nothing", Self.manifestJSON(copies: #"[{"path":"t.json","from":"missing.json"}]"#)),
            ("copy over a file", Self.manifestJSON(copies: #"[{"path":"config.json","from":"sub/big.bin"}]"#)),
            ("not json", Data("nope".utf8)),
        ]
        for (name, data) in bad {
            XCTAssertThrowsError(try ModelManifest.parse(data), name)
        }
    }

    func testAManifestWithoutAFixedRevisionIsNotPinned() throws {
        XCTAssertFalse(try ModelManifest.parse(Self.manifestJSON(revision: "main")).isPinned)
        XCTAssertFalse(try ModelManifest.parse(Self.manifestJSON(revision: "UNPINNED-fill-in-the-40-character-commit-hash")).isPinned)
    }

    /// The two manifests that ship in the app.
    func testBundledManifests() throws {
        let models = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Models")
        let qwen = try ModelManifest.load(from: models.appendingPathComponent("qwen4.manifest.json"))
        XCTAssertEqual(qwen.family, "qwen4")
        XCTAssertEqual(qwen.folder, "Qwen4-35B-A3B-NVFP4")
        XCTAssertEqual(qwen.repo, "RadixArk/Qwen4-35B-A3B-NVFP4")
        XCTAssertTrue(qwen.isPinned)
        XCTAssertEqual(qwen.files.filter { $0.path.hasSuffix(".safetensors") }.count, 12)
        // The draft-head shards with Qwen's 8 Dec 2026 MTP update and the draft experts come from our repo.
        let sourced = qwen.files.filter { $0.repo != nil }
        XCTAssertEqual(Set(sourced.map(\.path)), ["model-00010-of-00011.safetensors", "model-00011-of-00011.safetensors",
                                                  "mtp_experts_nvfp4.safetensors"])
        XCTAssertTrue(sourced.allSatisfy { $0.repo == "ThinkOff/Qwen4-35B-A3B-NVFP4-MTP-Dec8" })
        XCTAssertEqual(qwen.copyList, [.init(path: "tokenizer.json", from: "tokenizer-compat/tokenizer.json")])
        XCTAssertEqual(qwen.hashCheck?["noMetadata"], 0)
        XCTAssertFalse(qwen.files.contains { $0.path.hasSuffix(".py") || $0.path.hasPrefix("test") })
        for name in ["config.json", "generation_config.json", "tokenizer_config.json", "model.safetensors.index.json",
                     "tokenizer-compat/chat_template.jinja"] {
            XCTAssertTrue(qwen.files.contains { $0.path == name }, name)
        }

        for m in [qwen] {
            XCTAssertEqual(m.license.id, "apache-2.0")
            XCTAssertTrue(m.license.url.hasPrefix("https://"))
            XCTAssertFalse(m.attribution.isEmpty)
            XCTAssertFalse((m.attribution + [m.name, m.license.name]).contains { $0.contains("\u{2014}") }, "no em dashes")
        }
    }

    // MARK: Resume arithmetic

    func testPlannerAsksForWhatIsMissing() {
        func plan(_ size: Int64, _ part: Int64, _ held: [ByteRange], _ step: Int64) -> [ByteRange] {
            SegmentPlanner.missing(fileSize: size, partSize: part, held: held, segmentBytes: step)
        }
        // Nothing yet: the whole file in steps, the last one shorter.
        XCTAssertEqual(plan(250, 0, [], 100), [.init(offset: 0, length: 100), .init(offset: 100, length: 100), .init(offset: 200, length: 50)])
        // Smaller than one step: one request.
        XCTAssertEqual(plan(40, 0, [], 100), [.init(offset: 0, length: 40)])
        // Part of the file is joined: go on from its end, wherever that is.
        XCTAssertEqual(plan(250, 130, [], 100), [.init(offset: 130, length: 100), .init(offset: 230, length: 20)])
        // Complete, or more than complete: nothing.
        XCTAssertEqual(plan(250, 250, [], 100), [])
        XCTAssertEqual(plan(250, 300, [], 100), [])
        XCTAssertEqual(plan(0, 0, [], 100), [])
        // Pieces on disk or in flight are not asked for again; the holes around them are.
        XCTAssertEqual(plan(500, 100, [.init(offset: 200, length: 100), .init(offset: 400, length: 100)], 100),
                       [.init(offset: 100, length: 100), .init(offset: 300, length: 100)])
        // A piece that overlaps the joined part only counts for its tail.
        XCTAssertEqual(plan(300, 150, [.init(offset: 100, length: 100)], 100), [.init(offset: 200, length: 100)])
        // A piece wholly inside the joined part changes nothing.
        XCTAssertEqual(plan(300, 150, [.init(offset: 0, length: 100)], 100), [.init(offset: 150, length: 100), .init(offset: 250, length: 50)])
        // Whole-file mode: one request to the end.
        XCTAssertEqual(plan(250, 0, [], 250), [.init(offset: 0, length: 250)])
        // Every byte is covered exactly once, for many shapes.
        for size in [1, 99, 100, 101, 1000, 1023] as [Int64] {
            for part in [0, 1, 50, 100, 999] as [Int64] where part < size {
                let ranges = plan(size, part, [], 100)
                XCTAssertEqual(ranges.first?.offset, part)
                XCTAssertEqual(ranges.last?.end, size)
                XCTAssertEqual(ranges.reduce(0) { $0 + $1.length }, size - part)
                XCTAssertTrue(zip(ranges, ranges.dropFirst()).allSatisfy { $0.end == $1.offset })
                XCTAssertTrue(ranges.allSatisfy { $0.length > 0 && $0.length <= 100 })
            }
        }
        XCTAssertEqual(ByteRange(offset: 100, length: 50).httpRange, "bytes=100-149")
    }

    func testContentRange() {
        XCTAssertEqual(ContentRange.parse("bytes 0-99/1234"), ContentRange(first: 0, last: 99, total: 1234))
        XCTAssertEqual(ContentRange.parse("bytes 100-199/*"), ContentRange(first: 100, last: 199, total: nil))
        XCTAssertEqual(ContentRange.parse("Bytes 5-5/6"), ContentRange(first: 5, last: 5, total: 6))
        for bad in [nil, "", "bytes", "items 0-1/2", "bytes 5-4/10", "bytes 0-10/10", "bytes a-b/c", "bytes */10"] {
            XCTAssertNil(ContentRange.parse(bad), bad ?? "nil")
        }
    }

    func testWhatAnAnswerMeans() {
        let asked = ByteRange(offset: 100, length: 100)
        func decide(_ status: Int, _ header: String?, _ body: Int64) -> SegmentOutcome {
            SegmentOutcome.decide(status: status, contentRange: header, bodyBytes: body, requested: asked, fileSize: 1000)
        }
        XCTAssertEqual(decide(206, "bytes 100-199/1000", 100), .segment(asked))
        // A shorter piece than asked for is still a piece; the planner asks for the rest.
        XCTAssertEqual(decide(206, "bytes 100-149/1000", 50), .segment(.init(offset: 100, length: 50)))
        // The server ignored the Range header and sent everything.
        XCTAssertEqual(decide(200, nil, 1000), .wholeFile)
        guard case .retry = decide(200, nil, 999) else { return XCTFail("a short whole file must be asked again") }
        guard case .retry = decide(206, "bytes 100-199/1000", 60) else { return XCTFail("a cut-off piece must be asked again") }
        guard case .retry = decide(206, "bytes 0-99/1000", 100) else { return XCTFail("the wrong piece must be asked again") }
        guard case .retry = decide(206, nil, 100) else { return XCTFail("no Content-Range") }
        guard case .retry = decide(503, nil, 0) else { return XCTFail("503 is worth another try") }
        guard case .retry = decide(429, nil, 0) else { return XCTFail("429 is worth another try") }
        guard case .fatal = decide(206, "bytes 100-199/2000", 100) else { return XCTFail("another file size is not our file") }
        guard case .fatal = decide(404, nil, 0) else { return XCTFail("404 will not get better") }
        guard case .fatal = decide(403, nil, 0) else { return XCTFail("403 will not get better") }
    }

    // MARK: Space, speed, words

    func testFreeSpaceDecision() {
        let gb: Int64 = 1_000_000_000
        XCTAssertEqual(SpaceDecision.decide(bytesOnDisk: 44 * gb, alreadyThere: 0, margin: 2 * gb, free: 50 * gb),
                       .fits(needed: 46 * gb, free: 50 * gb))
        XCTAssertEqual(SpaceDecision.decide(bytesOnDisk: 44 * gb, alreadyThere: 0, margin: 2 * gb, free: 45 * gb),
                       .tooSmall(needed: 46 * gb, free: 45 * gb))
        // What is already downloaded does not have to fit a second time.
        XCTAssertEqual(SpaceDecision.decide(bytesOnDisk: 44 * gb, alreadyThere: 40 * gb, margin: 2 * gb, free: 7 * gb),
                       .fits(needed: 6 * gb, free: 7 * gb))
        XCTAssertEqual(SpaceDecision.decide(bytesOnDisk: 44 * gb, alreadyThere: 44 * gb, margin: 2 * gb, free: gb),
                       .tooSmall(needed: 2 * gb, free: gb))
        XCTAssertEqual(SpaceDecision.decide(bytesOnDisk: 44 * gb, alreadyThere: 0, margin: 2 * gb, free: nil), .unknown(needed: 46 * gb))
        XCTAssertFalse(SpaceDecision.tooSmall(needed: 2, free: 1).allowsStart)
        XCTAssertTrue(SpaceDecision.fits(needed: 1, free: 2).allowsStart)
        XCTAssertTrue(SpaceDecision.unknown(needed: 1).allowsStart)
    }

    func testRateAndTimeLeft() {
        var rate = RateEstimator()
        XCTAssertNil(rate.bytesPerSecond)
        rate.add(bytes: 0, at: 100)
        rate.add(bytes: 1_000_000, at: 101)
        XCTAssertNil(rate.bytesPerSecond, "one second is too little to say")
        rate.add(bytes: 10_000_000, at: 110)
        XCTAssertEqual(rate.bytesPerSecond ?? 0, 1_000_000, accuracy: 1)
        XCTAssertEqual(rate.secondsLeft(remaining: 60_000_000) ?? 0, 60, accuracy: 0.01)
        // Old samples fall out of the window.
        rate.add(bytes: 10_000_000, at: 200)
        rate.add(bytes: 10_000_000, at: 210)
        XCTAssertEqual(rate.bytesPerSecond ?? -1, 0, accuracy: 1)
        XCTAssertNil(rate.secondsLeft(remaining: 5), "no speed, no promise")
        // Going backwards (a file was thrown away) starts over.
        rate.add(bytes: 5, at: 211)
        XCTAssertNil(rate.bytesPerSecond)
    }

    func testPlainWords() {
        XCTAssertEqual(PlainFormat.bytes(46_920_402_677), "46.9 GB")
        XCTAssertEqual(PlainFormat.bytes(13_305_274), "13 MB")
        XCTAssertEqual(PlainFormat.bytes(26_083), "26 KB")
        XCTAssertEqual(PlainFormat.bytes(29), "29 bytes")
        XCTAssertEqual(PlainFormat.timeLeft(nil), "Working out the time left")
        XCTAssertEqual(PlainFormat.timeLeft(20), "Less than a minute left")
        XCTAssertEqual(PlainFormat.timeLeft(600), "About 10 min left")
        XCTAssertEqual(PlainFormat.timeLeft(3600 * 2 + 60 * 23), "About 2 h 20 min left")
        XCTAssertEqual(PlainFormat.timeLeft(3600 * 3), "About 3 h left")
    }

    // MARK: Hash and folder

    func testStreamingSha256() throws {
        let dir = try scratch()
        let empty = dir.appendingPathComponent("empty")
        FileManager.default.createFile(atPath: empty.path, contents: nil)
        XCTAssertEqual(try FileHasher.sha256Hex(of: empty), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        let abc = dir.appendingPathComponent("abc")
        try Data("abc".utf8).write(to: abc)
        XCTAssertEqual(try FileHasher.sha256Hex(of: abc), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        // More than one chunk gives the same answer as one chunk.
        let big = dir.appendingPathComponent("big")
        try Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: big)
        XCTAssertEqual(try FileHasher.sha256Hex(of: big, chunkBytes: 4096), try FileHasher.sha256Hex(of: big, chunkBytes: 1 << 20))
        XCTAssertNil(try FileHasher.sha256Hex(of: big, chunkBytes: 4096, shouldStop: { true }), "a stopped check gives no answer")
        XCTAssertThrowsError(try FileHasher.sha256Hex(of: dir.appendingPathComponent("missing")))
    }

    func testPiecesAreJoinedInOrderAndACrashInTheMiddleIsRepaired() throws {
        let dir = try scratch()
        let bytes = Data((0..<1000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })
        let hex = try { () -> String in
            let f = dir.appendingPathComponent("ref")
            try bytes.write(to: f)
            return try FileHasher.sha256Hex(of: f)!
        }()
        let m = try ModelManifest.parse(Self.manifestJSON(files: #"[{"path":"sub/big.bin","size":1000,"sha256":"\#(hex)"}]"#, total: 1000))
        let store = ModelStore(manifest: m, documents: dir)
        try store.preparePartial()
        func drop(_ offset: Int, _ length: Int) throws {
            let tmp = dir.appendingPathComponent("tmp-\(offset)")
            try bytes.subdata(in: offset..<(offset + length)).write(to: tmp)
            try store.keepSegment(from: tmp, index: 0, range: .init(offset: Int64(offset), length: Int64(length)))
        }
        func joinAll() throws {
            while try store.joinNext(0, pieces: store.segmentsOnDisk()[0] ?? []) {}
        }
        // Pieces arrive out of order: only what fits the end is joined.
        try drop(300, 300)
        try joinAll()
        XCTAssertEqual(store.partSize(0), 0)
        XCTAssertEqual(store.bytesPresent().total, 300)
        try drop(0, 300)
        try joinAll()
        XCTAssertEqual(store.partSize(0), 600)
        XCTAssertEqual(store.segmentsOnDisk()[0] ?? [], [])
        // A crash while a piece was being appended: the part file ends inside the piece, the piece is still there.
        try drop(600, 400)
        let handle = try FileHandle(forWritingTo: store.partURL(0))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0xEE, count: 150))
        try handle.close()
        XCTAssertEqual(store.partSize(0), 750)
        XCTAssertEqual(store.bytesPresent().total, 1000)
        try joinAll()
        XCTAssertEqual(store.partSize(0), 1000)
        XCTAssertEqual(try Data(contentsOf: store.partURL(0)), bytes)
        // A piece that is already joined (a request that was made twice) is dropped.
        try drop(0, 300)
        try joinAll()
        XCTAssertEqual(store.partSize(0), 1000)
        XCTAssertEqual(store.segmentsOnDisk()[0] ?? [], [])
        // A piece cut off while it was written does not have the size its name says: it is not used.
        let cut = store.segmentURL(0, .init(offset: 0, length: 500))
        try bytes.prefix(100).write(to: cut)
        XCTAssertEqual(store.segmentsOnDisk()[0] ?? [], [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: cut.path))
    }

    func testTheFolderGetsItsNameOnlyWhenEveryFileIsVerified() throws {
        let dir = try scratch()
        let a = Data("{\"a\":1}".utf8), b = Data(repeating: 7, count: 20)
        func hex(_ d: Data) throws -> String {
            let f = dir.appendingPathComponent("h")
            try d.write(to: f)
            return try FileHasher.sha256Hex(of: f)!
        }
        let files = #"[{"path":"config.json","size":\#(a.count),"sha256":"\#(try hex(a))"},{"path":"sub/big.bin","size":20,"sha256":"\#(try hex(b))"}]"#
        let m = try ModelManifest.parse(Self.manifestJSON(files: files, total: a.count + 20,
                                                           copies: #"[{"path":"alias.json","from":"config.json"}]"#))
        XCTAssertEqual(m.bytesOnDisk, Int64(a.count * 2 + 20))
        let store = ModelStore(manifest: m, documents: dir)
        try store.preparePartial()
        try store.writeState(DownloadState(revision: m.revision, allowCellular: false, paused: false))
        XCTAssertTrue(ModelStore.isExcludedFromBackup(store.partialDir))
        try a.write(to: store.partURL(0))
        try store.markVerified(0)
        XCTAssertThrowsError(try store.promote(), "one file is still missing")
        XCTAssertFalse(store.finalExists)
        XCTAssertTrue(store.partialExists)
        try FileManager.default.createDirectory(at: store.partURL(1).deletingLastPathComponent(), withIntermediateDirectories: true)
        try b.write(to: store.partURL(1))
        XCTAssertThrowsError(try store.promote(), "a .part file is not a verified file")
        try store.markVerified(1)
        try store.promote()
        XCTAssertTrue(store.finalExists)
        XCTAssertFalse(store.partialExists)
        XCTAssertTrue(ModelStore.isExcludedFromBackup(store.finalDir), "the model must stay out of iCloud and computer backups")
        XCTAssertEqual(try Data(contentsOf: store.finalDir.appendingPathComponent("config.json")), a)
        XCTAssertEqual(try Data(contentsOf: store.finalDir.appendingPathComponent("alias.json")), a)
        XCTAssertEqual(try Data(contentsOf: store.finalDir.appendingPathComponent("sub/big.bin")), b)
        let names = try FileManager.default.subpathsOfDirectory(atPath: store.finalDir.path).sorted()
        XCTAssertEqual(names, [".tf-model.json", "alias.json", "config.json", "sub", "sub/big.bin"])

        // At load: the folder is the app's download, and a file changed afterwards is named, also one of the same size.
        let folder = store.finalDir
        XCTAssertEqual(InstalledModel.check(manifest: m, dir: folder), .verified)
        try Data("{\"a\":2}".utf8).write(to: folder.appendingPathComponent("config.json"))
        XCTAssertEqual(InstalledModel.check(manifest: m, dir: folder), .changed("config.json"))
        try a.write(to: folder.appendingPathComponent("config.json"))
        try Data("{\"a\":3}".utf8).write(to: folder.appendingPathComponent("alias.json"))
        XCTAssertEqual(InstalledModel.check(manifest: m, dir: folder), .changed("alias.json"), "a copy is checked as its source is")
        try a.write(to: folder.appendingPathComponent("alias.json"))
        // A file over the limit is not read again: only its size is looked at.
        try Data(repeating: 8, count: 20).write(to: folder.appendingPathComponent("sub/big.bin"))
        XCTAssertEqual(InstalledModel.check(manifest: m, dir: folder, rehashLimit: 19), .verified)
        XCTAssertEqual(InstalledModel.check(manifest: m, dir: folder), .changed("sub/big.bin"))
        try Data(repeating: 7, count: 19).write(to: folder.appendingPathComponent("sub/big.bin"))
        XCTAssertEqual(InstalledModel.check(manifest: m, dir: folder, rehashLimit: 19), .changed("sub/big.bin"))
        try b.write(to: folder.appendingPathComponent("sub/big.bin"))
        // An engine cache beside the model is not one of the manifest's files.
        try Data("cache".utf8).write(to: folder.appendingPathComponent("tf-resident-q8.bin"))
        XCTAssertEqual(InstalledModel.check(manifest: m, dir: folder), .verified)
        // Without the receipt of this revision's download the folder counts as copied in.
        let receipt = folder.appendingPathComponent(".tf-model.json")
        try Data(#"{"repo":"owner/name","revision":"\#(String(repeating: "2", count: 40))"}"#.utf8).write(to: receipt)
        XCTAssertEqual(InstalledModel.check(manifest: m, dir: folder), .sideLoaded)
        try FileManager.default.removeItem(at: receipt)
        XCTAssertEqual(InstalledModel.check(manifest: m, dir: folder), .sideLoaded)

        try store.deleteFinal()
        XCTAssertFalse(store.finalExists)
    }

    func testAFolderAlreadyThereIsNotOverwritten() throws {
        let dir = try scratch()
        let a = Data("x".utf8)
        let f = dir.appendingPathComponent("h")
        try a.write(to: f)
        let files = #"[{"path":"config.json","size":1,"sha256":"\#(try FileHasher.sha256Hex(of: f)!)"}]"#
        let m = try ModelManifest.parse(Self.manifestJSON(files: files, total: 1))
        let store = ModelStore(manifest: m, documents: dir)
        try store.preparePartial()
        try a.write(to: store.partURL(0))
        try store.markVerified(0)
        // Someone copied the model in by cable while the download ran.
        try FileManager.default.createDirectory(at: store.finalDir, withIntermediateDirectories: true)
        try Data("cable".utf8).write(to: store.finalDir.appendingPathComponent("config.json"))
        XCTAssertThrowsError(try store.promote())
        XCTAssertEqual(try Data(contentsOf: store.finalDir.appendingPathComponent("config.json")), Data("cable".utf8))
    }

    // MARK: Files with their own source

    func testAFileWithItsOwnSourceIsFetchedFromThere() throws {
        let rev2 = String(repeating: "2", count: 40)
        let files = #"[{"path":"config.json","size":10,"sha256":"\#(Self.hexA)"},{"path":"sub/big.bin","size":20,"sha256":"\#(Self.hexA)","repo":"ours/patched","revision":"\#(rev2)"}]"#
        let m = try ModelManifest.parse(Self.manifestJSON(files: files))
        XCTAssertTrue(m.isPinned)
        let base = URL(string: "https://huggingface.co")!
        XCTAssertEqual(m.url(for: m.files[0], base: base).absoluteString,
                       "https://huggingface.co/owner/name/resolve/\(Self.revision)/config.json")
        XCTAssertEqual(m.url(for: m.files[1], base: base).absoluteString,
                       "https://huggingface.co/ours/patched/resolve/\(rev2)/sub/big.bin")
        // A repo without its revision, an unpinned revision or a bad repo id is refused.
        for bad in [#""repo":"ours/patched""#, #""repo":"ours/patched","revision":"main""#,
                    #""repo":"../x","revision":"\#(rev2)""#] {
            let list = #"[{"path":"config.json","size":10,"sha256":"\#(Self.hexA)"},{"path":"b","size":20,"sha256":"\#(Self.hexA)",\#(bad)}]"#
            XCTAssertThrowsError(try ModelManifest.parse(Self.manifestJSON(files: list)), bad)
        }
    }

    /// An installed folder whose shard has the new manifest's size but older contents keeps it only when the file
    /// comes from the manifest's own repo; a file with its own source is checked by hash and fetched again.
    func testAnOlderCopyOfASourcedFileIsNotKept() throws {
        let dir = try scratch()
        let new = Data("new-head".utf8), old = Data("old-head".utf8), plain = Data("cfg".utf8)
        let h = dir.appendingPathComponent("h"), p = dir.appendingPathComponent("p")
        try new.write(to: h); try plain.write(to: p)
        let rev2 = String(repeating: "2", count: 40)
        let files = #"[{"path":"config.json","size":3,"sha256":"\#(try FileHasher.sha256Hex(of: p)!)"},{"path":"shard","size":8,"sha256":"\#(try FileHasher.sha256Hex(of: h)!)","repo":"ours/patched","revision":"\#(rev2)"}]"#
        let m = try ModelManifest.parse(Self.manifestJSON(files: files, total: 11))
        let store = ModelStore(manifest: m, documents: dir)
        try FileManager.default.createDirectory(at: store.finalDir, withIntermediateDirectories: true)
        try plain.write(to: store.finalDir.appendingPathComponent("config.json"))
        try old.write(to: store.finalDir.appendingPathComponent("shard"))
        // Every size matches, but nothing vouches for the sourced file's contents: not installed.
        XCTAssertFalse(store.finalComplete)
        try store.vouchForGoodFiles()
        XCTAssertEqual(store.filesHere(), [0])
        XCTAssertFalse(store.finalComplete)
        XCTAssertEqual(try Data(contentsOf: store.finalDir.appendingPathComponent("shard")), old, "it stays until the new one is checked")
    }

    /// The same folder with the new contents: Download hashes the sourced file once, keeps it, and the receipt
    /// then vouches for it.
    func testACheckedSourcedFileIsKeptAndVouchedFor() throws {
        let dir = try scratch()
        let new = Data("new-head".utf8), plain = Data("cfg".utf8)
        let h = dir.appendingPathComponent("h"), p = dir.appendingPathComponent("p")
        try new.write(to: h); try plain.write(to: p)
        let rev2 = String(repeating: "2", count: 40)
        let files = #"[{"path":"config.json","size":3,"sha256":"\#(try FileHasher.sha256Hex(of: p)!)"},{"path":"shard","size":8,"sha256":"\#(try FileHasher.sha256Hex(of: h)!)","repo":"ours/patched","revision":"\#(rev2)"}]"#
        let m = try ModelManifest.parse(Self.manifestJSON(files: files, total: 11))
        let store = ModelStore(manifest: m, documents: dir)
        try FileManager.default.createDirectory(at: store.finalDir, withIntermediateDirectories: true)
        try plain.write(to: store.finalDir.appendingPathComponent("config.json"))
        try new.write(to: store.finalDir.appendingPathComponent("shard"))
        XCTAssertFalse(store.finalComplete)
        try store.vouchForGoodFiles()
        XCTAssertEqual(store.filesHere(), [0, 1])
        XCTAssertTrue(store.finalComplete)
        XCTAssertTrue(ModelStore.sourcedFilesConfirmed(dir: store.finalDir, manifest: m))
    }

    /// a reviewer, 15 Dec 2026: an old manifest kept from the list (or still listed) matches an old folder by size and
    /// would win over the bundled one that updates the draft-head shards, so the update would never be offered.
    func testAManifestThatUpdatesSourcedFilesWinsOverTheOldOne() throws {
        let rev2 = String(repeating: "2", count: 40), hexB = String(repeating: "b", count: 64)
        let old = try ModelManifest.parse(Self.manifestJSON())
        let files = #"[{"path":"config.json","size":10,"sha256":"\#(Self.hexA)"},{"path":"sub/big.bin","size":20,"sha256":"\#(hexB)","repo":"ours/patched","revision":"\#(rev2)"}]"#
        let new = try ModelManifest.parse(Self.manifestJSON(files: files))
        XCTAssertTrue(new.updatesSourcedFiles(of: old))
        XCTAssertFalse(old.updatesSourcedFiles(of: new))
        XCTAssertFalse(new.updatesSourcedFiles(of: new))
        // Kept or listed old one, old folder matching everything by size: the bundled update is picked.
        XCTAssertEqual(ModelList.choose(bundled: new, kept: old, listed: old, onDisk: true) { _ in true }, new)
        // Fresh install with the old one still listed: the update, not the list.
        XCTAssertEqual(ModelList.choose(bundled: new, kept: nil, listed: old, onDisk: false) { _ in true }, new)
        // A list entry that is itself the update still wins over an older bundled manifest.
        XCTAssertEqual(ModelList.choose(bundled: old, kept: nil, listed: new, onDisk: true) { _ in true }, new)
        // An added sourced file (iPhone's draft experts) is still an update of the old manifest.
        let withExperts = #"[{"path":"config.json","size":10,"sha256":"\#(Self.hexA)"},{"path":"sub/big.bin","size":20,"sha256":"\#(hexB)","repo":"ours/patched","revision":"\#(rev2)"},{"path":"experts","size":5,"sha256":"\#(hexB)","repo":"ours/patched","revision":"\#(rev2)"}]"#
        let newer = try ModelManifest.parse(Self.manifestJSON(files: withExperts, total: 35))
        XCTAssertTrue(newer.updatesSourcedFiles(of: old))
        XCTAssertEqual(ModelList.choose(bundled: newer, kept: old, listed: nil, onDisk: true) { _ in true }, newer)
        // An added file from the manifest's own repo is another model version, not this update.
        let plainAdd = #"[{"path":"config.json","size":10,"sha256":"\#(Self.hexA)"},{"path":"sub/big.bin","size":20,"sha256":"\#(hexB)","repo":"ours/patched","revision":"\#(rev2)"},{"path":"extra","size":5,"sha256":"\#(hexB)"}]"#
        XCTAssertFalse(try ModelManifest.parse(Self.manifestJSON(files: plainAdd, total: 35)).updatesSourcedFiles(of: old))
        // Two manifests that both source the file, at other revisions: neither drops the other, so one is picked.
        let rev3 = String(repeating: "3", count: 40)
        let other = try ModelManifest.parse(Self.manifestJSON(files: files.replacingOccurrences(of: rev2, with: rev3)))
        XCTAssertFalse(new.updatesSourcedFiles(of: other))
        XCTAssertFalse(other.updatesSourcedFiles(of: new))
        XCTAssertEqual(ModelList.choose(bundled: new, kept: other, listed: nil, onDisk: true) { _ in true }, other)
        XCTAssertNotNil(ModelList.choose(bundled: new, kept: nil, listed: other, onDisk: false) { _ in false })
    }

    /// An older Qwen4 install that does not have the optional MTP draft-head file yet must still pass `InstalledModel.check`,
    /// while a present-but-modified draft-head file (or a missing file on another family) is still rejected.
    func testInstalledModelAllowsMissingDraftHeadFile() throws {
        let dir = try scratch()
        let cfg = Data(#"{"a":1}"#.utf8)
        let draft = Data("draft-experts".utf8)
        let cfgTmp = dir.appendingPathComponent("c"), draftTmp = dir.appendingPathComponent("d")
        try cfg.write(to: cfgTmp); try draft.write(to: draftTmp)
        let cfgHash = try FileHasher.sha256Hex(of: cfgTmp)!
        let draftHash = try FileHasher.sha256Hex(of: draftTmp)!
        let rev2 = String(repeating: "2", count: 40)
        let files = """
        [{"path":"config.json","size":\(cfg.count),"sha256":"\(cfgHash)"},
         {"path":"\(ModelManifest.draftHeadFile)","size":\(draft.count),"sha256":"\(draftHash)",
          "repo":"\(ModelManifest.draftHeadRepo)","revision":"\(rev2)"}]
        """
        let qwen = try ModelManifest.parse(Self.manifestJSON(files: files, total: cfg.count + draft.count, family: "qwen4"))
        let other = try ModelManifest.parse(Self.manifestJSON(files: files, total: cfg.count + draft.count, family: "demo"))

        let folder = dir.appendingPathComponent("demo")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try cfg.write(to: folder.appendingPathComponent("config.json"))
        try Data(#"{"repo":"owner/name","revision":"\#(Self.revision)"}"#.utf8)
            .write(to: folder.appendingPathComponent(ModelStore.receiptName))

        // Absent optional draft-head file on Qwen4: allowed so pre-draft-head installs still load.
        XCTAssertEqual(InstalledModel.check(manifest: qwen, dir: folder), .verified)
        // Same missing file on a non-Qwen4 family is NOT exempted.
        XCTAssertEqual(InstalledModel.check(manifest: other, dir: folder), .changed(ModelManifest.draftHeadFile))

        // Present draft-head file: verified when intact, rejected if tampered (same size or wrong size).
        let draftURL = folder.appendingPathComponent(ModelManifest.draftHeadFile)
        try draft.write(to: draftURL)
        XCTAssertEqual(InstalledModel.check(manifest: qwen, dir: folder), .verified)
        try Data("DRAFT-experts".utf8).write(to: draftURL)
        XCTAssertEqual(InstalledModel.check(manifest: qwen, dir: folder), .changed(ModelManifest.draftHeadFile))
        try Data("short".utf8).write(to: draftURL)
        XCTAssertEqual(InstalledModel.check(manifest: qwen, dir: folder), .changed(ModelManifest.draftHeadFile))
    }
}
