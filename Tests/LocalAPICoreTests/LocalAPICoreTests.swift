import XCTest
@testable import LocalAPICore

final class LocalAPICoreTests: XCTestCase {
    private func raw(_ s: String) -> Data { Data(s.utf8) }

    func testParseWaitsForTheWholeBody() {
        let body = #"{"messages":[{"role":"user","content":"hi"}]}"#
        let head = "POST /v1/chat/completions HTTP/1.1\r\nHost: x\r\nContent-Length: \(body.utf8.count)\r\n\r\n"
        XCTAssertEqual(LocalAPICore.parse(raw("POST /v1/chat")), .incomplete)
        XCTAssertEqual(LocalAPICore.parse(raw(head + String(body.prefix(5)))), .incomplete)
        guard case .request(let r) = LocalAPICore.parse(raw(head + body)) else { return XCTFail("not parsed") }
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.path, "/v1/chat/completions")
        XCTAssertEqual(r.headers["host"], "x")
        XCTAssertEqual(String(data: r.body, encoding: .utf8), body)
    }

    func testParseRefusesChunkedAndOversizedBodies() {
        XCTAssertEqual(LocalAPICore.parse(raw("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n")),
                       .bad("chunked bodies are not supported"))
        XCTAssertEqual(LocalAPICore.parse(raw("POST / HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n")), .bad("body too large"))
        guard case .request(let r) = LocalAPICore.parse(raw("GET /v1/models?x=1 HTTP/1.1\r\n\r\n")) else { return XCTFail() }
        XCTAssertEqual(r.path, "/v1/models")
    }

    func testKeyCheck() {
        let key = LocalAPICore.newKey()
        XCTAssertEqual(key.count, 32)
        func req(_ auth: String?) -> LocalAPICore.Request {
            LocalAPICore.Request(method: "GET", path: "/", headers: auth.map { ["authorization": $0] } ?? [:], body: Data())
        }
        XCTAssertTrue(LocalAPICore.authorized(req("Bearer \(key)"), key: key))
        XCTAssertTrue(LocalAPICore.authorized(req("bearer \(key)"), key: key))
        XCTAssertFalse(LocalAPICore.authorized(req("Bearer \(key)x"), key: key))
        XCTAssertFalse(LocalAPICore.authorized(req(nil), key: key))
        XCTAssertFalse(LocalAPICore.authorized(req("Bearer "), key: ""))
    }

    func testOnlyLocalCallers() {
        for ok in ["127.0.0.1", "10.0.0.5", "192.168.1.20", "172.16.0.1", "172.31.255.1", "169.254.3.4", "::1",
                   "fe80::1%en0", "fd12:3456::1", "::ffff:192.168.0.9"] {
            XCTAssertTrue(LocalAPICore.isLocal(ok), ok)
        }
        for no in ["8.8.8.8", "172.32.0.1", "100.64.0.1", "2001:4860::8888", "::ffff:1.1.1.1", "192.169.0.1"] {
            XCTAssertFalse(LocalAPICore.isLocal(no), no)
        }
        for ok in ["100.64.0.1", "100.101.102.103", "100.127.255.254", "fd7a:115c:a1e0::1", "FD7A:115C:A1E0:ab12::42"] {
            XCTAssertTrue(LocalAPICore.isTailscale(ok), ok)
        }
        for no in ["100.63.255.255", "100.128.0.1", "192.168.1.5", "8.8.8.8", "fd7a:115c:a1e1::1", "fd00::1", "100.64.0"] {
            XCTAssertFalse(LocalAPICore.isTailscale(no), no)
        }
    }

    func testChatRequestAndPrompt() throws {
        let body = #"{"model":"x","stream":true,"max_tokens":99999,"temperature":0,"messages":[{"role":"system","content":"Be brief."},{"role":"user","content":"Hi"},{"role":"assistant","content":"Hello!"},{"role":"user","content":[{"type":"text","text":"Capital of "},{"type":"text","text":"Finland?"}]}]}"#
        let r = try LocalAPICore.chatRequest(Data(body.utf8)).get()
        XCTAssertTrue(r.stream)
        XCTAssertEqual(r.maxTokens, LocalAPICore.maxReplyTokens)
        XCTAssertEqual(r.temperature, 0)
        let p = LocalAPICore.prompt(for: r.messages)
        XCTAssertTrue(p.hasPrefix("Instructions for this conversation:\nBe brief."))
        XCTAssertTrue(p.contains("User: Hi\nAssistant: Hello!\n"))
        XCTAssertTrue(p.hasSuffix("Capital of Finland?"))
        XCTAssertEqual(LocalAPICore.prompt(for: [.init(role: "user", content: "Just this")]), "Just this")
    }

    func testChatRequestErrors() {
        XCTAssertThrowsError(try LocalAPICore.chatRequest(Data("nope".utf8)).get())
        XCTAssertThrowsError(try LocalAPICore.chatRequest(Data(#"{"messages":[]}"#.utf8)).get())
        XCTAssertThrowsError(try LocalAPICore.chatRequest(Data(#"{"messages":[{"role":"assistant","content":"x"}]}"#.utf8)).get())
        XCTAssertThrowsError(try LocalAPICore.chatRequest(
            Data(#"{"messages":[{"role":"user","content":[{"type":"image_url","image_url":{"url":"x"}}]}]}"#.utf8)).get())
    }

    func testResponsesAreValidJSONAndSSE() throws {
        let data = LocalAPICore.response(status: 200, json: LocalAPICore.completion(
            id: "c1", created: 1, text: "Helsinki.", finish: "stop", promptTokens: 10, completionTokens: 3))
        let text = String(data: data, encoding: .utf8)!
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
        let json = try JSONSerialization.jsonObject(with: Data(text.components(separatedBy: "\r\n\r\n")[1].utf8)) as! [String: Any]
        let choice = (json["choices"] as! [[String: Any]])[0]
        XCTAssertEqual((choice["message"] as! [String: Any])["content"] as? String, "Helsinki.")
        XCTAssertEqual((json["usage"] as! [String: Any])["total_tokens"] as? Int, 13)
        let ev = String(data: LocalAPICore.event(LocalAPICore.chunk(id: "c1", created: 1, delta: "Hel", finish: nil)), encoding: .utf8)!
        XCTAssertTrue(ev.hasPrefix("data: {") && ev.hasSuffix("}\n\n"))
        XCTAssertTrue(ev.contains(#""finish_reason":null"#))
        XCTAssertTrue(String(data: LocalAPICore.error(status: 401, "no"), encoding: .utf8)!.hasPrefix("HTTP/1.1 401 Unauthorized"))
    }

    func testModelsAdvertisesContextWindowWhenProvided() throws {
        let plain = LocalAPICore.models(created: 123)
        let plainEntry = try XCTUnwrap((plain["data"] as? [[String: Any]])?.first)
        XCTAssertNil(plainEntry["context_length"])
        XCTAssertNil(plainEntry["max_model_len"])

        let withCtx = LocalAPICore.models(created: 123, contextWindow: 4096)
        let entry = try XCTUnwrap((withCtx["data"] as? [[String: Any]])?.first)
        XCTAssertEqual(entry["context_length"] as? Int, 4096)
        XCTAssertEqual(entry["max_model_len"] as? Int, 4096)
        let limits = try XCTUnwrap((entry["capabilities"] as? [String: Any])?["limits"] as? [String: Any])
        XCTAssertEqual(limits["context_window"] as? Int, 4096)
    }
}
