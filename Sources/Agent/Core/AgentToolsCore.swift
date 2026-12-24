import Foundation

/// Compact, low-token agent tool definitions, parser, streaming filter, and local notes store.
/// Mirrors `AgentTools.java` on Android (same compact prompt wording measured on Mac on 10 Dec 2026)
/// and adds `run_shortcut` on iPhone so any user Shortcut becomes an available task without bloating prefill.
public enum AgentToolsCore {
    /// UserDefaults key controlling whether agent tools are enabled (on by default).
    public static let defaultsKey = "tf.agentTools.enabled"

    public static var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: defaultsKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: defaultsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: defaultsKey)
        }
    }

    /// Compact tool instructions appended to the system message.
    /// Keep wording short — every token adds to first-turn prefill latency on phone.
    /// `webSearch` adds the `web_search` line; it is true only when the user has entered a search key.
    /// True in builds with the phone's location tools (SENSORS_ENABLED): set once by ChatSession before the first prompt.
    nonisolated(unsafe) public static var placeToolsOn = false
    /// The phone has the Caramel voice, so the model can change how it speaks. Set like placeToolsOn.
    nonisolated(unsafe) public static var moodsOn = false
    /// The location tools; they wait for a location fix, so the chat runs them after the turn, like web search.
    public static let placeToolNames: Set<String> = ["where_am_i", "save_place", "find_place", "remind_at_place"]

    public static func systemBlock(now: Date = Date(), timeZone: TimeZone = .current, webSearch: Bool = false,
                                   places: Bool = placeToolsOn, gmail: Bool = false,
                                   calendar: Bool = false, drive: Bool = false, outlook: Bool = false, slack: Bool = false,
                                   pendant: Bool = false) -> String {
        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: "en_US_POSIX")
        dayFmt.timeZone = timeZone
        dayFmt.dateFormat = "EEEE yyyy-MM-dd"

        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "en_US_POSIX")
        timeFmt.timeZone = timeZone
        // With the zone: without one Qwen read "21:05" as UTC (Android Fold8, 14 Dec 2026).
        timeFmt.dateFormat = "HH:mm zzz '(UTC'xxx')'"

        return "Today is \(dayFmt.string(from: now)), the time is \(timeFmt.string(from: now)). "
            + "Use a tool only when the request needs one.\n"
            + "To use a tool, reply only with a call like this:\n"
            + "<tool_call>\n<function=set_timer>\n<parameter=minutes>\n10\n</parameter>\n</function>\n</tool_call>\n"
            + "Tools and their parameters:\n"
            + "set_timer: minutes\n"
            + "set_alarm: time (HH:MM)\n"
            + "add_event: title, start (YYYY-MM-DD HH:MM), minutes (optional)\n"
            + "send_message: to, text (the user taps Send)\n"
            + "save_note: text (a fact to remember)\n"
            + "search_notes: query\n"
            + "change_setting: name (voice, speak, canvas), value (a voice name, male, female, next, on or off)\n"
            + (moodsOn ? "change_setting also has name mood: normal, happy, excited, serious, thinking, shout or automatic\n" : "")
            + (places ? "where_am_i: none (this phone's place and surroundings now: city, altitude, air pressure, battery; for any question about where it is or what is around it)\nphone_status: none (battery %, charging, thermal state, free/total memory, loaded model, and Wi-Fi speed for this phone and paired phones, plus which phone is best for heavy work)\nsave_place: name (e.g. car, home)\nfind_place: name\n"
                + "remind_at_place: place (saved name or here), text\n" : "")
            + "run_shortcut: name, input (optional)"
            + (webSearch ? "\nweb_search: query (internet, for news or facts you may not know)\n"
                + "market_quote: symbol (live price now: index, stock, crypto, currency, e.g. Nasdaq, AAPL, bitcoin)\n"
                + "These two go online: use them for anything current; never say you are offline." : "\nNo live data here (prices, news, weather): if asked, say so and that Web search can be turned on in Settings.")
            + (slack ? "\n" + SlackCore.tools : "")
            + (gmail ? "\ngmail_search: query (one or two key words to find in the user's Gmail, e.g. \"flight\", \"from:boss\", \"is:unread\"; read-only)\n"
                + "gmail_read: id (read one email's full text by its id from gmail_search; read-only)" : "")
            + (calendar ? CalendarCore.toolLines : "")
            + (drive ? DriveCore.toolLines : "")
            + (outlook ? "\noutlook_search: query (search Outlook mail, e.g. from:alice or invoice; omit for latest 5; read-only)\n"
                + "outlook_read: id (read one Outlook email by its id from outlook_search; read-only)\n"
                + "outlook_calendar: days (upcoming Outlook calendar events for the next N days, default 7, max 30; read-only)" : "")
            + (pendant ? "\n" + PendantHIDCore.toolLines : "")
    }

    public struct Call: Equatable, Sendable {
        public let name: String
        public let args: [String: String]

        public init(name: String, args: [String: String]) {
            self.name = name
            self.args = args
        }

        public func arg(_ key: String) -> String {
            (args[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public struct Parsed: Equatable, Sendable {
        public let text: String
        public let calls: [Call]

        public init(text: String, calls: [Call]) {
            self.text = text
            self.calls = calls
        }
    }

    public struct ToolOutcome: Equatable, Sendable {
        /// Text sent back to the model when a follow-up turn is needed.
        public let forModel: String
        /// Short status line shown under the reply in chat.
        public let shown: String
        /// True when the model must read `forModel` and generate a user-facing answer (e.g. `search_notes`).
        public let needsAnswer: Bool

        public init(forModel: String, shown: String, needsAnswer: Bool) {
            self.forModel = forModel
            self.shown = shown
            self.needsAnswer = needsAnswer
        }

        public static func refused(_ why: String) -> ToolOutcome {
            ToolOutcome(forModel: "Not done: \(why).", shown: "Not done: \(why)", needsAnswer: false)
        }
    }

    public enum ValidatedAction: Equatable, Sendable {
        case setTimer(seconds: Int, label: String)
        case setAlarm(hour: Int, minute: Int, label: String)
        case addEvent(title: String, start: Date, durationMinutes: Int, formattedStart: String)
        case sendMessage(to: String, cleanedNumber: String?, text: String)
        case saveNote(text: String)
        case searchNotes(query: String)
        case runShortcut(name: String, input: String?, url: URL)
        case webSearch(query: String)
        case marketQuote(symbol: String)
        case gmailSearch(query: String)
        case gmailRead(id: String)
        case calendarEvents(CalendarCore.Request)
        case calendarRead(id: String)
        case driveSearch(query: String)
        case driveRead(id: String)
        case outlookSearch(query: String)
        case outlookRead(id: String)
        case outlookCalendar(days: Int)
        case changeSetting(name: String, value: String)
        case whereAmI
        case savePlace(name: String)
        case findPlace(name: String)
        case remindAtPlace(place: String, text: String)
    }

    // Special tokens like <tool_call> may be stripped by the engine decoder, so bare <function=...>
    // and missing leading "<" ("function=NAME>") are both accepted.
    // The end may also be </tool_call> alone or the end of the reply: Qwen4 on the Fold8 wrote
    // "<tool_call>\n<function=read_screen>\n</tool_call>" (18 Dec 2026), and the same forms reach the iPhone.
    private static let blockRegex = try! NSRegularExpression(
        pattern: "(?:<tool_call>\\s*)?<?function=([A-Za-z_]+)>(.*?)(?:</function>(?:\\s*</tool(?:_call)?>)?|</tool(?:_call)?>|\\z)",
        options: [.dotMatchesLineSeparators]
    )
    /// "<tool_call> gmail_search: is:unread </tool_call>": the tool list's own "name: arguments" line, written as the call.
    private static let plainCallRegex = try! NSRegularExpression(
        pattern: "<tool_call>\\s*([a-z_]+)\\s*(?::\\s*([^<]*?))?\\s*</tool(?:_call)?>",
        options: [.dotMatchesLineSeparators]
    )
    /// "<tool_call> =gmail_search <parameter=query> ..." with "function" left out.
    private static let eqCallRegex = try! NSRegularExpression(
        pattern: "<tool_call>\\s*=\\s*([a-z_]+)\\s*>?(.*?)(?:</function>\\s*(?:</tool(?:_call)?>)?|</tool(?:_call)?>|\\z)",
        options: [.dotMatchesLineSeparators]
    )
    /// "<gmail_search>\n<query>\nor seed\n</query>\n</tool>": the tool's name and its arguments written as plain tags
    /// (Qwen4 on the Duo, 20 Dec 2026, read off a tester's screen). Only for a tool the app has.
    private static let nameTagRegex = try! NSRegularExpression(
        pattern: "(?:<tool_call>\\s*)?<([a-z_]+)>(.*?)(?:</\\1>(?:\\s*</tool(?:_call)?>)?|</tool(?:_call)?>|</function>|\\z)",
        options: [.dotMatchesLineSeparators]
    )
    private static let tagPairRegex = try! NSRegularExpression(
        pattern: "<([A-Za-z_]+)>\\s*(.*?)\\s*</\\1>", options: [.dotMatchesLineSeparators])
    private static let looseParamRegex = try! NSRegularExpression(pattern: "<parameter=([A-Za-z_]+)>\\s*([^<]*)", options: [])
    private static let jsonPairRegex = try! NSRegularExpression(
        pattern: "\"([A-Za-z_]+)\"\\s*:\\s*(?:\"([^\"]*)\"|(-?[0-9.]+))", options: [])
    private static let innerNameRegex = try! NSRegularExpression(pattern: "^\\s*<?function=([A-Za-z_]+)>", options: [])
    /// Tools with one argument: a value written without its name ("gmail_search: is:unread") goes to it.
    private static let singleParam: [String: String] = [
        "set_timer": "minutes", "set_alarm": "time", "save_note": "text", "search_notes": "query", "web_search": "query",
        "market_quote": "symbol", "gmail_search": "query", "gmail_read": "id", "calendar_read": "id", "drive_search": "query",
        "drive_read": "id", "outlook_search": "query", "outlook_read": "id", "outlook_calendar": "days", "save_place": "name",
        "find_place": "name", "slack_search": "query", "slack_read": "id",
    ]

    /// A call's arguments: the strict <parameter=...>...</parameter> form, else a parameter without its closing tag,
    /// else a JSON object, else the bare value for a one-argument tool.
    static func arguments(_ name: String, _ body: String) -> [String: String] {
        let ns = body as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var args: [String: String] = [:]
        for m in paramRegex.matches(in: body, options: [], range: whole) {
            args[ns.substring(with: m.range(at: 1))] = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // A last parameter left open: "<parameter=channel>#team</parameter><parameter=text>Heads up …</tool_call>"
        // lost the text and the Slack send failed (codexmb's Qwen4 replay, 20 Dec 2026). Closed ones are kept as read.
        for m in looseParamRegex.matches(in: body, options: [], range: whole) {
            let key = ns.substring(with: m.range(at: 1))
            let value = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if args[key] == nil, !value.isEmpty { args[key] = value }
        }
        if !args.isEmpty { return args }
        for m in jsonPairRegex.matches(in: body, options: [], range: whole) {
            let r = m.range(at: 2).location != NSNotFound ? m.range(at: 2) : m.range(at: 3)
            args[ns.substring(with: m.range(at: 1))] = ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !args.isEmpty { return args }
        for m in tagPairRegex.matches(in: body, options: [], range: whole) {
            let value = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { args[ns.substring(with: m.range(at: 1))] = value }
        }
        if !args.isEmpty { return args }
        var rest = innerNameRegex.stringByReplacingMatches(in: body, options: [], range: whole, withTemplate: "")
        rest = rest.replacingOccurrences(of: "</?parameter[^>]*>", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty, let key = singleParam[name] { args[key] = String(rest.prefix(200)) }
        return args
    }

    /// "function=tool_call>" around the real "function=gmail_search>": the inner name is the tool's.
    private static func realName(_ name: String, _ body: String) -> String {
        guard name == "tool_call" || name == "function" else { return name }
        let ns = body as NSString
        guard let m = innerNameRegex.firstMatch(in: body, options: [], range: NSRange(location: 0, length: ns.length)) else { return name }
        return ns.substring(with: m.range(at: 1))
    }
    /// "tool_call>" at the start of a line: the tag without its "<", as Qwen4 wrote it on the Duo before a calendar call
    /// (21 Dec 2026). It stood in a bubble of its own.
    private static let bareTagRegex = try! NSRegularExpression(
        pattern: "^[ \\t]*/?tool_call>",
        options: [.anchorsMatchLines]
    )
    private static func withoutBareTags(_ text: String) -> String {
        bareTagRegex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length),
                                              withTemplate: "")
    }
    private static let callStartRegex = try! NSRegularExpression(
        pattern: "<tool_call>|(?m:^[ \\t]*tool_call>)|<?function=[A-Za-z_]+>|<(?:" + knownTools.sorted().joined(separator: "|") + ")>",
        options: []
    )
    private static let paramRegex = try! NSRegularExpression(
        pattern: "<parameter=([A-Za-z_]+)>\\s*(.*?)\\s*</parameter>",
        options: [.dotMatchesLineSeparators]
    )

    /// Only the calls that end the reply run: a call followed by more prose is an example the model is explaining,
    /// and a call inside a ``` or ~~~ code block is a quoted sample. Both stay in the text.
    public static func parse(_ reply: String) -> Parsed {
        let ns = reply as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var found: [(range: NSRange, call: Call)] = []
        func free(_ r: NSRange) -> Bool { !found.contains { NSIntersectionRange($0.range, r).length > 0 } }
        func insert(_ r: NSRange, _ call: Call) {
            found.insert((r, call), at: found.firstIndex { $0.range.location > r.location } ?? found.count)
        }
        for m in blockRegex.matches(in: reply, options: [], range: whole) where !quotedExample(ns, m.range.location) {
            let body = ns.substring(with: m.range(at: 2))
            let name = realName(ns.substring(with: m.range(at: 1)), body)
            found.append((m.range, Call(name: name, args: arguments(name, body))))
        }
        for m in plainCallRegex.matches(in: reply, options: [], range: whole)
        where !quotedExample(ns, m.range.location) && free(m.range) {
            let name = ns.substring(with: m.range(at: 1))
            guard knownTools.contains(name) else { continue }
            let value = m.range(at: 2).location == NSNotFound ? "" : ns.substring(with: m.range(at: 2))
            insert(m.range, Call(name: name, args: arguments(name, value)))
        }
        for m in eqCallRegex.matches(in: reply, options: [], range: whole)
        where !quotedExample(ns, m.range.location) && free(m.range) {
            let name = ns.substring(with: m.range(at: 1))
            guard knownTools.contains(name) else { continue }
            insert(m.range, Call(name: name, args: arguments(name, ns.substring(with: m.range(at: 2)))))
        }

        for m in nameTagRegex.matches(in: reply, options: [], range: whole)
        where !quotedExample(ns, m.range.location) && free(m.range) {
            let name = ns.substring(with: m.range(at: 1))
            guard knownTools.contains(name) else { continue }
            insert(m.range, Call(name: name, args: arguments(name, ns.substring(with: m.range(at: 2)))))
        }

        // Walk back from the end: a call counts while only whitespace (or a closing tag) follows it.
        var first = found.count
        var tail = ns.length
        for k in stride(from: found.count - 1, through: 0, by: -1) {
            let end = found[k].range.location + found[k].range.length
            guard end <= tail else { break }
            let after = ns.substring(with: NSRange(location: end, length: tail - end))
                .replacingOccurrences(of: "</tool_call>", with: "")
                .replacingOccurrences(of: "<tool_call>", with: "")
            if !after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
            first = k
            tail = found[k].range.location
        }
        let calls = found[first...].map(\.call)
        let matches = found
        if matches.isEmpty, let json = jsonCall(reply) { return json }
        let text = first < found.count ? ns.substring(to: found[first].range.location) : reply
        // Only with a call after it: a reply that explains the tag keeps its words.
        let cleaned = (first < found.count ? withoutBareTags(text) : text)
            .replacingOccurrences(of: "<tool_call>", with: "")
            .replacingOccurrences(of: "</tool_call>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Parsed(text: cleaned, calls: calls)
    }

    /// Every tool the app can run. The JSON form below is taken as a call only for one of these names.
    static let knownTools: Set<String> = [
        "set_timer", "set_alarm", "add_event", "send_message", "save_note", "search_notes", "run_shortcut", "web_search",
        "market_quote", "gmail_search", "gmail_read", "calendar_events", "calendar_read", "drive_search", "drive_read",
        "outlook_search", "outlook_read", "outlook_calendar", "where_am_i", "phone_status", "save_place", "find_place",
        "remind_at_place", "change_setting", "slack_search", "slack_read", "slack_send", "phone_control",
    ]

    /// Qwen's own call form, which it falls back to now and then instead of the <function=...> one it is shown:
    /// {"name": "gmail_search", "arguments": {"query": "is:unread"}}, alone or in <tool_call> tags or a ```json
    /// block, as the whole reply or its last part. Only for a tool the app has; anything else stays text.
    static func jsonCall(_ reply: String) -> Parsed? {
        var body = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        var lead = ""
        if let open = body.range(of: "<tool_call>", options: .backwards) {
            lead = String(body[..<open.lowerBound])
            body = String(body[open.upperBound...])
        } else if let brace = body.firstIndex(of: "{"), brace != body.startIndex {
            let before = body[..<brace].trimmingCharacters(in: .whitespacesAndNewlines)
            guard before == "```" || before.lowercased() == "```json" else { return nil }
            body = String(body[brace...])
        }
        body = body.replacingOccurrences(of: "</tool_call>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for fence in ["```json", "```"] where body.lowercased().hasPrefix(fence) { body = String(body.dropFirst(fence.count)) }
        if body.hasSuffix("```") { body = String(body.dropLast(3)) }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.hasPrefix("{"), body.hasSuffix("}"), body.utf8.count <= 4000,
              let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
              let name = object["name"] as? String, knownTools.contains(name) else { return nil }
        var args: [String: String] = [:]
        for (key, value) in (object["arguments"] ?? object["parameters"]) as? [String: Any] ?? [:] {
            if let text = value as? String { args[key] = text.trimmingCharacters(in: .whitespacesAndNewlines) }
            else if let number = value as? NSNumber { args[key] = number.stringValue }
        }
        let text = lead.replacingOccurrences(of: "<tool_call>", with: "").replacingOccurrences(of: "</tool_call>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Parsed(text: text, calls: [Call(name: name, args: args)])
    }

    /// For the event log when a reply was shown as text: which call marks it carried. Never any of its words.
    public static func callShape(_ reply: String) -> String? {
        let marks = [("<tool_call>", "tool_call tag"), ("</tool", "tool end tag"), ("function=", "function="), ("<parameter", "parameter tag"),
                     ("\"name\"", "json name"), ("\"arguments\"", "json arguments"), ("```", "code fence")]
            .filter { reply.contains($0.0) }.map(\.1)
        let named = knownTools.contains(where: reply.contains)
        guard !marks.isEmpty || named else { return nil }
        return (marks.isEmpty ? "no marks" : marks.joined(separator: ", ")) + (named ? ", a tool name" : "")
            + ", starts with " + (reply.trimmingCharacters(in: .whitespacesAndNewlines).first.map { $0.isLetter ? "a letter" : $0.isNumber ? "a digit" : "\"\($0)\"" } ?? "nothing")
    }

    private static let exampleLeadRegex = try! NSRegularExpression(
        pattern: "(for example|for instance|e\\.g\\.|an example|example|like this|such as|looks like|look like|the format is|the syntax is)\\s*:?\\s*$",
        options: [.caseInsensitive]
    )

    /// True when the call at `at` is quoted rather than made: inside a code block, after unfinished prose or an inline
    /// `code` mark on its own line, or right after "for example:" or the like.
    static func quotedExample(_ s: NSString, _ at: Int) -> Bool {
        if insideFence(s, at) { return true }
        let nl = s.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: at))
        let lineStart = nl.location == NSNotFound ? 0 : nl.location + 1
        let onLine = s.substring(with: NSRange(location: lineStart, length: at - lineStart))
        // Text before it on its line makes it an example, unless that text is a finished sentence ("Sure! " then
        // the call, when the engine dropped the <tool_call> line break). An inline `code` mark always quotes.
        let lead = withoutBareTags(onLine).trimmingCharacters(in: .whitespaces)
        if !lead.isEmpty && (lead.contains("`") || !(lead.hasSuffix(".") || lead.hasSuffix("!") || lead.hasSuffix("?"))) {
            return true
        }
        let before = s.substring(to: lineStart)
            .replacingOccurrences(of: "<tool_call>", with: "")
            .replacingOccurrences(of: "</tool_call>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return exampleLeadRegex.firstMatch(in: before, options: [], range: NSRange(location: 0, length: (before as NSString).length)) != nil
    }

    /// True when `at` lies inside a ``` or ~~~ code block: an odd number of that fence opens before it.
    static func insideFence(_ s: NSString, _ at: Int) -> Bool {
        for fence in ["```", "~~~"] {
            var n = 0
            var r = s.range(of: fence, options: [], range: NSRange(location: 0, length: s.length))
            while r.location != NSNotFound && r.location < at {
                n += 1
                let from = r.location + r.length
                r = s.range(of: fence, options: [], range: NSRange(location: from, length: s.length - from))
            }
            if n % 2 == 1 { return true }
        }
        return false
    }

    /// What to display (and speak) while a reply streams: everything before a tool call begins,
    /// hiding any half-written `<tool_call>` / `<function=` / `function=` marker at the end.
    public static func visible(_ partial: String) -> String {
        let ns = partial as NSString
        var cut = ns.length

        for m in callStartRegex.matches(in: partial, options: [], range: NSRange(location: 0, length: ns.length))
        where !insideFence(ns, m.range.location) {
            cut = m.range.location
            break
        }

        let marks = insideFence(ns, ns.length) ? [] : ["<tool_call>", "<function=", "function="]
        // The Duo can stream the name itself as a tag. Do not speak a partial name before
        // the complete tag can be recognized by callStartRegex on the next token.
        if !marks.isEmpty, let open = partial.lastIndex(of: "<") {
            let suffix = partial[partial.index(after: open)...]
            if !suffix.isEmpty, !suffix.contains(">"), knownTools.contains(where: { $0.hasPrefix(suffix) }) {
                cut = min(cut, open.utf16Offset(in: partial))
            }
        }
        // The start of a bare "tool_call>" on a line of its own.
        if !marks.isEmpty {
            let nl = ns.range(of: "\n", options: .backwards)
            let start = nl.location == NSNotFound ? 0 : nl.location + 1
            let line = ns.substring(from: start).trimmingCharacters(in: .whitespaces)
            if !line.isEmpty, "tool_call>".hasPrefix(line) { cut = min(cut, start) }
        }
        for mark in marks {
            let maxLen = min(mark.count + 24, ns.length)
            if maxLen <= 0 { continue }
            for len in stride(from: maxLen, through: 1, by: -1) {
                let tail = ns.substring(with: NSRange(location: ns.length - len, length: len))
                let isPrefixOfMark = mark.hasPrefix(tail)
                let isMarkPlusIdent: Bool = {
                    guard tail.hasPrefix(mark) else { return false }
                    let rest = tail.dropFirst(mark.count)
                    return rest.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "_") }
                }()
                if isPrefixOfMark || isMarkPlusIdent {
                    cut = min(cut, ns.length - len)
                    break
                }
            }
        }

        return ns.substring(to: cut).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let claimPatterns: [NSRegularExpression] = [
        try! NSRegularExpression(
            pattern: "\\b(i've|i have|i just)\\s+(also\\s+|now\\s+)?(set|saved|noted|scheduled|started|added|created|jotted|recorded|stored|sent|texted|messaged|run|ran|triggered)\\b",
            options: [.caseInsensitive]
        ),
        try! NSRegularExpression(
            pattern: "\\b(timer|reminder|note|alarm|event|message|text|shortcut)\\b[^.!?]{0,40}\\b(is set|set for|started|saved|scheduled|has been (set|saved|added|created|scheduled|noted|sent|run))",
            options: [.caseInsensitive]
        ),
        try! NSRegularExpression(
            pattern: "\\bhas been (saved|set|added|noted|scheduled|created|sent|run)\\b",
            options: [.caseInsensitive]
        ),
    ]

    /// True if the model claimed it performed an action without calling a tool.
    public static func claimsAction(_ text: String) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return claimPatterns.contains { $0.firstMatch(in: text, options: [], range: range) != nil }
    }

    private static let lookupService = "(gmail|google mail|e-?mails?|mail|inbox|slack|calendar|drive|outlook)"
    private static let lookupPatterns: [NSRegularExpression] = [
        "\\b(search(ed|ing)?|look(ed|ing)?|check(ed|ing)?)\\b[^.!?]{0,60}\\b" + lookupService
            + "\\b[^.!?]{0,60}\\b(returned|found|shows?|showed|came (back|up)|no results?|nothing|didn't|did not|couldn't|could not)\\b",
        "\\b(no|zero|0) (results?|matches|e-?mails?|messages?|events?|files?)\\b[^.!?]{0,60}\\b" + lookupService + "\\b",
        "\\b" + lookupService + "\\b[^.!?]{0,60}\\b(returned|shows?|has|had) (no|zero|0|nothing)\\b",
        "\\b(couldn't|could not|didn't|did not|can't|cannot) find\\b[^.!?]{0,60}\\b(in|on) (your |the )?" + lookupService + "\\b",
        "\\bI (found|see) (\\d+|no|some|a few|several) (e-?mails?|messages?|results?|events?|files?)\\b",
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// True if the reply states what a search of Gmail, Slack, the calendar or Drive gave. With no tool call behind it
    /// the statement is made up: Qwen4 on the Duo said "The search for flight in Gmail returned no results" twice on
    /// 20 Dec 2026 without calling anything, copying an earlier line of the chat.
    public static func claimsLookup(_ text: String) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return lookupPatterns.contains { $0.firstMatch(in: text, options: [], range: range) != nil }
    }
    /// The user's own words ask for something only a tool can give: their Gmail, Slack, calendar or Drive (of the ones
    /// connected), to look something up or to send to Slack. Whatever the model writes for such a request before a tool
    /// ran can only be invented (20 Dec 2026, on the Duo: a 512-token made-up inbox read aloud for 74 s), so the app
    /// goes by the request, not by how the invention happens to be worded.
    public static func asksService(_ text: String, gmail: Bool, calendar: Bool, drive: Bool, slack: Bool) -> Bool {
        var names: [String] = []
        if gmail { names += ["gmail", "e-?mails?", "inbox", "mail"] }
        if calendar { names += ["calendar"] }
        if drive { names += ["drive", "google docs?"] }
        if slack { names += ["slack"] }
        let service = "(?:" + (names.isEmpty ? ["\\u0000"] : names).joined(separator: "|") + ")"
        var patterns = [
            // "search gmail for …", "check my inbox", "find the invoice in my email"
            "\\b(?:search|find|check|look|read|show|open|list)\\b[^.?!]{0,80}\\b" + service + "\\b",
            // "any unread email?", "new mail from the bank"
            "\\b(?:unread|new|newest|latest|recent|last)\\s+" + service + "\\b",
            // "… in my Gmail", "on my calendar", "from Slack"
            "\\b(?:in|on|from|to)\\s+(?:my\\s+|the\\s+)?" + service + "\\b",
        ]
        // Adding to the calendar needs no connection: add_event is the phone's own calendar.
        patterns.append("\\b(?:put|add|save|store|schedule|book)\\b[^.?!]{0,60}\\bcalendar\\b")
        if slack {
            patterns.append("\\b(?:message|send|post|tell|write|reply|notify|ping)\\b[^.?!]{0,80}\\bslack\\b")
            patterns.append("\\bslack\\b[^.?!]{0,40}\\b(?:message|about|that)\\b")
        }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return patterns.contains {
            (try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]))?.firstMatch(in: text, options: [], range: range) != nil
        }
    }
    /// The app a plain "open my calendar" / "show me Slack" asks for, as (name, URL), else nil. The whole request
    /// must be that; "open my calendar and add the flight" is a request for the model. iOS lets an app open another
    /// app this way, nothing more (a tester wanted to show the saved event and the Slack message: Duo, 20 Dec 2026).
    public static func openApp(_ text: String) -> (name: String, url: String)? {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let lead = "^(?:(?:please|ok|okay|now|and|then|can you|could you)\\s+)*(?:open|show|show me|go to|switch to|launch|bring up)\\s+(?:up\\s+)?(?:the\\s+|my\\s+)?"
        let tail = "(?:\\s+app)?(?:\\s+(?:please|now))?$"
        if t.range(of: lead + "(?:calendar|calendars)" + tail, options: .regularExpression) != nil { return ("Calendar", "calshow:") }
        if t.range(of: lead + "slack" + tail, options: .regularExpression) != nil { return ("Slack", "slack://open") }
        if t.range(of: lead + "(?:mail|gmail|email|inbox)" + tail, options: .regularExpression) != nil { return ("Gmail", "googlegmail://") }
        if t.range(of: lead + "(?:chrome|google chrome)" + tail, options: .regularExpression) != nil { return ("Chrome", "googlechrome://") }
        if let q = extractAppSearch(t, app: "(?:chrome|google chrome)") {
            return ("Chrome", "googlechromes://www.google.com/search?q=\(q)")
        }
        if let q = extractAppSearch(t, app: "youtube") {
            return ("YouTube", "youtube://www.youtube.com/results?search_query=\(q)")
        }
        if let q = extractAppSearch(t, app: "google maps") {
            return ("Google Maps", "comgooglemaps://?q=\(q)")
        }
        if let q = extractAppSearch(t, app: "(?:maps|apple maps)") {
            return ("Maps", "maps://?q=\(q)")
        }
        if t.range(of: lead + "(?:maps|apple maps)" + tail, options: .regularExpression) != nil { return ("Maps", "maps://") }
        if t.range(of: lead + "(?:google maps)" + tail, options: .regularExpression) != nil { return ("Google Maps", "comgooglemaps://") }
        if t.range(of: lead + "(?:photos|gallery)" + tail, options: .regularExpression) != nil { return ("Photos", "photos-redirect://") }
        if t.range(of: lead + "(?:notes|apple notes)" + tail, options: .regularExpression) != nil { return ("Notes", "mobilenotes://") }
        if t.range(of: lead + "(?:messages|imessage)" + tail, options: .regularExpression) != nil { return ("Messages", "sms:") }
        if t.range(of: lead + "youtube" + tail, options: .regularExpression) != nil { return ("YouTube", "youtube://") }
        if t.range(of: lead + "spotify" + tail, options: .regularExpression) != nil { return ("Spotify", "spotify://") }
        if t.range(of: lead + "whatsapp" + tail, options: .regularExpression) != nil { return ("WhatsApp", "whatsapp://") }
        if t.range(of: lead + "(?:setting|settings)" + tail, options: .regularExpression) != nil { return ("Settings", "App-Prefs:") }
        return nil
    }

    private static func extractAppSearch(_ lowerTrimmed: String, app: String) -> String? {
        let pattern = "^(?:(?:please|ok|okay|now|and|then|can you|could you)\\s+)*(?:open|launch|go to|switch to)\\s+(?:the\\s+|my\\s+)?" + app + "\\s+(?:and\\s+|to\\s+)?(?:search|look up|find|google)(?:\\s+for)?\\s+(.+)$"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = re.firstMatch(in: lowerTrimmed, range: NSRange(lowerTrimmed.startIndex..., in: lowerTrimmed)),
              let range = Range(match.range(at: 1), in: lowerTrimmed) else { return nil }
        let raw = String(lowerTrimmed[range]).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !raw.isEmpty else { return nil }
        return raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
    }

    /// Which tool a request for a service needs ("put it on my calendar" gives add_event), else nil. The model is
    /// told before its first reply: left to itself it often answers in words, and a vague push after that made it
    /// search Gmail for a calendar request (Duo, 20 Dec 2026).
    public static func serviceTool(_ text: String, gmail: Bool, calendar: Bool, drive: Bool, slack: Bool) -> String? {
        // "How do I add an event to my calendar?" asks about the app, not for an event (codexmb's replay).
        if text.range(of: "^\\s*(?:how (?:do|can|would|should) (?:i|you|we)|how to|can you explain|what happens)\\b",
                      options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        // Each sentence on its own: "Search Slack for my flight. Do not send anything." is a search.
        let sentences = text.split(whereSeparator: { ".!?;".contains($0) }).map(String.init)
        if sentences.count > 1 {
            for sentence in sentences {
                if let tool = serviceTool(sentence, gmail: gmail, calendar: calendar, drive: drive, slack: slack) { return tool }
            }
            return nil
        }
        guard asksService(text, gmail: gmail, calendar: calendar, drive: drive, slack: slack) else { return nil }
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        // "Don't add this flight to my calendar", "do not send a message on Slack": no tool is named (codexmb).
        if has("\\b(?:don['’]t|dont|do not|never|without|no need to|not)\\b") { return nil }
        // Looking something up comes first: "search Slack about my flight", "read the message on Slack".
        let looks = "\\b(?:search|find|check|look|read|show|open|list|what|when|any)\\b"
        if slack, has(looks + "[^.?!]{0,80}\\bslack\\b") { return "slack_search" }
        if calendar, has(looks + "[^.?!]{0,80}\\bcalendar\\b") { return "calendar_events" }
        if has("\\b(?:put|add|save|store|schedule|book)\\b[^.?!]{0,60}\\bcalendar\\b") { return "add_event" }
        if slack, has("\\b(?:message|send|post|tell|write|reply|notify|ping)\\b[^.?!]{0,80}\\bslack\\b")
            || has("\\bslack\\b[^.?!]{0,40}\\b(?:message|about|that)\\b") { return "slack_send" }
        if slack, has("\\bslack\\b") { return "slack_search" }
        if calendar, has("\\bcalendar\\b") { return "calendar_events" }
        if drive, has("\\b(?:drive|google docs?)\\b") { return "drive_search" }
        if gmail, has("\\b(?:gmail|e-?mails?|inbox|mail)\\b") { return "gmail_search" }
        return nil
    }
    private static func toolArgs(_ tool: String) -> String {
        switch tool {
        case "add_event": return "title, start as YYYY-MM-DD HH:MM"
        case "slack_send": return "channel, text"
        case "calendar_events": return "the days asked about"
        default: return "one or two key words"
        }
    }
    /// Goes after the user's words, unseen: names the one tool this request needs.
    public static func toolHint(_ tool: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        // Today's weekday and date: Slack drafts called Tuesday "tomorrow" on a Sunday (codexmb's Mac runs, 20 Dec 2026).
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEEE d MMMM yyyy"
        return "\n\n[App: today is \(f.string(from: now)). This needs the \(tool) tool. Reply with only the \(tool) tool call (\(toolArgs(tool))), filled in from this conversation. Name days by weekday and date, never \"tomorrow\" or \"today\". No words before it.]"
    }
    /// The push after a reply without the tool, naming that one tool.
    public static func serviceNudge(tool: String?) -> String {
        guard let tool else { return serviceNudge }
        return "[App] No tool was called, so nothing was done, and what you wrote was not shown to the user. Reply with only the \(tool) tool call (\(toolArgs(tool))), filled in from this conversation."
    }
    /// The words to search Gmail for when the user plainly asks for a Gmail search ("search gmail for my next
    /// flight" gives "flight"), else nil. The phone's model often answers such a request from memory instead of
    /// calling gmail_search, even when told to (Duo, 20 Dec 2026), so the app runs this search itself and the model
    /// only reads the result.
    public static func gmailAsk(_ text: String) -> String? {
        let mail = "(?:gmail|e-?mails?|inbox|mail)"
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(location: 0, length: (trimmed as NSString).length)
        func first(_ pattern: String) -> NSTextCheckingResult? {
            (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]))?.firstMatch(in: trimmed, options: [], range: range)
        }
        // "check my flight without using Gmail", "don't search my email": the user said no.
        if first("\\b(?:without|don'?t|don\u{2019}t|do not|not|never|no)\\b") != nil { return nil }
        let drop: Set<String> = ["my", "the", "a", "an", "next", "latest", "last", "newest", "recent", "upcoming", "new",
                                 "any", "all", "about", "for", "from", "of", "please", "email", "emails", "mail", "mails",
                                 "message", "messages", "me", "i", "to", "on", "in", "when", "is", "are", "what", "this",
                                 "that", "coming", "most", "soon", "and", "with", "some", "our", "your", "today", "tomorrow",
                                 "now", "week", "month", "year", "tonight", "again", "gmail", "inbox"]
        func words(_ m: NSTextCheckingResult) -> [String] {
            guard m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: trimmed) else { return [] }
            return trimmed[r].lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty && !drop.contains($0) }
        }
        // Gmail is named: the words after "for" or before "in my email".
        let named = [
            "^(?:please\\s+)?(?:can you\\s+|could you\\s+)?(?:search|check|look(?:\\s+(?:in|through|at))?)\\s+(?:in\\s+)?(?:my\\s+|the\\s+)?" + mail + "\\s+(?:for|about)\\s+(.+)$",
            "^(?:please\\s+)?(?:can you\\s+|could you\\s+)?(?:search|find|look)\\s+(?:for\\s+)?(.+?)\\s+(?:in|from|on)\\s+(?:my\\s+|the\\s+)?" + mail + "\\b.*$",
        ]
        for form in named {
            guard let m = first(form) else { continue }
            let found = words(m)
            return found.isEmpty ? nil : found.prefix(3).joined(separator: " ")
        }
        // Gmail is not named ("search for my next flight", "when is my next flight?", "find my hotel booking"): only
        // for the user's own things that arrive by email, and only those words are searched. Anything else ("check my
        // battery", "when is my next alarm") is left to the model. Not when another place is named.
        if first("\\b(?:calendar|slack|drive|notes?|web|internet|online|google|phone|photos?|files?|contacts?|settings?|chat|room)\\b") != nil { return nil }
        let byMail: Set<String> = ["flight", "flights", "booking", "bookings", "reservation", "reservations", "ticket", "tickets",
                                   "itinerary", "boarding", "invoice", "invoices", "receipt", "receipts", "order", "orders",
                                   "delivery", "package", "parcel", "shipment", "hotel", "train", "trip", "refund", "bill"]
        let unnamed = [
            "^(?:please\\s+)?(?:can you\\s+|could you\\s+)?(?:search|look|find|check)\\s+(?:for\\s+|up\\s+)?(my\\s+.+)$",
            "^(?:when|what|where|which)(?:'s|\u{2019}s|\\s+is|\\s+are|\\s+was)\\s+(my\\s+(?:next|last|latest|upcoming|newest)\\s+.+)$",
        ]
        for form in unnamed {
            guard let m = first(form) else { continue }
            let found = words(m).filter(byMail.contains)
            return found.isEmpty ? nil : found.prefix(2).joined(separator: " ")
        }
        return nil
    }
    /// The user asks for the next one of something ("my next flight", "the upcoming trip").
    public static func asksNext(_ text: String) -> Bool {
        text.range(of: "\\b(?:next|upcoming|coming|nearest|soonest)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// The found emails should be narrowed to the one with the nearest day ahead: the user asks for the next one, or
    /// searches for something that happens on a day (a flight, a booking, a ticket) without asking for a past one.
    /// "Search for my flight" picked a later flight from the previews (Duo, 20 Dec 2026).
    public static func wantsNearest(_ text: String, query: String) -> Bool {
        if asksNext(text) { return true }
        if text.range(of: "\\b(?:last|latest|previous|past|recent|newest|old|older|earlier|all)\\b",
                      options: [.regularExpression, .caseInsensitive]) != nil { return false }
        let dated: Set<String> = ["flight", "flights", "booking", "bookings", "reservation", "reservations", "ticket", "tickets",
                                  "itinerary", "boarding", "hotel", "train", "trip", "appointment", "delivery"]
        return query.lowercased().split(separator: " ").contains { dated.contains(String($0)) }
    }
    public static let serviceNudge = "[App] No tool was called, so nothing was searched, sent or saved, and what you wrote was not shown to the user. Do not answer from memory. Reply only with the tool call for the user's last request: gmail_search, slack_search, calendar_events or drive_search with one or two key words to find something; slack_send to send a Slack message; add_event to add a calendar event."
    public static let lookupNudge = "[App] No tool was called, so nothing was searched or sent and that answer is not true. Do not answer from memory or from earlier messages. Call the tool for the user's last request now: to find something, a search tool (gmail_search, slack_search, calendar_events or drive_search) with a short query of one or two key words; to send a Slack message, slack_send."

    /// Unseen follow-up turn sent when `claimsAction` fires with zero tool calls.
    public static let answerNow = "[App] You already have that tool's result above. Answer the user now from it, in plain words. Do not call a tool."
    public static let nudge = "[App] No tool was called, so nothing has been done yet. Call the tool now for what you just said you did."

    private static let hhmmRegex = try! NSRegularExpression(pattern: "^(\\d{1,2})[:.](\\d{2})$")
    private static let phoneRegex = try! NSRegularExpression(pattern: "^\\+?[0-9 ()-]{3,}$")

    /// Validates a parsed tool call into a strongly typed action or a refusal message.
    public static func validate(_ call: Call, timeZone: TimeZone = .current) -> Result<ValidatedAction, ValidationError> {
        switch call.name {
        case "set_timer":
            let raw = call.arg("minutes").replacingOccurrences(of: ",", with: ".")
            guard let minutes = Double(raw), minutes.isFinite else {
                return .failure(ValidationError("the timer length is not a number"))
            }
            guard minutes >= 0.1 && minutes <= 1440 else {
                return .failure(ValidationError("a timer can be 0.1 to 1440 minutes"))
            }
            let seconds = Int((minutes * 60.0).rounded())
            let label = seconds % 60 == 0 ? "\(seconds / 60) min" : "\(seconds) s"
            return .success(.setTimer(seconds: seconds, label: label))

        case "set_alarm":
            let raw = call.arg("time")
            let ns = raw as NSString
            guard let m = hhmmRegex.firstMatch(in: raw, options: [], range: NSRange(location: 0, length: ns.length)),
                  let h = Int(ns.substring(with: m.range(at: 1))),
                  let min = Int(ns.substring(with: m.range(at: 2))) else {
                return .failure(ValidationError("the alarm time is not HH:MM"))
            }
            guard h >= 0 && h <= 23 && min >= 0 && min <= 59 else {
                return .failure(ValidationError("the alarm time is not a time of day"))
            }
            let label = String(format: "%02d:%02d", h, min)
            return .success(.setAlarm(hour: h, minute: min, label: label))

        case "add_event":
            let title = call.arg("title")
            guard !title.isEmpty else {
                return .failure(ValidationError("the event has no title"))
            }
            let startRaw = call.arg("start")
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.timeZone = timeZone
            parser.dateFormat = "yyyy-MM-dd HH:mm"
            parser.isLenient = false
            guard let start = parser.date(from: startRaw) else {
                return .failure(ValidationError("the start is not YYYY-MM-DD HH:MM"))
            }
            var duration = 60
            let minRaw = call.arg("minutes")
            // Range-checked as a Double first: Int(1e300) would stop the app.
            if !minRaw.isEmpty, let parsed = Double(minRaw), parsed.isFinite, parsed >= 4.5, parsed < 1440.5 {
                duration = Int(parsed.rounded())
            }
            let displayFmt = DateFormatter()
            displayFmt.locale = Locale(identifier: "en_US_POSIX")
            displayFmt.timeZone = timeZone
            displayFmt.dateFormat = "EEE d MMM HH:mm"
            return .success(.addEvent(title: title, start: start, durationMinutes: duration, formattedStart: displayFmt.string(from: start)))

        case "send_message":
            let to = call.arg("to")
            let text = call.arg("text")
            guard !text.isEmpty else {
                return .failure(ValidationError("the message is empty"))
            }
            let ns = to as NSString
            let isNumber = phoneRegex.firstMatch(in: to, options: [], range: NSRange(location: 0, length: ns.length)) != nil
            let cleaned = isNumber ? to.filter { $0.isNumber || $0 == "+" } : nil
            return .success(.sendMessage(to: to, cleanedNumber: cleaned, text: text))

        case "save_note":
            let text = call.arg("text")
            guard !text.isEmpty else {
                return .failure(ValidationError("the note is empty"))
            }
            return .success(.saveNote(text: text))

        case "search_notes":
            return .success(.searchNotes(query: call.arg("query")))

        case "run_shortcut":
            let name = call.arg("name")
            guard !name.isEmpty else {
                return .failure(ValidationError("the shortcut name is empty"))
            }
            let inputRaw = call.arg("input")
            let input: String? = inputRaw.isEmpty ? nil : inputRaw
            var comps = URLComponents()
            comps.scheme = "shortcuts"
            comps.host = "run-shortcut"
            var items = [URLQueryItem(name: "name", value: name)]
            if let input {
                items.append(URLQueryItem(name: "input", value: "text"))
                items.append(URLQueryItem(name: "text", value: input))
            }
            comps.queryItems = items
            guard let url = comps.url else {
                return .failure(ValidationError("could not build shortcut URL"))
            }
            return .success(.runShortcut(name: name, input: input, url: url))

        case "web_search":
            let query = call.arg("query")
            guard !query.isEmpty else {
                return .failure(ValidationError("the search words are empty"))
            }
            return .success(.webSearch(query: String(query.prefix(WebSearchCore.longestQuery))))

        case "gmail_search":
            let query = call.arg("query")
            let effective = query.isEmpty ? "in:inbox" : String(query.prefix(GmailCore.longestQuery))
            return .success(.gmailSearch(query: effective))

        case "gmail_read":
            let id = call.arg("id")
            guard !id.isEmpty else {
                return .failure(ValidationError("the email id is empty"))
            }
            return .success(.gmailRead(id: String(id.prefix(64))))

        case "calendar_events":
            // `q` is the argument; a model that writes `query`, as for the other searches, is understood too.
            return CalendarCore.request(from: call.arg("from"), to: call.arg("to"), q: call.arg("q").isEmpty ? call.arg("query") : call.arg("q"),
                                        today: CalendarCore.today(timeZone: timeZone)).map { .calendarEvents($0) }

        case "calendar_read":
            guard let id = CalendarCore.eventId(call.arg("id")) else {
                return .failure(ValidationError("the event id is empty"))
            }
            return .success(.calendarRead(id: id))

        case "drive_search":
            return .success(.driveSearch(query: DriveCore.query(call.arg("q").isEmpty ? call.arg("query") : call.arg("q"))))

        case "drive_read":
            guard let id = DriveCore.fileId(call.arg("id")) else {
                return .failure(ValidationError("the file id is empty"))
            }
            return .success(.driveRead(id: id))
        case "outlook_search":
            let query = call.arg("query")
            return .success(.outlookSearch(query: String(query.prefix(200))))

        case "outlook_read":
            let id = call.arg("id")
            guard !id.isEmpty else {
                return .failure(ValidationError("the email id is empty"))
            }
            return .success(.outlookRead(id: String(id.prefix(256))))

        case "outlook_calendar":
            let raw = call.arg("days")
            let parsed = Int(raw) ?? 7
            return .success(.outlookCalendar(days: max(1, min(parsed, 30))))

        case "where_am_i":
            return .success(.whereAmI)
        case "save_place", "find_place":
            var name = call.arg("name")
            if name.isEmpty { name = call.arg("place") }
            if name.isEmpty { name = call.arg("text") }
            name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            guard !name.isEmpty else { return .failure(ValidationError("the place name is empty")) }
            return .success(call.name == "save_place" ? .savePlace(name: name) : .findPlace(name: name))
        case "remind_at_place":
            var place = call.arg("place")
            if place.isEmpty { place = call.arg("name") }
            let text = call.arg("text").trimmingCharacters(in: .whitespacesAndNewlines)
            place = place.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !place.isEmpty else { return .failure(ValidationError("the place is empty")) }
            guard !text.isEmpty else { return .failure(ValidationError("the reminder text is empty")) }
            return .success(.remindAtPlace(place: String(place.prefix(80)), text: String(text.prefix(200))))

        case "change_setting":
            let raw = call.arg("name").lowercased().filter { $0.isLetter }
            guard let name = settingNames[raw] else {
                return .failure(ValidationError("there is no setting \(call.arg("name")); there are voice, speak, canvas and sampling"))
            }
            let value = call.arg("value").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !value.isEmpty else { return .failure(ValidationError("the value is empty")) }
            if name != "voice" && name != "mood" && onOff(value) == nil {
                return .failure(ValidationError("\(name) is on or off"))
            }
            return .success(.changeSetting(name: name, value: String(value.prefix(60))))

        case "market_quote":
            var symbol = call.arg("symbol")
            if symbol.isEmpty { symbol = call.arg("name") }
            if symbol.isEmpty { symbol = call.arg("query") }
            guard !symbol.isEmpty else { return .failure(ValidationError("the symbol is empty")) }
            return .success(.marketQuote(symbol: String(symbol.prefix(60))))

        default:
            return .failure(ValidationError("there is no tool \(call.name)"))
        }
    }

    /// Names the model may use for each setting `change_setting` can change (letters only, lowercased).
    static let settingNames: [String: String] = [
        "voice": "voice", "speaker": "voice", "speakingvoice": "voice", "voicename": "voice",
        "mood": "mood", "tone": "mood", "voicemood": "mood", "emotion": "mood",
        "speak": "speak", "speakanswers": "speak", "speakaloud": "speak", "readaloud": "speak", "speech": "speak",
        "canvas": "canvas", "canvasmode": "canvas",
        "sampling": "sampling", "creative": "sampling", "temperature": "sampling",
    ]

    /// "on" / "off" and their usual synonyms; nil for anything else.
    public static func onOff(_ value: String) -> Bool? {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "on", "true", "yes", "1", "enable", "enabled": return true
        case "off", "false", "no", "0", "disable", "disabled": return false
        default: return nil
        }
    }

    public struct ValidationError: Error, Equatable, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }
}

/// On-device notes store (`notes.json`), matching Android's format `[{"t": text, "at": millis}]`
/// and prefix-stem search logic.
public final class NotesStore: @unchecked Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let t: String
        public let at: Int64

        public init(t: String, at: Int64) {
            self.t = t
            self.at = at
        }
    }

    private let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultStore() -> NotesStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalFrontier", isDirectory: true)
        return NotesStore(fileURL: base.appendingPathComponent("notes.json"))
    }

    public func load() -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
            return []
        }
        return entries
    }

    @discardableResult
    public func save(_ text: String, now: Date = Date()) throws -> AgentToolsCore.ToolOutcome {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .refused("the note is empty") }
        lock.lock(); defer { lock.unlock() }

        var entries: [Entry] = []
        var keptAs: String?
        if FileManager.default.fileExists(atPath: fileURL.path) {
            if let data = try? Data(contentsOf: fileURL),
               let decoded = try? JSONDecoder().decode([Entry].self, from: data) {
                entries = decoded
            } else {
                // Unreadable or damaged: keep the old file aside instead of writing over it.
                let aside = fileURL.deletingLastPathComponent()
                    .appendingPathComponent("notes-damaged-\(Int64(now.timeIntervalSince1970 * 1000)).json")
                try FileManager.default.moveItem(at: fileURL, to: aside)
                keptAs = aside.lastPathComponent
            }
        }
        entries.append(Entry(t: trimmed, at: Int64(now.timeIntervalSince1970 * 1000)))

        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(entries)
        try data.write(to: fileURL, options: [.atomic])
        if let keptAs {
            return AgentToolsCore.ToolOutcome(forModel: "Saved. The old notes file could not be read; it was kept as \(keptAs).",
                                              shown: "Saved: \(trimmed) (old notes file was damaged, kept as \(keptAs))", needsAnswer: false)
        }
        return AgentToolsCore.ToolOutcome(forModel: "Saved.", shown: "Saved: \(trimmed)", needsAnswer: false)
    }

    public func search(_ query: String, limit: Int = 5) -> AgentToolsCore.ToolOutcome {
        let entries = load()
        let qWords = Self.stemWords(query)
        var hits: [String] = []
        for entry in entries.reversed() {
            if hits.count >= limit { break }
            let eWords = Self.stemWords(entry.t)
            if qWords.isEmpty || !eWords.isDisjoint(with: qWords) {
                hits.append(entry.t)
            }
        }
        if hits.isEmpty {
            return AgentToolsCore.ToolOutcome(forModel: "No saved note matches.", shown: "Notes: nothing found", needsAnswer: true)
        }
        let body = "Saved notes:\n" + hits.map { "- \($0)" }.joined(separator: "\n")
        return AgentToolsCore.ToolOutcome(forModel: body, shown: "Notes: \(hits.count) found", needsAnswer: true)
    }

    public static func stemWords(_ s: String) -> Set<String> {
        var out = Set<String>()
        var current = ""
        for ch in s.lowercased() {
            if ch.isLetter || ch.isNumber {
                current.append(ch)
            } else {
                if current.count >= 3 {
                    out.insert(String(current.prefix(5)))
                }
                current.removeAll(keepingCapacity: true)
            }
        }
        if current.count >= 3 {
            out.insert(String(current.prefix(5)))
        }
        return out
    }
}
