import XCTest
@testable import ModelDownloadCore

final class ChatMemoryTests: XCTestCase {
    func testWho16KIsFor() {
        func tokens(qwen4: Bool = true, on: Bool = true, large: Bool = true, free: Int = 8000) -> Int {
            ChatMemory.contextTokens(qwen4: qwen4, enabled: on, phoneIsLarge: large, availableMB: free)
        }
        XCTAssertEqual(tokens(), 16384)
        XCTAssertEqual(tokens(free: 5600), 16384)
        XCTAssertEqual(tokens(free: 5599), 4096)
        XCTAssertEqual(tokens(free: 0), 4096)      // unknown
        XCTAssertEqual(tokens(qwen4: false), 4096)
        XCTAssertEqual(tokens(on: false), 4096)
        XCTAssertEqual(tokens(large: false), 4096)
    }

    func testTheExtraMemory() {
        XCTAssertEqual(ChatMemory.extraMB(qwen4: true, contextTokens: 4096), 0)
        XCTAssertEqual(ChatMemory.extraMB(qwen4: true, contextTokens: 16384), 330)
        XCTAssertEqual(ChatMemory.extraMB(qwen4: false, contextTokens: 16384), 0)
    }

    /// Qwen4 in fast mode (1800 MB besides its cache) with 16K, on a 12 GB phone, with and without the voice (1800 MB).
    func test16KTakesItsMemoryFromTheCache() {
        let need = 1800 + ChatMemory.extraMB(qwen4: true, contextTokens: 16384)
        func cache(free: Int, voice: Int, coming: Bool = false) -> Int {
            ChatMemory.cacheMB(wantedMB: 4096, availableMB: free, needMB: need, voiceToComeMB: voice, voiceIsComing: coming)
        }
        XCTAssertEqual(cache(free: 8000, voice: 0), 4096)
        for free in [5600, 6000, 7000, 8000] {
            let c = cache(free: free, voice: 1800)
            XCTAssertGreaterThanOrEqual(c, 1024)
            XCTAssertLessThanOrEqual(need + c + 1800, free, "the model, its memory, the cache and the voice fit in \(free)")
        }
        // No 1024 MB beside the voice: the model gets the room, except when the voice is loading already.
        XCTAssertEqual(cache(free: 4500, voice: 1800), 2368)
        XCTAssertEqual(cache(free: 4500, voice: 1800, coming: true), 512)
        XCTAssertEqual(cache(free: 0, voice: 1800), 1024)
        XCTAssertFalse(ChatMemory.fitsBesideVoice(wantedMB: 4096, availableMB: 3100, needMB: need))
        XCTAssertTrue(ChatMemory.fitsBesideVoice(wantedMB: 4096, availableMB: 3100, needMB: 1800))
    }
}
