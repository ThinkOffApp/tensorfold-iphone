import XCTest
@testable import AgentCore

final class ChatArchiveTests: XCTestCase {
    private func makeArchive() -> (ChatArchive, URL, UserDefaults) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tf-chats-\(UUID().uuidString)")
        let suite = "tf-chats-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        return (ChatArchive(folder: dir, defaults: d), dir, d)
    }

    func testSaveListLoadDelete() throws {
        let (a, dir, _) = makeArchive()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first: [ChatArchive.Message] = [.init(role: "user", text: "What is the capital of Finland?"),
                                            .init(role: "assistant", text: "Helsinki.")]
        try a.save(id: "1000", model: "qwen4", messages: first, now: Date(timeIntervalSince1970: 10))
        try a.save(id: "2000", model: "qwen4", messages: [.init(role: "user", text: "Second")], now: Date(timeIntervalSince1970: 20))
        XCTAssertEqual(a.currentID, "2000")
        XCTAssertEqual(a.list().map(\.id), ["2000", "1000"])
        XCTAssertEqual(a.list().last?.title, "What is the capital of Finland?")
        XCTAssertEqual(a.load("1000")?.messages, first)
        a.delete("2000")
        XCTAssertNil(a.currentID)
        XCTAssertEqual(a.list().map(\.id), ["1000"])
    }

    func testNotesOnlyChatIsNotSaved() throws {
        let (a, dir, _) = makeArchive()
        defer { try? FileManager.default.removeItem(at: dir) }
        try a.save(id: "1", model: "qwen4", messages: [.init(role: "note", text: "hi")])
        XCTAssertTrue(a.list().isEmpty)
    }

    func testRecapKeepsNewestTurnsInOrder() {
        let msgs: [ChatArchive.Message] = [.init(role: "user", text: String(repeating: "a", count: 300)),
                                           .init(role: "assistant", text: "old answer"),
                                           .init(role: "note", text: "a note"),
                                           .init(role: "user", text: "my name is Ada"),
                                           .init(role: "assistant", text: "Nice to meet you, Ada.")]
        let r = ChatArchive.recap(msgs, maxTokens: 40)!
        XCTAssertTrue(r.contains("User: my name is Ada\nAssistant: Nice to meet you, Ada."))
        XCTAssertFalse(r.contains("a note"))
        XCTAssertFalse(r.contains("aaaa"))
        XCTAssertNil(ChatArchive.recap([.init(role: "note", text: "x")]))
        XCTAssertEqual(ChatArchive.tokens("日本語のテキスト"), 5)
        XCTAssertEqual(ChatArchive.tokens("hello world!"), 4)
        XCTAssertEqual(ChatArchive.tokens("2026-12-24,"), 11)
        let cjk = ChatArchive.recap([.init(role: "user", text: String(repeating: "語", count: 3000))], maxTokens: 500)!
        XCTAssertLessThanOrEqual(ChatArchive.tokens(cjk), 540)
    }
}
