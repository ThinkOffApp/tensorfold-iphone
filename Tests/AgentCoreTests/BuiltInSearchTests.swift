import Network
import XCTest
@testable import AgentCore

/// The app's side of the built-in web search contract, without a network.
final class BuiltInSearchTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let resets = Date(timeIntervalSince1970: 1_800_957_600)   // 2027-01-26 10:00 UTC

    func testWhichSearchAQuestionUses() {
        XCTAssertEqual(BuiltInSearch.source(ownKey: true, privateChat: true, on: true), .own)
        XCTAssertEqual(BuiltInSearch.source(ownKey: true, privateChat: false, on: true), .own)
        XCTAssertEqual(BuiltInSearch.source(ownKey: false, privateChat: true, on: true), .builtIn)
        XCTAssertEqual(BuiltInSearch.source(ownKey: false, privateChat: false, on: true), .none, "no room, no other phone")
        XCTAssertEqual(BuiltInSearch.source(ownKey: false, privateChat: true, on: false), .none)
        XCTAssertTrue(BuiltInSearch.offered(tester: false, storeShown: true))
        XCTAssertFalse(BuiltInSearch.offered(tester: true, storeShown: true))
        XCTAssertFalse(BuiltInSearch.offered(tester: false, storeShown: false))
    }

    func testRequest() throws {
        func body(_ r: URLRequest) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(r.httpBody)) as? [String: Any])
        }
        let r = BuiltInSearch.request(query: "  latest news\n Helsinki ", plan: .day, proof: "a.b.c")
        XCTAssertEqual(r.url?.absoluteString, "https://premium.localfrontier.app/v1/search")
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.allHTTPHeaderFields, ["Content-Type": "application/json", "User-Agent": "LocalFrontier", "Accept-Language": "en"])
        let b = try body(r)
        XCTAssertEqual(Set(b.keys), ["q", "news", "platform", "plan", "proof"], "nothing else goes along")
        XCTAssertEqual(b["q"] as? String, "latest news Helsinki")
        XCTAssertEqual(b["news"] as? Bool, true)
        XCTAssertEqual(b["platform"] as? String, "ios")
        XCTAssertEqual(b["plan"] as? String, "day")
        XCTAssertEqual(b["proof"] as? String, "a.b.c")
        XCTAssertEqual(try body(BuiltInSearch.request(query: "capital of Finland", plan: .premium, proof: "p"))["news"] as? Bool, false)
        let long = try XCTUnwrap(try body(BuiltInSearch.request(query: String(repeating: "👨‍👩‍👧", count: 200), plan: .day, proof: "p"))["q"] as? String)
        XCTAssertLessThanOrEqual(long.utf16.count, 300)
        XCTAssertFalse(long.isEmpty)
    }

    private let found = """
    {"grounding":{"generic":[{"title":"A","url":"https://www.example.com/a","snippets":["A secret passage.","Second."]}]},
     "sources":{"https://www.example.com/a":{"age":[null,"2026-12-26"]}},"used":4,"limit":10,"resets":null}
    """

    func testAnswer() throws {
        let (a, count) = try BuiltInSearch.read(status: 200, body: Data(found.utf8), plan: .day)
        XCTAssertEqual(a.results, [WebResult(title: "A", url: "https://www.example.com/a", text: "A secret passage. Second.", date: "2026-12-26")])
        XCTAssertEqual(count, BuiltInSearch.Count(plan: .day, used: 4, limit: 10, resets: nil))
        XCTAssertEqual(count?.left, 6)
        XCTAssertEqual(BuiltInSearch.shown(query: "x", answer: a, count: count, seconds: 0.62), "Searched the web for \"x\": example.com (Brave, 0.6 s), 6 of 10 left")
        XCTAssertEqual(BuiltInSearch.date("2027-01-26T10:00:00Z"), resets)
        XCTAssertEqual(BuiltInSearch.date("2027-01-26T10:00:00.000Z"), resets)
        // Nothing found is an answer, a page of something else is not.
        XCTAssertTrue(try BuiltInSearch.read(status: 200, body: Data(#"{"grounding":{"generic":[]},"sources":{}}"#.utf8), plan: .day).answer.results.isEmpty)
        XCTAssertThrowsError(try BuiltInSearch.read(status: 200, body: Data("<html>".utf8), plan: .day)) { XCTAssertEqual($0 as? BuiltInSearch.Failure, .unreadable) }
    }

    func testErrors() {
        func failure(_ status: Int, _ json: String, _ plan: BuiltInSearch.Plan = .day) -> BuiltInSearch.Failure? {
            do { _ = try BuiltInSearch.read(status: status, body: Data(json.utf8), plan: plan); return nil } catch { return error as? BuiltInSearch.Failure }
        }
        XCTAssertEqual(failure(401, #"{"error":"proof"}"#), .proof)
        XCTAssertEqual(failure(402, #"{"error":"ended"}"#), .ended)
        XCTAssertEqual(failure(403, #"{"error":"testing"}"#), .testing)
        XCTAssertEqual(failure(429, #"{"error":"slow"}"#), .slow)
        XCTAssertEqual(failure(503, #"{"error":"unavailable"}"#), .unavailable)
        XCTAssertEqual(failure(400, #"{"error":"invalid"}"#), .unavailable)
        XCTAssertEqual(failure(502, "bad gateway"), .unavailable)
        XCTAssertEqual(failure(429, #"{"error":"used_up","used":300,"limit":300,"resets":"2027-01-26T10:00:00Z"}"#, .premium),
                       .usedUp(BuiltInSearch.Count(plan: .premium, used: 300, limit: 300, resets: resets)))
        XCTAssertEqual(failure(429, #"{"error":"used_up"}"#), .usedUp(nil))
    }

    /// The whole way through URLSession, with the server played by StubServer.
    func testSearchOverTheNetwork() async throws {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubServer.self]
        let session = URLSession(configuration: c)
        func failure(_ reply: Result<(Int, String), URLError>) async -> BuiltInSearch.Failure? {
            StubServer.reply = reply
            do { _ = try await BuiltInSearch.search(query: "x", plan: .day, proof: "p", session: session); return nil } catch { return error as? BuiltInSearch.Failure }
        }
        StubServer.reply = .success((200, found))
        let (a, count) = try await BuiltInSearch.search(query: "x", plan: .day, proof: "p", session: session)
        XCTAssertEqual(a.results.count, 1)
        XCTAssertEqual(count?.used, 4)
        let ended = await failure(.success((402, #"{"error":"ended"}"#)))
        XCTAssertEqual(ended, .ended)
        let offline = await failure(.failure(URLError(.notConnectedToInternet)))
        XCTAssertEqual(offline, .offline)
        let late = await failure(.failure(URLError(.timedOut)))
        XCTAssertEqual(late, .noAnswer)
    }

    /// A real answer 307 on this Mac: the words and the proof do not go to the new address, and the headers say nothing
    /// about the phone.
    func testARedirectIsNotFollowed() async throws {
        let server = try LoopbackServer(reply: "HTTP/1.1 307 Temporary Redirect\r\nLocation: /elsewhere\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        defer { server.stop() }
        let base = try await server.address()
        do {
            _ = try await BuiltInSearch.search(query: "private words", plan: .day, proof: "PROOF", base: base)
            XCTFail("an answer without a search")
        } catch { XCTAssertEqual(error as? BuiltInSearch.Failure, .unavailable) }
        let asked = server.requests
        XCTAssertEqual(asked.count, 1)
        let head = try XCTUnwrap(asked.first)
        XCTAssertTrue(head.hasPrefix("POST /v1/search "), head)
        XCTAssertTrue(head.contains("User-Agent: LocalFrontier\r\n"), head)
        XCTAssertTrue(head.contains("Accept-Language: en\r\n"), head)
        XCTAssertFalse(head.contains("Darwin"), head)
    }

    func testWhatIsUsedUpIsNotAskedAgain() {
        let now = resets.addingTimeInterval(-86_400)
        func spent(_ count: BuiltInSearch.Count?, _ plan: BuiltInSearch.Plan, paidUntil: Date? = nil) -> BuiltInSearch.Failure? {
            BuiltInSearch.spent(count, plan: plan, paidUntil: paidUntil, now: now)
        }
        let day = BuiltInSearch.Count(plan: .day, used: 10, limit: 10, resets: nil)
        let month = BuiltInSearch.Count(plan: .premium, used: 300, limit: 300, resets: resets)
        XCTAssertNil(spent(nil, .day))
        XCTAssertNil(spent(.init(plan: .day, used: 9, limit: 10, resets: nil), .day))
        XCTAssertEqual(spent(day, .day), .usedUp(day))
        XCTAssertNil(spent(day, .premium), "Premium starts its own count")
        XCTAssertEqual(spent(month, .premium), .usedUp(month))
        XCTAssertEqual(spent(month, .premium, paidUntil: resets.addingTimeInterval(0.4)), .usedUp(month), "the server leaves out fractions of a second")
        XCTAssertNil(spent(month, .premium, paidUntil: resets.addingTimeInterval(30 * 86_400)), "renewed before the end of the month")
        XCTAssertNil(spent(month, .premium, paidUntil: resets.addingTimeInterval(-15 * 86_400)), "another Apple Account, whose month ends sooner")
        XCTAssertNil(BuiltInSearch.spent(month, plan: .premium, paidUntil: nil, now: resets), "the month has passed")
        XCTAssertNil(spent(.init(plan: .premium, used: 300, limit: 300, resets: nil), .premium), "no end known: the server is asked")
    }

    func testAMissingProofNamesWhatIsMissing() {
        let premium = BuiltInSearch.line(.proof, plan: .premium)
        XCTAssertTrue(premium.contains("could not confirm your subscription"), premium)
        XCTAssertTrue(premium.contains("Restore purchases"), premium)
        XCTAssertFalse(BuiltInSearch.line(.proof, plan: .day).contains("subscription"))
    }

    func testTheLinesAndWhenPremiumIsAsked() {
        let month = BuiltInSearch.Failure.usedUp(BuiltInSearch.Count(plan: .premium, used: 300, limit: 300, resets: resets))
        for f in [BuiltInSearch.Failure.ended, .usedUp(nil)] {
            let line = BuiltInSearch.line(f, plan: .day)
            XCTAssertTrue(line.contains("works again with Premium or with your own Brave or Tavily key"), line)
            XCTAssertTrue(BuiltInSearch.asksForPremium(f, plan: .day))
        }
        XCTAssertTrue(BuiltInSearch.line(.usedUp(nil), plan: .day).hasPrefix("The 10 web searches of the free day are used."))
        XCTAssertTrue(BuiltInSearch.line(month, plan: .premium, timeZone: utc).contains("They come back on 26 January"))
        XCTAssertFalse(BuiltInSearch.asksForPremium(month, plan: .premium), "Premium is there already")
        XCTAssertTrue(BuiltInSearch.asksForPremium(.ended, plan: .premium))
        for f in [BuiltInSearch.Failure.proof, .testing, .slow, .unavailable, .offline, .noAnswer, .unreadable] {
            XCTAssertFalse(BuiltInSearch.asksForPremium(f, plan: .day))
            let out = BuiltInSearch.outcome(f, plan: .day)
            XCTAssertTrue(out.needsAnswer)
            XCTAssertFalse(out.forModel.contains("\n"))
        }
    }

    func testTheCountLine() {
        let now = resets.addingTimeInterval(-86_400)
        func line(_ plan: BuiltInSearch.Plan, _ started: Bool, _ count: BuiltInSearch.Count?, paidUntil: Date? = nil) -> String {
            BuiltInSearch.countLine(plan: plan, dayStarted: started, count: count, paidUntil: paidUntil, now: now, timeZone: utc)
        }
        XCTAssertEqual(line(.day, false, nil), "10 searches on the free day, 300 a month with Premium.")
        XCTAssertEqual(line(.day, true, nil), "10 of 10 searches left on the free day.")
        XCTAssertEqual(line(.day, true, .init(plan: .day, used: 3, limit: 10, resets: nil)), "7 of 10 searches left on the free day.")
        XCTAssertEqual(line(.premium, true, .init(plan: .day, used: 3, limit: 10, resets: nil)), "300 searches a month with Premium.")
        XCTAssertEqual(line(.premium, true, .init(plan: .premium, used: 4, limit: 300, resets: resets)), "296 of 300 searches left until 26 January.")
        XCTAssertEqual(line(.premium, true, .init(plan: .premium, used: 300, limit: 300, resets: now)), "300 searches a month with Premium.", "last month's count")
        XCTAssertEqual(line(.premium, true, .init(plan: .premium, used: 300, limit: 300, resets: resets)), "The 300 searches of this month are used. They come back on 26 January.")
        let month = BuiltInSearch.Count(plan: .premium, used: 300, limit: 300, resets: resets)
        XCTAssertEqual(line(.premium, true, month, paidUntil: resets.addingTimeInterval(0.4)), "The 300 searches of this month are used. They come back on 26 January.")
        for days in [30.0, -15] {
            XCTAssertEqual(line(.premium, true, month, paidUntil: resets.addingTimeInterval(days * 86_400)), "300 searches a month with Premium.", "the count of another period")
        }
        let used = "The 10 searches of the free day are used."
        XCTAssertEqual(line(.day, true, .init(plan: .day, used: 10, limit: 10, resets: nil)), used)
        XCTAssertEqual(line(.day, false, .init(plan: .day, used: 10, limit: 10, resets: nil)), used, "used on another iPhone")
        XCTAssertEqual(line(.day, true, .init(plan: .day, used: 10, limit: 10, resets: nil), paidUntil: now), used, "an old subscription changes nothing")
    }

    /// The chat file gets the line of the search, never what the pages said.
    func testASavedChatKeepsNoPassages() throws {
        let (a, count) = try BuiltInSearch.read(status: 200, body: Data(found.utf8), plan: .day)
        XCTAssertTrue(WebSearchCore.forModel(query: "x", answer: a).contains("A secret passage."), "the model reads it")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lf-search-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "lf-search-test"))
        defer { defaults.removePersistentDomain(forName: "lf-search-test") }
        let messages = [ChatArchive.Message(role: "user", text: "What is x?"),
                        ChatArchive.Message(role: "note", text: "🌐 " + BuiltInSearch.shown(query: "x", answer: a, count: count, seconds: 1)),
                        ChatArchive.Message(role: "assistant", text: "It is A, says example.com.")]
        try ChatArchive(folder: folder, defaults: defaults).save(id: "1", model: "qwen4", messages: messages)
        let saved = try String(contentsOf: folder.appendingPathComponent("1.json"), encoding: .utf8)
        XCTAssertTrue(saved.contains("It is A"))
        XCTAssertFalse(saved.contains("passage"))
    }

    func testNoSearchAfterPrivateText() throws {
        for tool in ["gmail_search", "gmail_read", "calendar_events", "calendar_read", "drive_search", "drive_read",
                     "outlook_search", "outlook_read", "outlook_calendar", "slack_search", "slack_read"] {
            XCTAssertTrue(AgentToolsCore.readsPrivate(tool), tool)
            XCTAssertNil(AgentToolsCore.searchAfterPrivate(tool), "mail then calendar is fine")
        }
        for tool in ["web_search", "market_quote", "slack_send", "add_event", "search_notes"] { XCTAssertFalse(AgentToolsCore.readsPrivate(tool), tool) }
        for tool in ["web_search", "market_quote"] {
            let out = try XCTUnwrap(AgentToolsCore.searchAfterPrivate(tool))
            XCTAssertTrue(out.needsAnswer, "the model still answers from the mail")
            XCTAssertTrue(out.forModel.hasPrefix("Not done:"))
        }
        XCTAssertNil(AgentToolsCore.searchAfterPrivate("add_event"))
    }
}

/// One real HTTP answer after another on 127.0.0.1, and what was asked.
private final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener, queue = DispatchQueue(label: "loopback")
    private var asked: [String] = []
    var requests: [String] { queue.sync { asked } }

    init(reply: String) throws {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: self.queue)
            c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                self.asked.append(String(decoding: data ?? Data(), as: UTF8.self))
                c.send(content: Data(reply.utf8), completion: .contentProcessed { _ in c.cancel() })
            }
        }
    }

    func address() async throws -> URL {
        listener.start(queue: queue)
        for _ in 0..<100 {
            if let port = listener.port?.rawValue, port != 0 { return URL(string: "http://127.0.0.1:\(port)")! }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw URLError(.cannotConnectToHost)
    }

    func stop() { listener.cancel() }
}

private final class StubServer: URLProtocol {
    nonisolated(unsafe) static var reply: Result<(Int, String), URLError> = .success((503, ""))
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        switch Self.reply {
        case .failure(let error): client?.urlProtocol(self, didFailWithError: error)
        case .success(let (status, body)):
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
