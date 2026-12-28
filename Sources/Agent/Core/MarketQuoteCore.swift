import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Live price of an index, stock, crypto coin or currency (Yahoo Finance's public chart data, no key). Web search
/// pages lag by hours or days: asked for the Nasdaq on a Monday evening, the search gave Friday's close (Android
/// Fold8, 14 Dec 2026), while this gave the level of that minute. Offered with web search only (the user chose to let
/// the app go online), and a request carries only the symbol. Mirrors `MarketQuote.java` on Android.
public enum MarketQuoteCore {
    /// Common names the model or the user says, to the data's symbols.
    public static let names: [String: String] = [
        "nasdaq 100": "^NDX", "nasdaq-100": "^NDX", "ndx": "^NDX", "nasdaq composite": "^IXIC", "nasdaq": "^IXIC",
        // The model writes the company's symbol when asked for the index (16 Dec 2026); the company goes by its name.
        "ndaq": "^IXIC", "nasdaq inc": "NDAQ", "nasdaq, inc.": "NDAQ", "nasdaq inc.": "NDAQ",
        "dow jones": "^DJI", "dow": "^DJI", "s&p 500": "^GSPC", "s&p500": "^GSPC", "s&p": "^GSPC", "sp500": "^GSPC",
        "russell 2000": "^RUT", "vix": "^VIX", "dax": "^GDAXI", "ftse 100": "^FTSE", "ftse": "^FTSE", "cac 40": "^FCHI",
        "euro stoxx 50": "^STOXX50E", "nikkei": "^N225", "hang seng": "^HSI", "omx helsinki 25": "^OMXH25",
        "omxh25": "^OMXH25", "omx helsinki": "^OMXH25", "omx stockholm 30": "^OMX", "omxs30": "^OMX",
        "bitcoin": "BTC-USD", "btc": "BTC-USD", "ethereum": "ETH-USD", "eth": "ETH-USD", "solana": "SOL-USD",
        "gold": "GC=F", "silver": "SI=F", "oil": "CL=F", "crude oil": "CL=F", "brent": "BZ=F", "natural gas": "NG=F",
        "eur/usd": "EURUSD=X", "euro": "EURUSD=X", "eurusd": "EURUSD=X", "usd/jpy": "JPY=X", "gbp/usd": "GBPUSD=X",
        "us 10 year": "^TNX",
    ]

    public struct Quote: Equatable, Sendable {
        public var symbol: String
        public var name: String
        public var currency: String
        public var price: Double
        public var previousClose: Double?
        public var time: Date
    }

    public enum Failure: Error, Equatable { case notFound, offline, noAnswer, unreadable }

    /// The symbol for what was asked, or nil when it needs the data's own search.
    public static func symbol(for asked: String) -> String? {
        var a = asked.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        a = a.replacingOccurrences(of: #"\s+(index|price|today|now|quote|stock)\b"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if let s = names[a] { return s }
        let raw = asked.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.range(of: #"^[\^A-Za-z0-9.=\-]{1,12}$"#, options: .regularExpression) != nil,
           // "apple" and "Apple" are names, "AAPL" is a symbol.
           raw.range(of: #"^(?=.*[a-z])[A-Za-z]{4,}$"#, options: .regularExpression) == nil {
            return raw.uppercased()
        }
        return nil
    }

    public static func readChart(_ data: Data) throws -> Quote {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let chart = json["chart"] as? [String: Any], let results = chart["result"] as? [[String: Any]],
              let meta = results.first?["meta"] as? [String: Any],
              let price = (meta["regularMarketPrice"] as? NSNumber)?.doubleValue,
              // A price without its time is refused: stamping it "now" would pass an old price off as current.
              let t = (meta["regularMarketTime"] as? NSNumber)?.doubleValue, t > 0 else { throw Failure.unreadable }
        let symbol = meta["symbol"] as? String ?? ""
        let name = (meta["shortName"] as? String) ?? (meta["longName"] as? String) ?? symbol
        let prev = ((meta["previousClose"] ?? meta["chartPreviousClose"]) as? NSNumber)?.doubleValue
        return Quote(symbol: symbol, name: name, currency: meta["currency"] as? String ?? "", price: price,
                     previousClose: prev, time: Date(timeIntervalSince1970: t))
    }

    static func number(_ v: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        let digits = abs(v) >= 100 ? 2 : 4
        f.minimumFractionDigits = digits
        f.maximumFractionDigits = digits
        return f.string(from: NSNumber(value: v)) ?? String(v)
    }

    static func stamp(_ d: Date, _ tz: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "EEEE yyyy-MM-dd HH:mm zzz"
        return f.string(from: d)
    }

    /// The tool message: price, its time in the phone's zone, the change since the previous close.
    public static func forModel(_ q: Quote, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var out = "Live quote (Yahoo Finance) for \(q.name) (\(q.symbol)): \(number(q.price))"
            + (q.currency.isEmpty ? "" : " \(q.currency)") + ", as of \(stamp(q.time, timeZone))."
        if let prev = q.previousClose, prev > 0 {
            let ch = q.price - prev
            out += " Previous close \(number(prev)), change \(ch >= 0 ? "+" : "")\(number(ch))"
                + String(format: " (%+.2f%%).", 100 * ch / prev)
        }
        return out + " It is now \(stamp(now, timeZone)). Give the user this price and the time it is from."
    }

    public static func shown(_ q: Quote, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm"
        let pct = (q.previousClose ?? 0) > 0 ? String(format: " (%+.2f%%)", 100 * (q.price - q.previousClose!) / q.previousClose!) : ""
        return "📈 \(q.name) \(number(q.price))\(pct) at \(f.string(from: q.time))"
    }

    private static func get(_ url: URL, session: URLSession) async throws -> Data {
        var r = URLRequest(url: url)
        r.timeoutInterval = 10
        r.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: r) } catch { throw NetCore.noConnection(error) ? Failure.offline : Failure.noAnswer }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.notFound }
        return data
    }

    /// The symbol of the best match in the data's own search, or nil.
    private static func search(_ asked: String, session: URLSession) async throws -> String? {
        var c = URLComponents(string: "https://query2.finance.yahoo.com/v1/finance/search")!
        c.queryItems = [URLQueryItem(name: "quotesCount", value: "1"), URLQueryItem(name: "newsCount", value: "0"),
                        URLQueryItem(name: "q", value: asked)]
        let json = (try? JSONSerialization.jsonObject(with: try await get(c.url!, session: session))) as? [String: Any]
        return ((json?["quotes"] as? [[String: Any]])?.first?["symbol"]) as? String
    }

    private static func chart(_ symbol: String, session: URLSession) async throws -> Quote {
        guard let enc = symbol.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._"))),
              let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(enc)?range=1d&interval=5m") else {
            throw Failure.notFound
        }
        return try readChart(try await get(url, session: session))
    }

    /// One lookup over the network.
    public static func quote(_ asked: String, session: URLSession = .shared) async throws -> Quote {
        let guessed = symbol(for: asked)
        if let guessed {
            do { return try await chart(guessed, session: session) } catch Failure.notFound {}   // a name after all, such as "NOKIA"
        }
        guard let found = try await search(asked, session: session), found != guessed else { throw Failure.notFound }
        return try await chart(found, session: session)
    }
}
