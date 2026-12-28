import XCTest
@testable import AgentCore

final class PendantCameraCoreTests: XCTestCase {
    private func jpeg(_ count: Int, _ fill: UInt8 = 7) -> Data {
        Data([0xFF, 0xD8]) + Data(repeating: fill, count: count - 4) + Data([0xFF, 0xD9])
    }

    private func feed(_ a: inout PendantCameraCore.Assembler, _ chunks: [Data]) -> [Data] {
        chunks.compactMap { a.add($0)?.jpeg }
    }

    func testPictureFromChunksKeepsTheBoardsClock() {
        var a = PendantCameraCore.Assembler(), seq: UInt16 = 0
        let one = jpeg(1000), chunks = PendantCameraCore.chunks(one, seq: &seq, boardMs: 0x0102_0304)
        XCTAssertEqual(chunks.count, 5)
        XCTAssertEqual(Array(chunks[0].prefix(9)), [0, 0, 5, 4, 3, 2, 1, 0xFF, 0xD8])
        XCTAssertEqual(chunks.map { $0[2] }, [5, 4, 4, 4, 6])
        XCTAssertEqual(chunks.compactMap { a.add($0) }, [.init(boardMs: 0x0102_0304, jpeg: one)])
        XCTAssertEqual([a.pictures, a.dropped, a.missedChunks], [1, 0, 0])
    }

    func testOneChunkPictureAndASliceOfData() {
        var a = PendantCameraCore.Assembler(), seq: UInt16 = 9
        let small = jpeg(20), chunk = PendantCameraCore.chunks(small, seq: &seq, boardMs: 1)[0]
        XCTAssertEqual(chunk[2], 7)
        XCTAssertEqual(a.add((Data([1, 2, 3]) + chunk).dropFirst(3))?.jpeg, small)
    }

    func testSeqWrapsAround() {
        var a = PendantCameraCore.Assembler(), seq: UInt16 = 65_534
        XCTAssertEqual(feed(&a, PendantCameraCore.chunks(jpeg(1000), seq: &seq, boardMs: 1)).count, 1)
        XCTAssertEqual(seq, 3)
        XCTAssertEqual([a.pictures, a.dropped, a.missedChunks], [1, 0, 0])
    }

    func testAGapDropsThatPictureAndTheNextOneIsWhole() {
        var a = PendantCameraCore.Assembler(), seq: UInt16 = 0
        var first = PendantCameraCore.chunks(jpeg(1000), seq: &seq, boardMs: 1)
        first.removeSubrange(2...3)
        let next = jpeg(800, 9)
        XCTAssertEqual(feed(&a, first + PendantCameraCore.chunks(next, seq: &seq, boardMs: 2)), [next])
        XCTAssertEqual([a.pictures, a.dropped, a.missedChunks], [1, 1, 2])
    }

    func testALostEndAndALostStart() {
        var a = PendantCameraCore.Assembler(), seq: UInt16 = 0
        let noEnd = PendantCameraCore.chunks(jpeg(1000), seq: &seq, boardMs: 1).dropLast()
        let noStart = PendantCameraCore.chunks(jpeg(1000), seq: &seq, boardMs: 2).dropFirst()
        let last = jpeg(500, 3)
        XCTAssertEqual(feed(&a, noEnd + noStart + PendantCameraCore.chunks(last, seq: &seq, boardMs: 3)), [last])
        XCTAssertEqual([a.pictures, a.dropped, a.missedChunks], [1, 1, 2])
    }

    func testStartBeforeTheEnd() {
        var a = PendantCameraCore.Assembler(), seq: UInt16 = 0
        let cut = PendantCameraCore.chunks(jpeg(1000), seq: &seq, boardMs: 1).prefix(3)
        seq = 3
        let next = jpeg(600)
        XCTAssertEqual(feed(&a, cut + PendantCameraCore.chunks(next, seq: &seq, boardMs: 2)), [next])
        XCTAssertEqual([a.pictures, a.dropped, a.missedChunks], [1, 1, 0])
    }

    func testSizeLimit() {
        var a = PendantCameraCore.Assembler(), seq: UInt16 = 0
        XCTAssertEqual(feed(&a, PendantCameraCore.chunks(jpeg(200_001), seq: &seq, boardMs: 1)), [])
        XCTAssertEqual(feed(&a, PendantCameraCore.chunks(jpeg(200_000), seq: &seq, boardMs: 2)).map(\.count), [200_000])
        XCTAssertEqual([a.pictures, a.dropped, a.missedChunks], [1, 1, 0])
    }

    func testBytesThatAreNoJPEG() {
        var a = PendantCameraCore.Assembler(), seq: UInt16 = 0
        for bad in [Data([0, 0, 0, 1, 0x67]) + jpeg(300), jpeg(300) + Data([0]), Data([0xFF, 0xD8]), Data()] {
            XCTAssertEqual(feed(&a, PendantCameraCore.chunks(bad, seq: &seq, boardMs: 1)), [])
        }
        XCTAssertEqual([a.pictures, a.dropped, a.missedChunks], [0, 4, 0])
    }

    func testShortChunksAndTheMicrophoneAreLeftOut() {
        var a = PendantCameraCore.Assembler(), seq: UInt16 = 0
        let one = jpeg(700)
        var chunks = PendantCameraCore.chunks(one, seq: &seq, boardMs: 1)
        chunks.insert(contentsOf: [Data(), Data([1, 0]), Data([200, 0, 0xC0, 1, 2]), Data([9, 0, 16, 1])], at: 1)
        XCTAssertEqual(feed(&a, chunks), [one])
        XCTAssertNil(a.add(Data([UInt8(seq), 0, 5, 1, 2])))   // a START with no room for the clock
        XCTAssertEqual([a.pictures, a.dropped, a.missedChunks], [1, 1, 0])
    }

    func testAnswers() {
        func answer(_ line: String) -> PendantCameraCore.Answer? { PendantHIDCore.parseReply(line).map(PendantCameraCore.answer) }
        XCTAssertEqual(answer("4 ok {\"cam\":\"on\",\"mode\":\"camera\"}"), .on)
        XCTAssertEqual(answer("4 ok restart"), .restarting)
        XCTAssertEqual(answer("4 err no camera"), .noCamera)
        XCTAssertEqual(answer("4 ok {\"cam\":\"none\",\"mode\":\"camera\"}"), .noCamera)
        XCTAssertEqual(answer("4 err unknown command"), .oldSoftware)
        XCTAssertEqual(answer("4 err"), .oldSoftware)
        XCTAssertEqual(answer("4 ok"), .unclear)
    }

    func testRateOverThreeSeconds() {
        var r = PendantCameraCore.Rate()
        XCTAssertEqual(r.perSecond(at: 0), 0)
        for i in 0...80 { r.add(at: Double(i) / 8) }
        XCTAssertEqual(r.perSecond(at: 10), 8, accuracy: 0.01)
        XCTAssertEqual(r.perSecond(at: 20), 0)
    }

    func testLinesNameNoNetwork() {
        let phases: [PendantCameraCore.Phase] = [.idle, .looking, .switching, .live, .oldSoftware, .noCamera, .stopped]
        XCTAssertEqual(phases.map(\.running), [false, true, true, true, false, false, false])
        XCTAssertTrue(phases.allSatisfy { !$0.line.lowercased().contains("wi-fi") })
    }
}
