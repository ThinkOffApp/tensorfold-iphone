import Foundation

/// Google Calendar, read-only (the `calendar.readonly` scope, a sensitive scope: Google's consent screen must list
/// it, no security assessment). Tool arguments, the date defaults, Calendar API v3 parsing and the texts the model
/// reads. The same tool names, arguments, limits and texts as CalendarCore.java on Android.
/// Only the dates, the optional search words and an event id leave the phone, straight to Google.
public enum CalendarCore {
    public static let scope = "https://www.googleapis.com/auth/calendar.readonly"
    public static let title = "Google Calendar"
    public static let apiBase = "https://www.googleapis.com/calendar/v3/calendars/primary"

    public static let maxEvents = 10
    /// calendar_events without `to`: this many days after `from` (today by default), that day included.
    public static let defaultDays = 7
    /// The longest range one call looks at, so a wrong year does not ask Google for a decade.
    public static let maxDays = 366
    public static let longestQuery = 200
    public static let maxDescriptionChars = 2400

    public static let toolNames: Set<String> = ["calendar_events", "calendar_read"]

    /// The tool lines the model reads while Google Calendar is connected (and Premium is active).
    public static let toolLines = "\ncalendar_events: from, to, q (all optional; dates YYYY-MM-DD, default today to 7 days ahead; "
        + "the user's Google Calendar, read-only)\n"
        + "calendar_read: id (one event's description, attendee count and link, by its id from calendar_events; read-only)"

    // MARK: - Arguments

    /// A calendar_events call: the first and the last day (both included, YYYY-MM-DD) and the search words ("" = all).
    public struct Request: Equatable, Sendable {
        public let from: String
        public let to: String
        public let query: String

        public init(from: String, to: String, query: String) {
            self.from = from
            self.to = to
            self.query = query
        }
    }

    /// The calendar_events arguments. `today` is the phone's date (YYYY-MM-DD, in its own time zone).
    public static func request(from: String, to: String, q: String, today: String) -> Result<Request, AgentToolsCore.ValidationError> {
        let fromText = from.trimmingCharacters(in: .whitespacesAndNewlines)
        let toText = to.trimmingCharacters(in: .whitespacesAndNewlines)
        let first: String
        if fromText.isEmpty {
            first = today
        } else if let d = day(fromText, today: today) {
            first = d
        } else {
            return .failure(AgentToolsCore.ValidationError("the from date is not a date (use YYYY-MM-DD)"))
        }
        var last: String
        if toText.isEmpty {
            last = addDays(first, defaultDays)
        } else if let d = day(toText, today: today) {
            last = d
        } else {
            return .failure(AgentToolsCore.ValidationError("the to date is not a date (use YYYY-MM-DD)"))
        }
        if last < first { last = first }
        let longest = addDays(first, maxDays)
        if last > longest { last = longest }
        let words = q.trimmingCharacters(in: .whitespacesAndNewlines)
        return .success(Request(from: first, to: last, query: String(words.prefix(longestQuery))))
    }

    /// A date the model wrote: YYYY-MM-DD (a time after it is ignored), "today" or "tomorrow". Nil if none.
    public static func day(_ raw: String, today: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t == "today" { return today }
        if t == "tomorrow" { return addDays(today, 1) }
        let chars = Array(t)
        guard chars.count >= 10 else { return nil }
        if chars.count > 10, chars[10] != "t", chars[10] != " " { return nil }
        let head = String(chars[0..<10])
        return ymd(head) == nil ? nil : head
    }

    /// An event id from calendar_events: letters, digits, '_' and '-' (a repeating event's instance has
    /// "_20261219T100000Z", an invitation from Outlook has about 180), at most 1024 as at Google. Nil if none or longer:
    /// a cut id names no event.
    public static func eventId(_ raw: String) -> String? {
        let t = String(raw.filter { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "_" || $0 == "-" })
        return t.isEmpty || t.count > 1024 ? nil : t
    }

    // MARK: - Days (YYYY-MM-DD, no time zone: the same on both phones)

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private static func ymd(_ s: String) -> DateComponents? {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        let comps = DateComponents(year: y, month: m, day: d)
        guard let date = utc.date(from: comps) else { return nil }
        let back = utc.dateComponents([.year, .month, .day], from: date)
        guard back.year == y, back.month == m, back.day == d else { return nil }
        return comps
    }

    private static func format(_ date: Date) -> String {
        let c = utc.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func addDays(_ day: String, _ n: Int) -> String {
        guard let comps = ymd(day), let date = utc.date(from: comps),
              let moved = utc.date(byAdding: .day, value: n, to: date) else { return day }
        return format(moved)
    }

    /// "Mon".."Sun".
    public static func weekday(_ day: String) -> String {
        guard let comps = ymd(day), let date = utc.date(from: comps) else { return "" }
        let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return names[(utc.component(.weekday, from: date) - 1 + 7) % 7]
    }

    /// The phone's date now.
    public static func today(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        let d = c.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0)
    }

    /// The start of `day` in `timeZone`, as RFC 3339 for timeMin/timeMax ("2026-12-19T00:00:00+01:00", "Z" for UTC).
    public static func timeBound(day: String, timeZone: TimeZone) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        guard let comps = ymd(day), let start = c.date(from: comps) else { return day + "T00:00:00Z" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = c
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        return f.string(from: start)
    }

    // MARK: - Events

    /// An event's start or end: its day, and its time of day ("10:00") unless it lasts all day.
    public struct Moment: Equatable, Sendable {
        public let day: String
        public let clock: String?

        public init(day: String, clock: String?) {
            self.day = day
            self.clock = clock
        }
    }

    /// Calendar's `dateTime` ("2026-12-19T10:00:00+01:00", already in the zone asked for) or all-day `date`.
    public static func moment(dateTime: String?, date: String?) -> Moment? {
        if let dt = dateTime, dt.count >= 16 {
            let chars = Array(dt)
            let d = String(chars[0..<10]), clock = String(chars[11..<16])
            if ymd(d) != nil, chars[10] == "T", chars[13] == ":" { return Moment(day: d, clock: clock) }
        }
        if let d = date, ymd(String(d.prefix(10))) != nil { return Moment(day: String(d.prefix(10)), clock: nil) }
        return nil
    }

    /// "Sat 2026-12-19 10:00-11:00", "Sat 2026-12-19, all day", "Sat 2026-12-19 to Mon 2026-12-21, all day".
    public static func when(start: Moment, end: Moment?) -> String {
        let first = "\(weekday(start.day)) \(start.day)"
        guard let clock = start.clock else {
            // An all-day event's end is the day after its last.
            let last = end.map { addDays($0.day, -1) } ?? start.day
            return last > start.day ? "\(first) to \(weekday(last)) \(last), all day" : "\(first), all day"
        }
        guard let end, let endClock = end.clock else { return "\(first) \(clock)" }
        if end.day == start.day { return "\(first) \(clock)-\(endClock)" }
        return "\(first) \(clock) to \(weekday(end.day)) \(end.day) \(endClock)"
    }

    public struct Event: Equatable, Sendable {
        public let id: String
        public let title: String
        public let start: Moment
        public let end: Moment?
        public let location: String

        public init(id: String, title: String, start: Moment, end: Moment?, location: String) {
            self.id = id
            self.title = title
            self.start = start
            self.end = end
            self.location = location
        }
    }

    public struct Detail: Equatable, Sendable {
        public let event: Event
        public let description: String
        public let attendees: Int
        public let link: String

        public init(event: Event, description: String, attendees: Int, link: String) {
            self.event = event
            self.description = description
            self.attendees = attendees
            self.link = link
        }
    }

    private static func event(_ obj: [String: Any]) -> Event? {
        guard let id = obj["id"] as? String, !id.isEmpty else { return nil }
        let s = obj["start"] as? [String: Any], e = obj["end"] as? [String: Any]
        guard let start = moment(dateTime: s?["dateTime"] as? String, date: s?["date"] as? String) else { return nil }
        let title = GmailCore.compact((obj["summary"] as? String) ?? "", limit: 120)
        return Event(id: id, title: title.isEmpty ? "(no title)" : title, start: start,
                     end: moment(dateTime: e?["dateTime"] as? String, date: e?["date"] as? String),
                     location: GmailCore.compact((obj["location"] as? String) ?? "", limit: 100))
    }

    /// events.list: up to maxEvents events. Nil when the answer is not Calendar's.
    public static func parseEvents(_ data: Data) -> [Event]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let items = obj["items"] as? [[String: Any]] ?? []
        return Array(items.compactMap(event).prefix(maxEvents))
    }

    /// events.get. Attendees are only counted: their addresses never reach the model.
    public static func parseDetail(_ data: Data) -> Detail? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let e = event(obj) else { return nil }
        return Detail(event: e, description: descriptionText(obj["description"] as? String ?? ""),
                      attendees: (obj["attendees"] as? [Any])?.count ?? 0, link: obj["htmlLink"] as? String ?? "")
    }

    /// Calendar descriptions are often HTML (links, line breaks): as plain text, at most maxDescriptionChars.
    public static func descriptionText(_ raw: String) -> String {
        let looksHTML = raw.range(of: "<[a-zA-Z/][^>]*>", options: .regularExpression) != nil
        return GmailCore.compactMultiline(looksHTML ? GmailCore.stripHTML(raw) : raw, limit: maxDescriptionChars)
    }

    // MARK: - Texts (the same on Android)

    public static func formatEvents(_ request: Request, _ events: [Event]) -> String {
        let matching = request.query.isEmpty ? "" : " matching \"\(request.query)\""
        let range = "from \(request.from) to \(request.to)"
        if events.isEmpty { return "No Google Calendar events\(matching) \(range)." }
        let count = events.count >= maxEvents ? "first \(maxEvents) events" : "\(events.count) \(events.count == 1 ? "event" : "events")"
        var lines = ["Google Calendar events\(matching) \(range) (\(count)):"]
        for (i, e) in events.enumerated() {
            lines.append("\(i + 1). [id=\(e.id)] When: \(when(start: e.start, end: e.end)) | Title: \(e.title)"
                         + (e.location.isEmpty ? "" : " | Where: \(e.location)"))
        }
        lines.append("Call calendar_read with an id for the description, attendee count and link.")
        return lines.joined(separator: "\n")
    }

    public static func formatDetail(_ d: Detail) -> String {
        var lines = ["Event [id=\(d.event.id)]", "Title: \(d.event.title)", "When: \(when(start: d.event.start, end: d.event.end))"]
        if !d.event.location.isEmpty { lines.append("Where: \(d.event.location)") }
        lines.append("Attendees: \(d.attendees)")
        if !d.link.isEmpty { lines.append("Link: \(d.link)") }
        lines.append("")
        lines.append(d.description.isEmpty ? "(no description)" : d.description)
        return lines.joined(separator: "\n")
    }

    /// The line under the reply in chat.
    public static func shownEvents(count: Int, query: String) -> String {
        "📅 Calendar: \(count) \(count == 1 ? "event" : "events")" + (query.isEmpty ? "" : " for \"\(GmailCore.compact(query, limit: 60))\"")
    }

    public static func shownRead(title: String) -> String {
        "📅 Read event: \(GmailCore.compact(title, limit: 80))"
    }

    // MARK: - Network (straight to Google with the user's token)

    public static func listEvents(accessToken: String, request: Request, timeZone: TimeZone = .current) async throws -> [Event] {
        var pairs = [
            ("singleEvents", "true"),
            ("orderBy", "startTime"),
            ("maxResults", String(maxEvents)),
            ("timeMin", timeBound(day: request.from, timeZone: timeZone)),
            ("timeMax", timeBound(day: addDays(request.to, 1), timeZone: timeZone)),
            ("timeZone", timeZone.identifier),
            ("fields", "items(id,summary,location,start,end)"),
        ]
        if !request.query.isEmpty { pairs.append(("q", request.query)) }
        let data = try await GoogleHTTP.get("\(apiBase)/events?" + GoogleScopes.query(pairs), token: accessToken, service: .calendar)
        guard let events = parseEvents(data) else { throw GoogleFailure.badResponse(.calendar) }
        return events
    }

    public static func readEvent(accessToken: String, id: String, timeZone: TimeZone = .current) async throws -> Detail {
        guard let safe = eventId(id) else { throw GoogleFailure.notFound(.calendar) }
        let query = GoogleScopes.query([
            ("timeZone", timeZone.identifier),
            ("fields", "id,summary,location,description,start,end,htmlLink,attendees(responseStatus)"),
        ])
        let data = try await GoogleHTTP.get("\(apiBase)/events/\(safe)?" + query, token: accessToken, service: .calendar)
        guard let detail = parseDetail(data) else { throw GoogleFailure.badResponse(.calendar) }
        return detail
    }

    /// The account's address: the primary calendar's id. Shown in Settings only, never logged.
    public static func fetchAccountEmail(accessToken: String) async throws -> String {
        let data = try await GoogleHTTP.get("\(apiBase)?fields=id", token: accessToken, service: .calendar, timeout: 15)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? String, id.contains("@") else { throw GoogleFailure.badResponse(.calendar) }
        return id
    }
}
