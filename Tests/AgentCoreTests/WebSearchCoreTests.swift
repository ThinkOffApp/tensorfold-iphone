import XCTest
@testable import AgentCore

final class WebSearchCoreTests: XCTestCase {
    func testRequestCarriesOnlyTheSearchWords() throws {
        let long = String(repeating: "a", count: 400)
        let r = WebSearchCore.request(query: "  oil price today \n", key: "tvly-test")
        XCTAssertEqual(r.url, WebSearchCore.endpoint)
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer tvly-test")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(r.httpBody)) as? [String: Any])
        XCTAssertEqual(body["query"] as? String, "oil price today")
        XCTAssertEqual(Set(body.keys), ["query", "search_depth", "max_results", "include_answer", "include_published_date",
                                        "time_range", "topic"])
        XCTAssertEqual(body["time_range"] as? String, "day")
        XCTAssertEqual(body["topic"] as? String, "finance")
        let plain = WebSearchCore.request(query: "who wrote Hamlet", key: "k")
        let plainBody = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(plain.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(plainBody.keys), ["query", "search_depth", "max_results", "include_answer", "include_published_date"])
        XCTAssertTrue(WebSearchCore.isFresh("Nasdaq index"))
        XCTAssertTrue(WebSearchCore.isFresh("S&P 500"))
        XCTAssertFalse(WebSearchCore.isFresh("capital of Finland"))
        let cut = WebSearchCore.request(query: long, key: "k")
        let cutBody = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(cut.httpBody)) as? [String: Any])
        XCTAssertEqual((cutBody["query"] as? String)?.count, WebSearchCore.longestQuery)
    }

    func testReadAnswerAndFailures() throws {
        let json = """
        {"answer":"Brent is about $71.","results":[
          {"title":"Oil","url":"https://www.example.com/oil","content":"Brent crude traded at $71."},
          {"title":"Empty","url":"https://e.org","content":"  "}]}
        """
        let a = try WebSearchCore.read(status: 200, body: Data(json.utf8))
        XCTAssertEqual(a.answer, "Brent is about $71.")
        XCTAssertEqual(a.results, [WebResult(title: "Oil", url: "https://www.example.com/oil", text: "Brent crude traded at $71.")])
        XCTAssertEqual(WebSearchCore.shown(query: "oil", answer: a), "Searched the web for \"oil\": example.com")
        let forModel = WebSearchCore.forModel(query: "oil", answer: a)
        XCTAssertTrue(forModel.contains("Summary: Brent is about $71."))
        XCTAssertTrue(forModel.contains("[1] Oil (https://www.example.com/oil): Brent crude traded at $71."))

        XCTAssertThrowsError(try WebSearchCore.read(status: 401, body: Data())) { XCTAssertEqual($0 as? WebSearchCore.Failure, .keyRefused) }
        XCTAssertThrowsError(try WebSearchCore.read(status: 432, body: Data())) { XCTAssertEqual($0 as? WebSearchCore.Failure, .limitReached) }
        XCTAssertThrowsError(try WebSearchCore.read(status: 500, body: Data())) { XCTAssertEqual($0 as? WebSearchCore.Failure, .service(500)) }
        XCTAssertThrowsError(try WebSearchCore.read(status: 200, body: Data("nope".utf8))) { XCTAssertEqual($0 as? WebSearchCore.Failure, .unreadable) }
        XCTAssertTrue(WebSearchCore.forModel(query: "x", answer: WebAnswer(answer: "", results: [])).contains("found nothing"))
        let dated = try WebSearchCore.read(status: 200, body: Data(#"{"results":[{"title":"Nasdaq","url":"https://n.com","content":"Closed at 21,000.","published_date":"Fri, 11 Dec 2026 21:00:00 GMT"}]}"#.utf8))
        let told = WebSearchCore.forModel(query: "nasdaq", answer: dated, today: "Monday 2026-12-14")
        XCTAssertTrue(told.contains("(https://n.com, published Fri, 11 Dec 2026 21:00:00 GMT)"))
        XCTAssertTrue(told.contains("Today is Monday 2026-12-14."))
    }

    func testBraveRequestAndAnswer() throws {
        XCTAssertEqual(WebSearchService(key: "tvly-abc"), .tavily)
        XCTAssertEqual(WebSearchService(key: "BSAabc"), .brave)
        let r = WebSearchCore.braveRequest(query: "  latest news\n Helsinki ", key: "BSAabc", recent: true)
        XCTAssertEqual(r.url, WebSearchCore.braveEndpoint)
        XCTAssertNil(r.url?.query)
        XCTAssertEqual(r.value(forHTTPHeaderField: "X-Subscription-Token"), "BSAabc")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(r.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["q", "country", "maximum_number_of_tokens", "freshness"])
        XCTAssertEqual(body["q"] as? String, "latest news Helsinki")
        let long = WebSearchCore.braveRequest(query: Array(repeating: "a", count: 90).joined(separator: " "), key: "k", recent: false)
        let longBody = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(long.httpBody)) as? [String: Any])
        XCTAssertEqual((longBody["q"] as? String)?.split(separator: " ").count, 75)
        XCTAssertNil(longBody["freshness"])

        let json = """
        {"grounding":{"generic":[
          {"url":"https://www.example.com/a","title":"A","snippets":["First.","Second."]},
          {"url":"https://e.org","title":"Empty","snippets":[]},
          {"url":"https://b.org","title":"B","snippets":["Bee."]},
          {"url":"https://c.org","title":"C","snippets":["Sea."]},
          {"url":"https://d.org","title":"D","snippets":["Dee."]}],"map":[]},
         "sources":{"https://www.example.com/a":{"age":["Monday, December 14, 2026","2026-12-14","3 days ago","2026-12-14T10:00:00Z"]}}}
        """
        let a = try WebSearchCore.readBrave(status: 200, body: Data(json.utf8))
        XCTAssertEqual(a.results.map(\.title), ["A", "B", "C"])
        XCTAssertEqual(a.results[0], WebResult(title: "A", url: "https://www.example.com/a", text: "First. Second.", date: "2026-12-14"))
        XCTAssertEqual(a.results[1].date, "")
        XCTAssertEqual(WebSearchCore.shown(query: "x", answer: a, service: .brave, seconds: 0.62),
                       "Searched the web for \"x\": example.com, b.org, c.org (Brave, 0.6 s)")
        func failure(_ status: Int, _ code: String) -> WebSearchCore.Failure? {
            do { _ = try WebSearchCore.readBrave(status: status, body: Data("{\"error\":{\"code\":\"\(code)\"}}".utf8)); return nil }
            catch { return error as? WebSearchCore.Failure }
        }
        XCTAssertEqual(failure(422, "SUBSCRIPTION_TOKEN_INVALID"), .keyRefused)
        XCTAssertEqual(failure(429, "QUOTA_LIMITED"), .limitReached)
        XCTAssertEqual(failure(429, "RATE_LIMITED"), .busy)
        XCTAssertEqual(failure(500, ""), .service(500))
        XCTAssertThrowsError(try WebSearchCore.readBrave(status: 200, body: Data("nope".utf8))) { XCTAssertEqual($0 as? WebSearchCore.Failure, .unreadable) }
    }

    func testToolIsOfferedOnlyWithAKeyAndValidated() {
        let date = Date(timeIntervalSince1970: 1796954400)
        let utc = TimeZone(secondsFromGMT: 0)!
        XCTAssertFalse(AgentToolsCore.systemBlock(now: date, timeZone: utc).contains("web_search"))
        let with = AgentToolsCore.systemBlock(now: date, timeZone: utc, webSearch: true)
        XCTAssertTrue(with.contains("web_search: query"))
        XCTAssertTrue(with.contains("market_quote: symbol"))
        XCTAssertLessThan(with.count, 960)   // 860 before change_setting

        let parsed = AgentToolsCore.parse("<tool_call>\n<function=web_search>\n<parameter=query>\nweather Berlin\n</parameter>\n</function>\n</tool_call>")
        XCTAssertEqual(parsed.calls.map(\.name), ["web_search"])
        XCTAssertEqual(try AgentToolsCore.validate(parsed.calls[0]).get(), .webSearch(query: "weather Berlin"))
        if case .success = AgentToolsCore.validate(AgentToolsCore.Call(name: "web_search", args: [:])) { XCTFail("empty query accepted") }
    }

    func testMarketQuoteSymbolsAndMessage() throws {
        XCTAssertEqual(MarketQuoteCore.symbol(for: "Nasdaq"), "^IXIC")
        XCTAssertEqual(MarketQuoteCore.symbol(for: "nasdaq index"), "^IXIC")
        XCTAssertEqual(MarketQuoteCore.symbol(for: "AAPL"), "AAPL")
        XCTAssertEqual(MarketQuoteCore.symbol(for: "bitcoin"), "BTC-USD")
        XCTAssertNil(MarketQuoteCore.symbol(for: "apple"))
        for name in ["Apple", "Tesla", "Nokia", "Microsoft"] { XCTAssertNil(MarketQuoteCore.symbol(for: name), name) }
        for symbol in ["NVDA", "BRK-B", "NOKIA.HE", "^NDX", "ibm"] { XCTAssertEqual(MarketQuoteCore.symbol(for: symbol), symbol.uppercased()) }
        XCTAssertTrue(NetCore.noConnection(URLError(.notConnectedToInternet)))
        XCTAssertFalse(NetCore.noConnection(URLError(.timedOut)))
        let json = #"{"chart":{"result":[{"meta":{"symbol":"^IXIC","shortName":"NASDAQ Composite","currency":"USD","regularMarketPrice":23430.04,"previousClose":23587.96,"regularMarketTime":1797280716}}]}}"#
        let q = try MarketQuoteCore.readChart(Data(json.utf8))
        let utc = TimeZone(secondsFromGMT: 0)!
        let told = MarketQuoteCore.forModel(q, now: Date(timeIntervalSince1970: 1797280800), timeZone: utc)
        XCTAssertTrue(told.contains("NASDAQ Composite (^IXIC): 23,430.04 USD"), told)
        XCTAssertTrue(told.contains("change -157.92 (-0.67%)"), told)
        XCTAssertEqual(MarketQuoteCore.shown(q, timeZone: utc), "📈 NASDAQ Composite 23,430.04 (-0.67%) at 20:38")
        let untimed = #"{"chart":{"result":[{"meta":{"symbol":"^IXIC","regularMarketPrice":23430.04,"previousClose":23587.96}}]}}"#
        XCTAssertThrowsError(try MarketQuoteCore.readChart(Data(untimed.utf8)))
    }
}
