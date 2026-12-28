import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One page a search found: its title, address and the service's short extract of it.
public struct WebResult: Equatable, Sendable {
    public var title: String
    public var url: String
    public var text: String
    /// The page's publish date as the service gives it ("" when it has none).
    public var date: String

    public init(title: String, url: String, text: String, date: String = "") {
        self.title = title
        self.url = url
        self.text = text
        self.date = date
    }
}

/// What a search came back with: the service's own one-paragraph answer, when it gave one, and the pages it found.
public struct WebAnswer: Equatable, Sendable {
    public var answer: String
    public var results: [WebResult]

    public init(answer: String, results: [WebResult]) {
        self.answer = answer
        self.results = results
    }
}

/// The search services a user can bring a key for. The key tells which one it is.
public enum WebSearchService: String, CaseIterable, Sendable {
    case brave, tavily

    /// Every Tavily key starts with "tvly-"; any other key is Brave's.
    public init(key: String) { self = key.hasPrefix("tvly-") ? .tavily : .brave }

    public var name: String { self == .brave ? "Brave" : "Tavily" }
    /// Where a user gets a key.
    public var signupURL: URL {
        URL(string: self == .brave ? "https://api-dashboard.search.brave.com/" : "https://app.tavily.com/")!
    }
}

/// Web search through Brave or Tavily with the user's own key. It is the one tool whose input leaves the phone,
/// so it is offered to the model only when the user has entered a key, and the request carries the search words and
/// nothing else: no conversation, no name, no device detail.
///
/// Building the request and reading the answer are kept apart from the network call, so both are tested on a Mac
/// without a key. Mirrors `WebSearch.java` on Android.
public enum WebSearchCore {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case noKey
        case keyRefused
        case limitReached
        case busy
        case service(Int)
        case offline
        case noAnswer
        case unreadable

        public var description: String {
            switch self {
            case .noKey: return "web search has no key; the user can add one in the app's settings"
            case .keyRefused: return "the search service did not accept the key; the user can check it in the app's settings"
            case .limitReached: return "the search key has no searches left this month"
            case .busy: return "the search service is busy; the user can try again in a moment"
            case .service(let status): return "the search service answered with error \(status)"
            case .offline: return "the phone could not reach the search service (no connection)"
            case .noAnswer: return "the search service did not answer; the user can try again in a moment"
            case .unreadable: return "the search service's answer could not be read"
            }
        }
    }

    public static let endpoint = URL(string: "https://api.tavily.com/search")!
    /// Brave's search made for language models: the passages of each page that fit the question, not whole pages.
    public static let braveEndpoint = URL(string: "https://api.search.brave.com/res/v1/llm/context")!
    /// The service refuses longer queries; a spoken question is far shorter.
    public static let longestQuery = 300
    /// Characters of each page extract handed to the model: the phone reads the prompt at a limited speed, so every
    /// sentence that comes back is time before the reply starts.
    public static let extractChars = 600

    /// Words that ask about now: the search keeps to pages from the last day (then any day, if none came).
    static let freshWords = try! NSRegularExpression(pattern:
        "\\b(today|tonight|now|current(ly)?|latest|live|this (morning|afternoon|evening|week)|right now|price|prices"
        + "|stock|stocks|shares?|index|nasdaq|dow|s&p|ftse|dax|omx|market|markets|bitcoin|btc|ethereum|exchange rate"
        + "|weather|forecast|score|scores|breaking|news)\\b", options: [.caseInsensitive])
    /// Words about markets: the service's finance search.
    static let marketWords = try! NSRegularExpression(pattern:
        "\\b(price|prices|stock|stocks|shares?|index|nasdaq|dow|s&p|ftse|dax|omx|market|markets|bitcoin|btc|ethereum"
        + "|exchange rate|crypto)\\b", options: [.caseInsensitive])

    /// Words about news: Brave's search keeps to the last week (then any day, if nothing came). Not for prices or
    /// weather, whose pages are updated in place.
    static let newsWords = try! NSRegularExpression(pattern:
        "\\b(news|breaking|headlines?|latest|announced|tonight|this (morning|afternoon|evening))\\b", options: [.caseInsensitive])

    static func matches(_ re: NSRegularExpression, _ text: String) -> Bool {
        re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    public static func isFresh(_ query: String) -> Bool { matches(freshWords, query) }

    /// Three results and each page's publish date. The service's own written answer is off (the model on the phone
    /// writes it) and the depth is "fast": both save waiting, at the same price. A question about now (`recent`)
    /// keeps to the last day, and one about markets uses the finance search: asked for the Nasdaq on a Monday
    /// evening, the plain search gave the previous Friday's close (Android Fold8, 14 Dec 2026).
    public static func request(query: String, key: String) -> URLRequest {
        request(query: query, key: key, recent: isFresh(query))
    }

    public static func request(query: String, key: String, recent: Bool) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let words = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(longestQuery))
        var body: [String: Any] = ["query": words, "search_depth": "fast", "max_results": 3, "include_answer": false,
                                   "include_published_date": true]
        if recent { body["time_range"] = "day" }
        if matches(marketWords, words) { body["topic"] = "finance" }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// Brave's question: the words, any country, and the smallest amount of text it offers that still covers a few
    /// pages. A POST, so the search words are not part of the address.
    public static func braveRequest(query: String, key: String, recent: Bool) -> URLRequest {
        var request = URLRequest(url: braveEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(key, forHTTPHeaderField: "X-Subscription-Token")
        // At most 75 words, by the service's rules.
        let words = query.split(whereSeparator: \.isWhitespace).prefix(75).joined(separator: " ")
        var body: [String: Any] = ["q": String(words.prefix(longestQuery)), "country": "ALL", "maximum_number_of_tokens": 2048]
        if recent { body["freshness"] = "pw" }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// The first three pages with text, each with the passages Brave chose from it and the page's date.
    public static func readBrave(status: Int, body: Data) throws -> WebAnswer {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        guard status == 200 else {
            let code = (json?["error"] as? [String: Any])?["code"] as? String ?? ""
            switch code {
            case "SUBSCRIPTION_TOKEN_INVALID", "SUBSCRIPTION_NOT_FOUND", "OPTION_NOT_IN_PLAN", "RESOURCE_NOT_ALLOWED": throw Failure.keyRefused
            case "QUOTA_LIMITED", "USAGE_LIMIT_EXCEEDED", "CREDIT_EXHAUSTED": throw Failure.limitReached
            case "RATE_LIMITED": throw Failure.busy
            default: break
            }
            switch status {
            case 401, 403: throw Failure.keyRefused
            case 402: throw Failure.limitReached
            case 429: throw Failure.busy
            default: throw Failure.service(status)
            }
        }
        guard let json else { throw Failure.unreadable }
        let pages = ((json["grounding"] as? [String: Any])?["generic"] as? [[String: Any]]) ?? []
        let sources = (json["sources"] as? [String: Any]) ?? [:]
        let results = pages.compactMap { page -> WebResult? in
            let text = ((page["snippets"] as? [String]) ?? []).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let url = (page["url"] as? String) ?? ""
            let age = ((sources[url] as? [String: Any])?["age"] as? [Any]) ?? []
            return WebResult(title: (page["title"] as? String) ?? "", url: url, text: text,
                             date: age.count > 1 ? (age[1] as? String) ?? "" : "")
        }
        return WebAnswer(answer: "", results: Array(results.prefix(3)))
    }

    public static func read(status: Int, body: Data) throws -> WebAnswer {
        switch status {
        case 200: break
        case 401, 403: throw Failure.keyRefused
        case 429, 432, 433: throw Failure.limitReached
        default: throw Failure.service(status)
        }
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { throw Failure.unreadable }
        let results = ((json["results"] as? [[String: Any]]) ?? []).compactMap { item -> WebResult? in
            guard let text = item["content"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return WebResult(title: (item["title"] as? String) ?? "", url: (item["url"] as? String) ?? "", text: text,
                             date: (item["published_date"] as? String) ?? "")
        }
        return WebAnswer(answer: (json["answer"] as? String) ?? "", results: results)
    }

    /// The tool result the model reads: the service's answer, then each page with its address, so the reply can
    /// say where a fact came from.
    /// With `today` ("Monday 2026-12-14") the model is told to say how old the results are.
    public static func forModel(query: String, answer: WebAnswer, today: String? = nil) -> String {
        if answer.answer.isEmpty && answer.results.isEmpty {
            return "The web search for \"\(query)\" found nothing. Tell the user, and answer from what you know if you can."
        }
        var out = "Web search results for \"\(query)\" (from the internet, may be incomplete):\n"
        if !answer.answer.isEmpty { out += "Summary: \(answer.answer)\n" }
        for (i, r) in answer.results.enumerated() {
            let text = r.text.count > extractChars ? String(r.text.prefix(extractChars)) + "..." : r.text
            out += "[\(i + 1)] \(r.title) (\(r.url)\(r.date.isEmpty ? "" : ", published " + r.date)): \(text)\n"
        }
        if let today { out += "Today is \(today). If these results are from an earlier day, say which day the numbers are from. " }
        out += "Answer the user's question from these results and name the sources you used."
        return out
    }

    /// The short line shown in the chat under the reply, with the service and its time when given.
    public static func shown(query: String, answer: WebAnswer, service: WebSearchService? = nil, seconds: Double? = nil) -> String {
        let hosts = answer.results.compactMap { URL(string: $0.url)?.host?.replacingOccurrences(of: "www.", with: "") }
        let from = hosts.isEmpty ? "" : ": " + hosts.prefix(3).joined(separator: ", ")
        var by = ""
        if let service, let seconds { by = String(format: " (%@, %.1f s)", service.name, seconds) }
        return "Searched the web for \"\(query)\"\(from)\(by)"
    }

    /// Runs one search. Network errors become `Failure.offline` or `.noAnswer`.
    public static func search(query: String, key: String, session: URLSession = .shared) async throws -> WebAnswer {
        if WebSearchService(key: key) == .brave {
            let news = matches(newsWords, query)
            let found = try await search(braveRequest(query: query, key: key, recent: news), session: session, reading: { try readBrave(status: $0, body: $1) })
            guard news && found.results.isEmpty else { return found }
            return try await search(braveRequest(query: query, key: key, recent: false), session: session, reading: { try readBrave(status: $0, body: $1) })
        }
        let recent = isFresh(query)
        let first = try await search(request(query: query, key: key, recent: recent), session: session)
        // Nothing from the last day: any day, with the dates shown, beats no answer.
        if recent && first.answer.isEmpty && first.results.isEmpty {
            return try await search(request(query: query, key: key, recent: false), session: session)
        }
        return first
    }

    static func search(_ request: URLRequest, session: URLSession,
                       reading: (Int, Data) throws -> WebAnswer = { try read(status: $0, body: $1) }) async throws -> WebAnswer {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw NetCore.noConnection(error) ? Failure.offline : Failure.noAnswer
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return try reading(status, data)
    }
}
