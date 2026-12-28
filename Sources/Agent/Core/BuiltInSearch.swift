import Foundation

/// Web search without a key of one's own (26 Dec 2026): the search words go through LocalFrontier's server to
/// Brave, paid by us. 10 searches on the free day (BridgeDay), 300 a month with Premium, never in a testing version. A
/// saved Brave or Tavily key always comes first. Only the private chat on this phone may use it: Brave's terms let us
/// pass the search to nobody else, so Connect, rooms and other phones search with the user's own key or not at all.
///
/// The request, the answer and every line about it are here, tested without a network. The agreement with the server
/// and with Android is the "built-in web search" contract; BuiltInSearchStore keeps the switch and the count.
enum BuiltInSearch {
    static let base = URL(string: "https://premium.localfrontier.app")!
    static let dayLimit = 10, monthLimit = 300
    /// False until the server at `base` answers (it had no address on 28 Dec 2026): nothing is offered, sold or promised with it.
    static let serverLive = false

    enum Plan: String, Codable { case premium, day }

    /// How many searches are used, as the server last said. `resets`: the end of the paid month, nil on the free day.
    struct Count: Codable, Equatable {
        var plan: Plan
        var used: Int
        var limit: Int
        var resets: Date?
        var left: Int { max(0, limit - used) }
    }

    enum Source { case own, builtIn, none }

    /// Which search a question uses. `privateChat`: false for a room, Group mode, Connect and other phones.
    static func source(ownKey: Bool, privateChat: Bool, on: Bool) -> Source {
        ownKey ? .own : privateChat && on ? .builtIn : .none
    }

    /// Nothing is offered to a tester, nor before the App Store has shown the subscription for sale on this phone.
    static func offered(tester: Bool, storeShown: Bool) -> Bool { !tester && storeShown }

    enum Failure: Error, Equatable {
        /// The proof is missing or was not accepted.
        case proof
        /// No running subscription, or the free day is over.
        case ended
        case testing
        case usedUp(Count?)
        case slow
        case unavailable
        case offline
        case noAnswer
        case unreadable
    }

    /// The server counts each paid period by its end. `paidUntil` is that end as the App Store last said: another one, later
    /// (renewed early) or sooner (another Apple Account), has its own count. The server leaves out fractions of a second.
    private static func samePeriod(_ resets: Date, _ paidUntil: Date?) -> Bool {
        paidUntil.map { abs($0.timeIntervalSince(resets)) <= 60 } ?? true
    }

    /// The server said before that nothing is left in this period: the same answer again, and the words stay on the phone.
    static func spent(_ count: Count?, plan: Plan, paidUntil: Date?, now: Date = Date()) -> Failure? {
        guard let count, count.plan == plan, count.left == 0 else { return nil }
        if plan == .premium {
            guard let resets = count.resets, resets > now, samePeriod(resets, paidUntil) else { return nil }
        }
        return .usedUp(count)
    }

    // MARK: Request and answer

    /// The words, whether they ask for news, the plan and its proof. Nothing else goes along: no chat, no name, no id of
    /// the app's own.
    static func request(query: String, plan: Plan, proof: String, base: URL = base) -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent("v1/search"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15   // the server may ask Brave twice
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Without these two iOS adds the app's build, the system version and the phone's language.
        request.setValue("LocalFrontier", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        var words = String(query.split(whereSeparator: \.isWhitespace).prefix(75).joined(separator: " ").prefix(WebSearchCore.longestQuery))
        while words.utf16.count > WebSearchCore.longestQuery { words.removeLast() }   // the server counts an emoji as two or more
        let body: [String: Any] = ["q": words, "news": WebSearchCore.matches(WebSearchCore.newsWords, words), "platform": "ios",
                                   "plan": plan.rawValue, "proof": proof]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    static func read(status: Int, body: Data, plan: Plan) throws -> (answer: WebAnswer, count: Count?) {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        guard status == 200 else {
            switch json?["error"] as? String {
            case "proof": throw Failure.proof
            case "ended": throw Failure.ended
            case "testing": throw Failure.testing
            case "used_up": throw Failure.usedUp(count(json, plan))
            case "slow": throw Failure.slow
            default: throw Failure.unavailable
            }
        }
        guard json?["grounding"] is [String: Any] else { throw Failure.unreadable }
        return (try WebSearchCore.readBrave(status: 200, body: body), count(json, plan))
    }

    private static func count(_ json: [String: Any]?, _ plan: Plan) -> Count? {
        guard let used = json?["used"] as? Int, let limit = json?["limit"] as? Int else { return nil }
        return Count(plan: plan, used: used, limit: limit, resets: (json?["resets"] as? String).flatMap(date))
    }

    /// "2027-01-26T10:00:00Z", with or without fractions of a second.
    static func date(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: text)
    }

    /// Keeps nothing on the phone: no cache, no cookies.
    private static let quiet: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpShouldSetCookies = false
        return URLSession(configuration: c)
    }()

    /// The words and the proof go to our server and nowhere else: a redirect is not followed, it is an answer without a search.
    private final class StayHere: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    static func search(query: String, plan: Plan, proof: String, base: URL = base,
                       session: URLSession? = nil) async throws -> (answer: WebAnswer, count: Count?) {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await (session ?? quiet).data(for: request(query: query, plan: plan, proof: proof, base: base), delegate: StayHere())
        } catch {
            throw NetCore.noConnection(error) ? Failure.offline : Failure.noAnswer
        }
        return try read(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data, plan: plan)
    }

    // MARK: Words

    /// The line in the chat under the reply. Site names only: what the pages said is the model's to read, not the chat's to
    /// keep (Brave's terms).
    static func shown(query: String, answer: WebAnswer, count: Count?, seconds: Double) -> String {
        WebSearchCore.shown(query: query, answer: answer, service: .brave, seconds: seconds) + (count.map { ", \($0.left) of \($0.limit) left" } ?? "")
    }

    private static let again = "Web search works again with Premium or with your own Brave or Tavily key"

    /// Why there was no search, in one line for the user and the model.
    static func line(_ failure: Failure, plan: Plan, timeZone: TimeZone = .current) -> String {
        switch failure {
        case .ended: return (plan == .day ? "Your free day is over. " : "Premium has ended. ") + again
        case .usedUp(let count):
            guard plan == .premium else { return "The \(count?.limit ?? dayLimit) web searches of the free day are used. " + again }
            return "The \(count?.limit ?? monthLimit) web searches of this month are used. They come back "
                + (count?.resets.map { "on " + day($0, timeZone) } ?? "next month") + "; your own Brave or Tavily key works now"
        case .proof: return plan == .premium ? "The App Store could not confirm your subscription on this phone. Open Premium in Settings and tap Restore purchases"
            : "The App Store could not confirm this app just now. Try the web search again later"
        case .testing: return "Built-in web search does not work in a testing version. Your own Brave or Tavily key does"
        case .slow: return "Too many web searches in a short time. Try again in a minute"
        case .unavailable: return "Web search is not available just now. Try again later"
        case .offline: return "No web search: this phone has no connection"
        case .noAnswer: return "The web search did not answer. Try again in a moment"
        case .unreadable: return "The answer of the web search could not be read"
        }
    }

    /// Only Premium helps: the app opens its screen.
    static func asksForPremium(_ failure: Failure, plan: Plan) -> Bool {
        switch failure {
        case .ended: return true
        case .usedUp: return plan == .day
        default: return false
        }
    }

    static func outcome(_ failure: Failure, plan: Plan) -> AgentToolsCore.ToolOutcome {
        let line = line(failure, plan: plan)
        return AgentToolsCore.ToolOutcome(forModel: "Not done: \(line). Tell the user this in one sentence.", shown: "🌐 \(line).", needsAnswer: true)
    }

    /// What is left, for the Web search screen. A count of another plan or period, or of a month that has passed, says nothing.
    static func countLine(plan: Plan, dayStarted: Bool, count: Count?, paidUntil: Date?, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let known = count.flatMap { c in
            c.plan == plan && (c.resets.map { $0 > now && (plan == .day || samePeriod($0, paidUntil)) } ?? true) ? c : nil
        }
        switch plan {
        case .premium:
            guard let known else { return "\(monthLimit) searches a month with Premium." }
            guard known.left > 0 else {
                return "The \(known.limit) searches of this month are used. They come back " + (known.resets.map { "on " + day($0, timeZone) } ?? "next month") + "."
            }
            return "\(known.left) of \(known.limit) searches left" + (known.resets.map { " until " + day($0, timeZone) } ?? " this month") + "."
        case .day:
            if let known, known.left == 0 { return "The \(known.limit) searches of the free day are used." }
            guard dayStarted else { return "\(dayLimit) searches on the free day, \(monthLimit) a month with Premium." }
            return "\(known?.left ?? dayLimit) of \(known?.limit ?? dayLimit) searches left on the free day."
        }
    }

    private static func day(_ date: Date, _ timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "d MMMM"
        return f.string(from: date)
    }
}
