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
    /// `webSearch` adds the `web_search` line: the user has saved a search key or turned the built-in search on.
    /// True in builds with the phone's location tools (SENSORS_ENABLED): set once by ChatSession before the first prompt.
    nonisolated(unsafe) public static var placeToolsOn = false
    /// The phone has the Caramel voice, so the model can change how it speaks. Set like placeToolsOn.
    nonisolated(unsafe) public static var moodsOn = false
    /// The location tools; they wait for a location fix, so the chat runs them after the turn, like web search.
    public static let placeToolNames: Set<String> = ["where_am_i", "save_place", "find_place", "remind_at_place"]

    /// When the system message the model holds was written: its day and time are of then.
    nonisolated(unsafe) static var systemTime: TimeInterval = 0
    /// Goes before the user's words, unseen, once the system message is a minute old: in a chat opened again the next
    /// day "tomorrow" was saved for the wrong day. The same line as on Android.
    public static func nowLine(_ now: Date = Date(), timeZone: TimeZone = .current) -> String {
        guard abs(now.timeIntervalSinceReferenceDate - systemTime) >= 60 else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "EEEE yyyy-MM-dd HH:mm"
        return "[App: it is now \(f.string(from: now))]\n"
    }

    /// The line above the phone tools: a system message with it tells the model of them.
    public static let toolsHeading = "Tools and their parameters:"

    public static func systemBlock(now: Date = Date(), timeZone: TimeZone = .current, webSearch: Bool = false,
                                   places: Bool = placeToolsOn, gmail: Bool = false,
                                   calendar: Bool = false, drive: Bool = false, outlook: Bool = false, slack: Bool = false,
                                   pendant: Bool = false, calls: Bool = false) -> String {
        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: "en_US_POSIX")
        dayFmt.timeZone = timeZone
        dayFmt.dateFormat = "EEEE yyyy-MM-dd"

        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "en_US_POSIX")
        timeFmt.timeZone = timeZone
        systemTime = now.timeIntervalSinceReferenceDate
        // With the zone: without one Qwen read "21:05" as UTC (Android Fold8, 14 Dec 2026).
        timeFmt.dateFormat = "HH:mm zzz '(UTC'xxx')'"

        return "Today is \(dayFmt.string(from: now)), the time is \(timeFmt.string(from: now)). "
            + "Use a tool only when the request needs one.\n"
            + "To use a tool, reply only with a call like this:\n"
            + "<tool_call>\n<function=set_timer>\n<parameter=minutes>\n10\n</parameter>\n</function>\n</tool_call>\n"
            + toolsHeading + "\n"
            + "set_timer: minutes\n"
            + "set_alarm: time (HH:MM)\n"
            + "add_event: title, start (YYYY-MM-DD HH:MM), minutes (optional)\n"
            + "send_message: to, text (the user taps Send)\n"
            + "save_note: text (a fact to remember)\n"
            + "search_notes: query\n"
            + (calls ? CallCore.toolLine : "")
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
    /// The tools' own argument names: only these are read without quotes (start: "...").
    private static let argNames = "to|text|title|start|minutes|time|query|name|value|input|id|days|symbol|channel|place|action"
    /// The arguments without quotes around their names that `tool` can still get. A note has only its text, so in
    /// {"text": "Film "Dune", time: 20:00, hall 3"} "time:" belongs to the text; in "gmail_search: to:"Anna"" "to:" is
    /// Gmail's own word.
    private static func openNames(_ tool: String, _ set: [String: String]) -> String {
        let all: String
        switch tool {
        case "send_message": all = "to|text"
        case "slack_send": all = "channel|text"
        case "add_event": all = "title|start|minutes"
        case "remind_at_place": all = "place|name|text"
        case "run_shortcut": all = "name|input"
        default: all = singleParam[tool] ?? argNames
        }
        let open = all.split(separator: "|").filter { set[String($0)] == nil }
        return open.isEmpty ? "(?:\\zx)" : "(?:" + open.joined(separator: "|") + ")"
    }
    /// One argument of a JSON object. The text ends at the quote before the next argument or the object's end, so
    /// "Anna said \"yes\" to the plan" is read whole, also when the model forgot the backslashes. The next argument may
    /// come after a comma, a semicolon or only a line break.
    private static func jsonPairRegex(_ names: String) -> NSRegularExpression { try! NSRegularExpression(
        pattern: #"(?:"([A-Za-z_]+)"|(?<![\w"\\])("# + names + #"))\s*:\s*(?:"([^"\\]*(?:(?:\\.|"(?!\s*(?:,\s*"[^"]*"\s*:|;?\s*"[A-Za-z_]+"\s*:|[,;]?\s*"#
            + names + #"\s*:\s*"|\s*[,;\n]\s*"# + names + #"\s*:\s*[0-9]|[,;]?\s*\}|[,;]?\s*\z)))[^"\\]*)*)""#
            // Without quotes, up to the comma, the line's end or the next argument: 07:30, 2026-12-25 10:00.
            + #"|([-+]?[0-9.](?:(?!\s+[A-Za-z_]+\s*:)[^,;\}\n"])*|true|false))"#,
        options: [.dotMatchesLineSeparators]) }
    /// "5 minutes" for a number.
    private static let numberUnit = "^([-+]?[0-9.]+)\\s*(?:min|day|tag|päiv)\\p{L}*\\.?$"
    /// The whole JSON call, for when it is not quite JSON (quotes without backslashes, a number that starts with 0).
    private static let jsonWholeRegex = try! NSRegularExpression(
        pattern: #"\A\{\s*"name"\s*:\s*"([a-z_]+)"\s*,\s*"(?:arguments|parameters)"\s*:\s*(\{.*\})\s*\}\z"#,
        options: [.dotMatchesLineSeparators])
    private static func jsonArguments(_ body: String, _ tool: String) -> [String: String] {
        let ns = body as NSString
        var args: [String: String] = [:], at = 0
        while let m = jsonPairRegex(openNames(tool, args)).firstMatch(in: body, options: [.withTransparentBounds, .withoutAnchoringBounds],
                                                                      range: NSRange(location: at, length: ns.length - at)) {
            at = NSMaxRange(m.range)
            let text = m.range(at: 3), quoted = m.range(at: 1).location != NSNotFound
            let key = ns.substring(with: m.range(at: quoted ? 1 : 2))
            var value = (text.location == NSNotFound ? ns.substring(with: m.range(at: 4)) : unescaped(ns.substring(with: text)))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if key == "minutes" || key == "days" {
                value = value.replacingOccurrences(of: numberUnit, with: "$1", options: [.regularExpression, .caseInsensitive])
            }
            args[key] = value
        }
        return args
    }
    /// A JSON string's codes as the letters they stand for: \" \n \u00e4.
    private static func unescaped(_ s: String) -> String {
        guard s.contains("\\") else { return s }
        let units = Array(s.utf16)
        var out: [UInt16] = [], i = 0
        while i < units.count {
            guard units[i] == 0x5C, i + 1 < units.count else { out.append(units[i]); i += 1; continue }
            let code = units[i + 1]
            i += 2
            switch UnicodeScalar(code) {
            case "u":
                let hex = String(decoding: units[i..<min(i + 4, units.count)], as: UTF16.self)
                if hex.utf8.count == 4, hex.allSatisfy(\.isHexDigit), let unit = UInt16(hex, radix: 16) { out.append(unit); i += 4 }
                else { out += [0x5C, code] }
            case "\"", "\\", "/": out.append(code)
            case "n": out.append(0x0A)
            case "t": out.append(0x09)
            case "r": out.append(0x0D)
            case "b": out.append(0x08)
            case "f": out.append(0x0C)
            default: out += [0x5C, code]
            }
        }
        return String(decoding: out, as: UTF16.self)
    }
    private static let innerNameRegex = try! NSRegularExpression(pattern: "^\\s*<?function=([A-Za-z_]+)>", options: [])
    /// Tools with one argument: a value written without its name ("gmail_search: is:unread") goes to it.
    private static let singleParam: [String: String] = [
        "set_timer": "minutes", "set_alarm": "time", "save_note": "text", "search_notes": "query", "web_search": "query",
        "market_quote": "symbol", "gmail_search": "query", "gmail_read": "id", "calendar_read": "id", "drive_search": "query",
        "drive_read": "id", "outlook_search": "query", "outlook_read": "id", "outlook_calendar": "days", "save_place": "name",
        "find_place": "name", "slack_search": "query", "slack_read": "id",
        "call_contact": "name",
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
        // lost the text and the Slack send failed (a reviewer's Qwen4 replay, 20 Dec 2026). Closed ones are kept as read.
        for m in looseParamRegex.matches(in: body, options: [], range: whole) {
            let key = ns.substring(with: m.range(at: 1))
            let value = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if args[key] == nil, !value.isEmpty { args[key] = value }
        }
        if !args.isEmpty { return args }
        args = jsonArguments(body, name)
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
        "call_contact",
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
        guard body.hasPrefix("{"), body.hasSuffix("}"), body.utf8.count <= 4000 else { return nil }
        let name: String
        var args: [String: String] = [:]
        if let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] {
            name = object["name"] as? String ?? ""
            for (key, value) in (object["arguments"] ?? object["parameters"]) as? [String: Any] ?? [:] {
                if let text = value as? String { args[key] = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                else if let number = value as? NSNumber { args[key] = number.stringValue }
            }
        } else {
            let ns = body as NSString
            guard let m = jsonWholeRegex.firstMatch(in: body, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
            name = ns.substring(with: m.range(at: 1))
            args = jsonArguments(ns.substring(with: m.range(at: 2)), name)
        }
        guard knownTools.contains(name) else { return nil }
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

    /// Whether a tool call has begun in a reply still being written. What is `visible` does not grow after that.
    static func callBegun(_ partial: String) -> Bool {
        let ns = partial as NSString
        return callStartRegex.matches(in: partial, options: [], range: NSRange(location: 0, length: ns.length))
            .contains { !insideFence(ns, $0.range.location) }
    }

    /// What to display (and speak) while a reply streams: everything before a tool call begins,
    /// hiding any half-written `<tool_call>` / `<function=` / `function=` marker at the end.
    /// `finished`: the reply will not grow, so a last word that only begins like a mark ("Have fun", "off") is a word.
    public static func visible(_ partial: String, finished: Bool = false) -> String {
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
        if !marks.isEmpty, !finished, let open = partial.lastIndex(of: "<") {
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
            if !line.isEmpty, !finished || line.contains("_"), "tool_call>".hasPrefix(line) { cut = min(cut, start) }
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
                if isPrefixOfMark || isMarkPlusIdent, !finished || tail.contains("=") || tail.hasPrefix("<") && len > 1 {
                    cut = min(cut, ns.length - len)
                    break
                }
            }
        }

        return ns.substring(to: cut).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let claimPatterns: [NSRegularExpression] = [
        try! NSRegularExpression(
            pattern: "\\b(i've|i have|i just)\\s+(also\\s+|now\\s+)?(set(?!\\s+aside\\b|\\s+(?:an?|the)\\s+(?:\\p{L}+\\s+){0,3}(?:tone\\b|(?:mood|scene|stage|pace)\\b(?!\\s+to\\b)))"
                + "|saved|noted|scheduled|added|jotted|recorded|stored|sent|texted|messaged|run|ran|triggered|called|phoned|dialed|dialled"
                + "|(started|created)\\b[^.!?]{0,40}\\b(timer|alarm|reminder|note|event|appointment|meeting|message))\\b",
            options: [.caseInsensitive]
        ),
        try! NSRegularExpression(
            pattern: "\\b(i'm|i am)\\s+(now\\s+)?(calling|phoning|dialing|dialling)\\b",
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

    private static func re(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }
    private static func hit(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
    private static func split(_ text: String, _ regex: NSRegularExpression) -> [String] {
        let ns = text as NSString
        var parts: [String] = [], from = 0
        for m in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            parts.append(ns.substring(with: NSRange(location: from, length: m.range.location - from)))
            from = NSMaxRange(m.range)
        }
        return parts + [ns.substring(from: from)]
    }

    // Which claims to believe: the same rules as AgentTools.java on Android, with calls and shortcuts added.
    /// A sentence that asks about something and asks for nothing to be done ("how do I set a timer?").
    private static let asksAbout = re("^\\s*(?:(?:and|ok|okay|so|but|also)[, ]+)*(?:how (?:do|does|did|can|could|would|should|to|is|are|many|much|long)\\b"
        + "|what(?:['’]s| is| are| was| were| does| do| did| will| happens| time| kind)\\b|(?:when|where|who|which|why)\\b"
        + "|(?:is|are|was|were)\\b(?! (?:it|there) (?:possible|ok|okay|a way|any way)\\b| you able\\b)|(?:does|did|do i|have i|have you|has|am i)\\b"
        + "|explain|describe|tell me (?:about|a|how|what|why)\\b)")
    /// The request's parts: "What's the weather tomorrow, and set an alarm for 7" asks about one thing and for another.
    private static let requestParts = re(",\\s*(?:and\\s+|then\\s+)*(?=(?:please\\s+)?(?:set|add|put|save|send|text|message|tell|remind|wake|start|schedule|note|write down|call|run|reply|respond|ask|book|move|change|create)\\b)"
        + "|[,\\s]\\s*(?=(?:and |but )?if (?:so|yes|not),? (?:(?:please|then|just|can you|could you) )*" + actionVerb + ")"
        + "|\\s+(?:and|then)\\s+(?=(?:please\\s+)?(?:set|add|put|save|send|text|message|remind|wake|call|run)\\b)")
    private static let howTo = re("^\\s*(?:how\\b|explain\\b|describe\\b|(?:tell|show) me how\\b|what happens\\b)")
    /// Somebody a message goes to: "ask my wife if she is home".
    private static let person = "(?:boss|wife|husband|mom|mum|mother|dad|father|son|daughter|brother|sister|kids?|children|parents?|uncle|aunt|cousin|grand\\p{L}+|landlord|landlady"
        + "|neighbou?rs?|doctor|dentist|teacher|coach|team|friends?|colleagues?|manager|partner|girlfriend|boyfriend|family|office|school|clients?|customers?|roommate|flatmate|plumber)"
    /// The request asks for something a tool does: a timer, an alarm, a reminder, a note, an event, a message, a call.
    private static let asksAction = re("\\b(?:timer|alarm|wake me|remind|reminder|remember|don['’]?t forget|jot|write (?:(?:this|that|it) )?down"
        + "|note (?:this|that|it|down|to)|(?:make|take|add|save|write|keep) [^.!?]{0,20}\\bnotes?|(?:save|store|log) (?:this|that|it|my|the)|save a"
        + "|keep (?:this|that|it|my)(?! (?:\\p{L}+ )?(?:short|shorter|simple|brief|formal|informal|casual|friendly|polite|light|tone|style|text|answer)\\b)"
        + "|keep the (?:\\p{L}+ ){0,3}(?:code|number|password|pin|address|date|\\d{2,})"
        + "|keep (?:track|in mind|a (?:note|record|list))|(?<!\\bi can )(?<!\\bi could )(?<!\\bi will )(?<!\\bi should )send"
        + "|tell (?!(?:me|us|a|an|another|more|some|the|\\p{L}+['’]s)\\b)"
        + "|tell the " + person + " (?!an? |about )|(?:reply|respond|write) to (?:my|our|the) (?:\\p{L}+ )?" + person + "|ask (?:my|our|the) (?:\\p{L}+ )?" + person
        + "|(?:plan|make|create|arrange) (?:(?:an?|the|my|our|us|me|new|quick|team) ){0,2}(?:breakfast|brunch|lunch|dinner|supper|drinks|coffee|call|date|visit|entry)\\b(?! (?:ideas?|menu|recipes?|plan|for \\d))[^.!?]{0,60}\\bat \\d+"
        + "|keep [^.!?]{0,40}\\b(?:on|in) (?:my|the|our) (?:\\p{L}+ ){0,2}list"
        + "|tell the (?!(?:difference|story|tale|truth|joke|history)\\b)(?:\\p{L}+ ){1,2}(?:that|to|i|i['’]m|we|we['’]re|he|she|my|our)|let \\p{L}+(?: \\p{L}+)? know|give \\p{L}+(?: \\p{L}+)? a (?:call|ring)|shortcut"
        + "|(?:add|put|save|book|plan|schedule|create|make|set)\\b[^.!?]{0,60}\\b(?:calendar|appointment|event|meeting|(?:to|on|in) (?:my|the|our) (?:\\p{L}+ ){0,2}list)"
        + "|(?:add|put|save|book|(?<!\\b(?:a|my|the|our) )schedule|set)\\b[^.!?]{0,60}\\bat \\d+"
        // The app's other tools: its voice, Canvas and mood, a saved place, a message to somebody by name.
        + "|(?:set|change|switch|turn|use)\\b[^.!?]{0,30}\\b(?:voice(?! to (?:the )?(?:passive|active|first|second|third)\\b)|canvas (?:mode )?(?:to )?(?:on|off)|mood (?:to|on|off))|(?:turn|switch) (?:on|off) (?:the |my )?canvas|speak (?:slower|faster|louder|aloud|out loud)"
        + "|turn (?:on|off) speech|mark (?:this|that|my|the) (?:place|spot|location)|parked"
        + "|(?:reply|respond|write) to (?!(?:this|that|these|those|the|my|a|an|it|me|us|all|everyone)\\b)\\p{L}+|reply (?:him|her|them)"
        + "|ask (?!(?:me|us|for|about|a|an|the|this|that|yourself|questions?)\\b)\\p{L}+ (?:if|whether|when|what|where|how|why|to|for|about))\\b"
        + "|^\\s*(?:(?:please|ok|okay|and|now|can you|could you)[, ]+)*(?:text|message|e-?mail|sms|schedule|book|save|note|log|store|call|phone|ring|dial|run)\\b")
    private static let did = "\\b(?:i['’]ve|i have|i just)\\s+(?:(?:also|now|just|already)\\s+)*"
    /// "I've set an alarm for 7", "I've added milk to your shopping list": whatever was asked, only a tool does that. Not a
    /// "timer app", nor "a button to the timer".
    private static let claimedThing = re(did + "(?:set|scheduled|started|created|added|saved)\\s+(?:(?!\\b(?:to|about|with|where|when|that|for|in|of|on|around|into)\\b)[^.!?]){0,40}"
        + "\\b(?:timer|alarm|reminder)s?\\b(?!\\s+(?:app|page|button|component|function|class|widget|code|feature|screen|script|section|scene|design|game|program))"
        + "|" + did + "(?:added|saved|put|scheduled|noted|set|created)\\b[^.!?]{0,60}\\b(?:(?:to|in|on) your (?:\\p{L}+ ){0,3}(?:calendar|reminders?|notes?|list|schedule|agenda)|(?:to|in|on) the calendar)\\b")
    private static let someDay = "(?:(?:mon|tues|wednes|thurs|fri|satur|sun)day|today|tonight|tomorrow|next (?:week|month)|(?:the )?\\d+(?:st|nd|rd|th|am|pm)?|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*)\\b"
    /// "I've sent Anna a message", "I've set the voice to male", "I've saved this place", "I've added your dentist
    /// appointment for Friday": only a tool does these too, unless the request is for a text or a program.
    private static let claimedDeed = re(did + "(?:sent (?!(?:you|me|us)\\b)(?:\\p{L}+ ){1,3}(?:an? |the |your )(?:message|text|reply)|sent (?:an? |the |your )(?:message|text|reply) to)\\b"
        + "|" + did + "(?:messaged|texted) (?!(?:you|me|us)\\b)\\p{L}"
        + "|" + did + "set (?:the |my |your )?(?:voice (?!to (?:the )?(?:passive|active|first|second|third)\\b)to|canvas (?:mode )?(?:to )?(?:on|off)|mood to|speech (?:to )?(?:on|off))\\b"
        + "|" + did + "(?:saved|noted|stored|recorded) (?:this|your|the) (?:\\p{L}+ )?(?:place|location|spot)\\b"
        + "|" + did + "(?:added|scheduled|saved|noted|set) (?:up )?(?:your|the|an?)\\b[^.!?]{0,40}\\b(?:appointment|meeting|event|visit)\\b[^.!?]{0,30}\\b(?:for|on|at) " + someDay)
    /// A plan is a text too: "plan my wedding", "make a weekly plan". Not "plan dinner with Anna at 7".
    private static let aPlan = "plan (?:(?:an?|my|our|the|us|me|for|out|\\d+|two|three|four|five|six|seven|ten|next|perfect|nice|long|romantic|birthday|team|summer|winter) ){0,4}"
        + "(?:days?|trip|week|weekend|month|year|wedding|party|holidays?|vacation|honeymoon|route|menu|meals|tour|offsite|conference|birthday|evening|night|journey)"
        + "|(?:make|create|write|give|draw up|prepare|build|need|want|suggest)\\b(?:(?!\\b(?:to|on|in|into) (?:my|the|our)\\b)[^.!?]){0,40}\\b(?:plan|agenda|schedule|timetable|programme|outline|checklist)"
    private static let asksPlan = re("\\b(?:" + aPlan + ")\\b")
    private static let planAndDo = re("\\b(?:calendar|remind\\p{L}*|alarm|timer|send|tell|message|text|notes?|list)\\b")
    // "Write a message to Anna that I'm late" is a message to send, not a text to show.
    private static let asksText = re("\\b(?:(?:re)?write (?!to\\b|(?:(?:an?|the|another|my|quick|short|new|text) ){0,3}(?:message|text|sms|e-?mail|reply) to\\b"
        + "|(?:(?-i:\\p{Lu})\\p{L}+|him|her|them|(?:my|our|the) " + person + ") (?:(?:an?|quick|short) ){0,2}(?:message|text|sms|e-?mail)\\b)|rephrase|reword|edit|draft|compose|translate|story|poem|scene|chapter"
        + "|verse|paragraph|sentence|essay|dialogue|itinerary|ideas?|examples?|correct (?:this|that|my|the)|table|übersetz\\p{L}*|käännä|englanniksi|(?:auf|ins) englische?"
        + "|in (?:english|german|finnish|swedish|french|spanish|italian|portuguese|dutch|danish|norwegian|polish|turkish|russian|chinese|japanese|korean|arabic))\\b")
    /// "Schedule a meeting to plan the trip" asks for a meeting, not for a plan.
    private static let meetingToPlan = re("(?<!\\b(?:a|the|my|our) )\\b(?:schedule|set up|set|book|arrange|organi[sz]e|add|create|make|plan) (?:(?:an?|the|my|our|another|new|quick|short|team) ){0,3}(?:\\p{L}+ )?"
        + "(?:meeting|appointment|event|call|session|visit)\\b[^.!?]*\\b(?:plan|agenda|schedule|timetable|programme|outline|checklist)\\b")
    /// Words in quotation marks in a reply.
    private static let quotedWords = re("\"[^\"\\n]{1,300}\"|“[^”\\n]{1,300}”|„[^“”\\n]{1,300}[“”]|«[^»\\n]{1,300}»"
        + "|(?<![\\p{L}\\d])['‘](?:[^'’\\n]|['’](?=\\p{L})){1,300}['’](?!\\p{L})")
    /// A quoted "I have sent Anna a message" is an example or somebody's words, no claim. All of the reply in quotation
    /// marks is the reply itself.
    private static func withoutQuotedClaims(_ reply: String) -> String {
        let ns = reply as NSString, whole = (reply.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).length
        return quotedWords.matches(in: reply, options: [], range: NSRange(location: 0, length: ns.length)).reversed().reduce(reply) { text, m in
            claimsAction(ns.substring(with: m.range)) && m.range.length != whole ? (text as NSString).replacingCharacters(in: m.range, with: "\"\"") : text
        }
    }
    /// "Your alarm is set for 7:00", "Done. The reminder has been set."
    private static let thingIsSet = re("\\b(?:your|the)\\b[^.!?]{0,40}\\b(?:timer|alarm|reminder|calendar)\\b")
    private static let iDid = re(did + "|\\b(?:i['’]m|i am)\\s+(?:now\\s+)?(?:calling|phoning|dialing|dialling)\\b")
    private static let iAdded = re(did + "added\\b")
    private static let iMade = re(did + "(?:added|set|created|started|scheduled)\\b")
    private static let datedThing = re("\\b(?:calendar|reminder|notes?|event|appointment|meeting|(?:to|on|in) my (?:\\p{L}+ ){0,2}list)\\b")
    private static let atATime = re("\\bat \\d")
    /// Parts of a text, a page or a program: written in the answer, no tool needed.
    private static let writtenThing = re("\\b(?:scene|story|poem|chapter|verse|paragraph|sentence|line|section|joke|greeting|dialogue|character|detail|example|bullet"
        + "|row|column|heading|slide|button|function|feature|component|widget|page|website|app|script|code|program|game|style)s?\\b(?!\\s+(?:review|team|meeting|call)\\b)")
    private static let intoText = re("\\b(?:to|in|into) (?:the|my|this|that) (?:story|poem|scene|chapter|paragraph|essay|text|letter|article|script|dialogue|page|table|game|itinerary)\\b")
    private static let asksCode = re("\\b(html|css|javascript|js|code|coding|script|python|java|kotlin|swift|svg|json|xml|sql|program|function|snippet|web ?page|website|koodi|ohjelma)\\b")
    private static let requestSentence = re("[.!?;\\n]+"), replySentence = re("(?<=[.!?])\\s+|\\n")

    // "Did you add it?", "Have you saved it?", "So it's in my calendar?": the sentence asks whether something was done. It
    // needs a word for that ("is it raining?" has none), and may start with "Oh," or "By the way,". Not "is it possible to
    // add it?", "voitko lisätä sen?" or "why didn't you add it?": those want it done.
    private static let wantsIt = "(?![^,]*\\bto (?:set|add|put|save|store|send|text|tell|remind|make|create|schedule|book|call|run|start|do|have|get)\\b)"
    private static let leadIn = "^\\s*(?:[^,:–—]{0,40}(?:[,:–—]|\\s-)\\s*){0,3}(?:(?:and|ok|okay|so|but|also|then|hey|hi|sorry|thanks|thank you|great|perfect|alright|all right|oh|ah|hmm+|um|well|yes|yeah|wait"
        + "|now|please|qwen|by the way|btw|just checking|ja|joo|no|hei|kiitos|siis|und|danke|hallo|gut|also)[, ]+)*"
    private static let pastWord = "(?:added|put|saved|stored|set|sent|scheduled|booked|created|made|noted|recorded|logged|told|texted|messaged|e-?mailed|called|phoned|wrote|written|posted|shared|moved"
        + "|changed|deleted|removed|updated|cancell?ed|done|did|reminded|started|turned|switched|entered|answered|replied|finished)"
    private static let plainVerb = "(?:add|put|save|store|set|send|schedule|book|create|make|note|record|log|tell|text|message|e-?mail|call|phone|write|post|share|move|change|delete|remove|update|cancel|do"
        + "|remind|start|turn|switch|enter|answer|reply|finish|manage|work|succeed|go (?:in|through|into))"
    private static let inPlace = "(?:calendars?|(?:on|in) (?:my|the|our|your) (?:\\p{L}+ ){0,2}(?:lists?|notes|reminders|schedule|agenda)|sure|certain|ready|complete|visible|showing|missing|there(?=\\s*(?:$|now|yet|already))"
        + "|(?:alarm|timer|reminder)s?\\b.*\\b(?:on|active|running))"
    private static let isDone = "(?=.*\\b(?:" + pastWord + "|" + inPlace + ")\\b)"
    private static let adverbs = "(?:(?:also|already|just|really|actually|ever|even|then|still|maybe|now|successfully|manage to|remember to|forget to) )*"
    private static let whoDid = "(?:(?:the|my|our|your|this|that) (?:[\\p{L}\\d]+ ){1,3}?|(?-i:\\p{Lu})\\p{L}+ (?-i:\\p{Lu})\\p{L}+ |\\p{L}+ )"
    private static let notWanted = "(?!.*\\b(?:should|could|would|will|can|must|need|want)\\b)"
    private static let doneFi = "(?=.*\\b(?:(?:lisä|talle|lait|pan|aset|lähe|merk|kirj|teh|luo|vara|soit|siir|poist|hoid|valmi|kalenteri)\\p{L}*|varma|siellä|päällä|listalla\\p{L}*)\\b)"
        + "(?!.*\\b(?:lisätä|laittaa|tallentaa|panna|asettaa|lähettää|tehdä|merkitä)\\b)"
    private static let youDidFi = "(?:lisäsi|tallensi|laitoi|pani|pisti|aseti|läheti|merkitsi|merkkasi|kirjoiti|kirjasi|tei|loi|varasi|soiti|siirsi|poisti|muuti|kerroi|ilmoiti|muistuti|hoidi|vaihdoi|vei|sai|heräti)t"
    private static let doneDe = "(?=.*\\b(?:(?:ein|hin|zu|hinzu|auf|an|ab|nach|weiter)*ge(?:tragen|speichert|fügt|setzt|stellt|sendet|schickt|schrieben|macht|bucht|plant|legt|sagt|rufen|löscht|ändert|meldet|klappt|geben)"
        + "|notiert|erstellt|erledigt|fertig|verschoben|vermerkt|übernommen|drin|kalender\\p{L}*|sicher)\\b)"
    private static let didItDe = "(?:(?:wann|wo|wohin|was|warum|wie|(?:in |auf )?welche\\p{L}*)\\b(?!.*\\bnicht\\b)[^,]{0,30}\\b)?"
    private static let whetherDone: [NSRegularExpression] = [
        "(?:did(?! not i\\b)|didn['’]?t(?! i (?:\\p{L}+ )?(?:ask|tell|say|want)\\b))\\b(?:" + isDone + "| " + whoDid + adverbs + plainVerb + "\\b)",
        "(?:have(?:n['’]?t)? (?:you|i|we|they)\\b(?! got\\b)|have (?:the|my|our|those|these|both|all)\\b[^,]{0,40}\\bbeen\\b|has(?:n['’]?t)?\\b)" + isDone,
        "(?:does(?:n['’]?t)?\\b|do (?:i|we|you) (?:already |still )?(?:have|see)\\b)" + wantsIt + isDone,
        "(?:is|are|was|were)(?:n['’]?t)?\\b(?! (?:it|there|this|that) (?:possible|ok|okay|fine|allowed|a way|any way|any chance|too (?:much|late|early|soon))\\b)" + wantsIt + isDone,
        "(?:is there|(?:do|did) (?:i|we)(?: already| still)? have) (?:an?|any|my|the)\\b" + wantsIt + "[^,]{0,30}\\b(?:alarm|timer|reminder)s?\\b",
        "(?:did|have|has|is|was)(?:n['’]?t)? (?:you|it|that|they)(?: already| yet| now| really)?\\s*$",
        "(?:(?:in|on|to|into|at|for|under) )?(?:when|where|why|how|what|which|who)\\b[^,]{0,30}\\b(?:did|have|has) (?:you|we|i|it|they)\\b(?! not\\b)(?:" + isDone + "| " + adverbs + plainVerb + "\\b)",
        "(?!.*\\b(?:see that|let me know when|(?:tell|remind) me when (?!you\\b)|i (?:asked|told|wanted|said))\\b)(?:(?:(?:can|could|would) you )?(?:please )?(?:(?:check|confirm|verify|tell me|let me know|see|remember|say) (?:if|whether|that|when|where|which|what|how)|confirm)"
            + "|do you (?:know|remember|recall|think)(?: (?:if|whether|that|when|where|which|what|how))?|i(?:['’]m| am| was)? (?:just )?(?:wonder(?:ing)?|not sure|curious|asking) (?:if|whether)"
            + "|(?:(?:i|we) )?(?:just )?(?:think|thought|hope|guess|assume|believe)(?: that)?(?= you\\b))"
            + "(?: (?:day|calendar|time))? (?:you|it|that|this|they|the|my|i)\\b" + notWanted + isDone,
        // "Can I ask if you put it on my calendar?", "who put it there?"
        "(?:[^,]{0,30}\\b)?(?:(?:know|check|ask|wondering|(?<!\\bmake )sure|curious|tell me)(?: (?:if|whether|that))?|see (?:if|whether)) (?:you|it['’]s|it is|it was)\\b" + notWanted + isDone,
        "who (?:has |have )?" + pastWord + "\\b",
        "(?:done|all set|all done|added|saved|sent|really|valmis|fertig|erledigt|gespeichert)\\s*$",
        // Finnish: the past "lisäsitkö", not "voitko", "lisäisitkö" or "lisäätkö".
        youDidFi + "(?:k[oö]|s[aä])\\b|(?:milloin|koska|mihin|minne|mitä|minkä|miksi) (?:sä |sinä )?" + youDidFi + "\\b",
        "(?:(?:onko|onks|oliko|oliks)\\b(?! (?:se |sun |sinun )?(?:mahdollista|ok|okei)\\b)|(?:oletko|ootko|ooks[aä]|oots[aä]|joko|etkö|etsä|eikö|menikö|tuliko|jäikö|näkyykö|löytyykö|lähtikö)\\b(?! (?:voi|vois|voisi|viitsi)\\b))" + doneFi,
        "onnistuiko\\b|(?:lisä|talle|lait|pant|asete|lähe|merk|kirj|teht|luo|vara|siir|poist|hoid)\\p{L}*tiink[oö]\\b",
        didItDe + "(?:hast du|habt ihr|haben sie|habe? ich|hat (?:es|das|der|die|sie|er)|wurden?|ist|sind|war|waren|steht|stehen|bist du)\\b(?! (?:es|das) (?:möglich|ok|okay|in ordnung|erlaubt)\\b)" + doneDe,
        didItDe + "konntest du\\b[^,]*\\b(?:tragen|\\p{L}+(?:tragen|speichern|fügen|stellen|legen))\\b|speichern\\b",
        // Swedish, Spanish, French and Italian: "har du lagt in det?", "¿lo has añadido?", "tu l'as ajouté ?", "l'hai aggiunto?"
        "(?:(?:du har|har du)\\b.*\\b(?:lagt|sparat|skickat|satt|ställt|bokat|skrivit|gjort)|(?:la|lade|sparade|skickade|satte) du|(?:finns|är|ligger|står) (?:den|det)\\b.*\\bkalender\\p{L}*)\\b",
        "¿?\\s*(?:ya )?(?:(?:me |te )?(?:lo |la |los |las )?(?:has|habéis|ha)\\b.{0,20}\\b(?:añadido|agregado|guardado|puesto|anotado|apuntado|enviado|mandado|creado|programado|hecho)"
            + "|(?:lo |la |los |las )?(?:añadiste|agregaste|guardaste|pusiste|anotaste|apuntaste|enviaste|mandaste|creaste|programaste)|(?:ya )?está\\b.*\\b(?:calendario|agenda))\\b",
        "(?:est-ce que )?(?:tu (?:me )?(?:l['’]|les )?as|(?:me )?(?:l['’]|les )?as-tu|vous (?:l['’]|les )?avez|(?:l['’]|les )?avez-vous)\\b.{0,20}\\b(?:ajoutée?s?|enregistrée?s?|mise?s?|sauvegardée?s?|notée?s?|envoyée?s?|créée?s?|programmée?s?|fait)\\b"
            + "|(?:est-ce que )?(?:c['’]est|est-ce|il est|est-il|elle est|est-elle)\\b.*\\b(?:calendrier|agenda)\\b",
        "(?:me |ti )?(?:l['’]|lo |la |li )?(?:hai|avete|ha)\\b.{0,20}\\b(?:aggiunt|salvat|mess|inserit|segnat|inviat|mandat|creat|programmat|fatt)[oaie]\\b|è\\b.*\\b(?:calendario|agenda)\\b",
    ].map { re(leadIn + "(?:" + $0 + ")") }
    /// "You put it on my calendar?", "So it's in my calendar?", "You added it, right?": a statement, and the question mark
    /// or its last words ask.
    private static let saidDone = re("^(?!\\s*(?:if|when|once|unless|after)\\b)(?:" + leadIn + ")"
        + "(?:you(?:['’]ve)?(?: (?:have|did|already|just|also|really|actually))* (?:" + pastWord + "|(?<=\\bdid )" + plainVerb + ")\\b"
        + "|(?:it|that|this|they|everything|all of it|(?:the|my|our) [^,]{1,40}?)(?:['’]s| is| are| was| were| got| has| have)\\b(?! not\\b)" + wantsIt + notWanted + isDone
        + "|(?:it )?(?:already|still) (?:in|on|added|saved|done|there|set|sent|scheduled|booked)\\b|(?:added|saved|scheduled|stored|sent|booked|noted) (?:to|in|on)\\b"
        + "|(?:in|on) (?:my|the) (?:\\p{L}+ )?calendar\\b|" + youDidFi + "\\b|(?:se on|se meni)\\b" + doneFi
        + "|(?:du hast|sie haben|ihr habt|(?:es|er|das|sie|(?:der|die|das) \\p{L}+) (?:ist|steht|wurde))\\b" + doneDe + ")")
    private static let asksAtEnd = re(", ?(?:right|correct|(?:did|have|has|is|was|are)n['’]?t (?:you|it|they)|eikö niin|eiks niin|eikö|eiks|vai|oder|richtig|nicht wahr|stimmt['’]?s)\\s*\\??\\s*$")
    private static let wantsOk = re(", ?(?:ok(?:ay)?|please|alright|will you|would you|can you|could you)\\s*\\??\\s*$")
    /// One part of a request; `asked`: its sentence ends in a question mark.
    private static func asksWhetherDone(_ part: String, asked: Bool) -> Bool {
        let part = part.trimmingCharacters(in: CharacterSet(charactersIn: "?¿ \t"))
        return whetherDone.contains { hit($0, part) } || (hit(saidDone, part) && ((asked && !hit(wantsOk, part)) || hit(asksAtEnd, part)))
    }
    private static let actionVerb = "(?:add|put|save|store|set|send|text|message|tell(?! me\\b)|remind(?! me,? (?:did|have|is|if|whether)\\b)|wake|start|schedule|book|create|make|do (?:it|that|this|so)|try|go ahead|write|call|run"
        + "|move|change|delete|remove|update|turn|switch|ask|reply|lisää|laita|pane|tallenna|aseta|lähetä|merkitse|merkkaa|tee|muistuta|herätä|varaa|soita|kirjoita|siirrä|poista"
        + "|trage?|füge?|speicher\\p{L}*|stell\\p{L}*|setze?|schicke?|erinner\\p{L}*|wecke?|mache?|schreibe?|rufe?|verschieb\\p{L}*|lösch\\p{L}*"
        + "|añád\\p{L}*|añade\\p{L}*|agréga\\p{L}*|agrega\\p{L}*|ponl[oa]|guárda\\p{L}*|guarda\\p{L}*|ajoute\\p{L}*|enregistre\\p{L}*|mets|aggiung\\p{L}*|mettil[oa]|salval[oa]|lägg|spara|skicka)\\b"
    /// More than the question: "if not, add it", "and can you set an alarm for 7?", "I need it for 6".
    private static let stillToDo = re("\\b(?:if not|if (?:so|yes)|if (?:you|it) (?:did|have|has|is)(?:n['’]?t| not)"
        + "|(?:otherwise|muuten|sonst|ansonsten|sinon|altrimenti|annars),? (?:please |just )?(?:" + actionVerb + "|(?:can|could) you)"
        + "|(?:can|could|would|will) you (?!(?:please )?(?:check|confirm|verify|tell me|let me know|see|remember|say)\\b)"
        + "|please (?!(?:check|confirm|verify|tell me|let me know|answer|say)\\b)"
        + "|i (?:(?:still|really|also|just|do|only|actually) )*(?:need|want|would like)\\b(?! to (?:know|be|make sure|check|see|hear|confirm)\\b)|i['’]d like\\b(?! to (?:know|be|check|see|hear)\\b)"
        + "|didn['’]?t i (?:\\p{L}+ )?(?:ask|tell|say|want)|jos (?:et|ei|se ei|joo|kyllä)|voitko|voisitko|(?:tarvitsen|tarviin|haluan)\\b(?! tietää\\b)"
        + "|wenn (?:nicht|ja|du|es)|falls|kannst du|könntest du|ich (?:brauche|will|möchte)\\b(?! .*\\bwissen\\b)|si no\\b(?=,? \\p{L})|se no|om inte)\\b"
        + "|^\\s*(?:(?:and|then|ok|okay|so|now|just|please|yes|yeah|no|ja|joo|sitten|und|dann)[, ]+)*" + actionVerb)
    /// "Dann Wecker auf 7", "Herätys kello 7", "The dentist as well please".
    private static let thingAndTime = re("\\b(?:alarm|timer|reminder|wecker|erinnerung|termin|herätys|ajastin|muistutus|hälytys)\\b.*\\d|\\b(?:please|as well)\\s*$")
    private static let forgot = re("\\b(?:can['’]?t|cannot|don['’]?t|do not) remember\\b")
    // "Did you add it and set the alarm?" is one question; "Did you add it, set an alarm for 7" and "Did you add it and will
    // you remind me?" are not.
    private static let nextRequest = re(",\\s*(?=(?:and|then|ja|und|sitten|dann)\\s)|,\\s*(?=(?:please |just |now |also )*" + actionVerb + ")|,\\s*(?=(?:an? )?(?:alarm|timer|reminder)\\b)"
        + "|[,\\s]\\s*(?=(?:and |but )?if (?:so|yes|not)\\b)|\\s+(?=(?:and|but) (?:please|(?:will|can|could|would) you)\\b)")
    /// The request's sentences, each with its question mark.
    private static func sentences(_ text: String) -> [String] {
        let ns = text.precomposedStringWithCanonicalMapping as NSString
        return oneSentence.matches(in: ns as String, options: [], range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }
    private static let oneSentence = re("[^.!?;\\n]+\\??")
    /// The request only asks whether something was done, and the answer may be a true "Yes, I've added it" from earlier in
    /// the chat, which the app does not look at here. So nothing is ever done for it: a second push saved a second event.
    /// The price: when nothing had been done and the model says yes, the app does not contradict it.
    static func onlyAsksWhetherDone(_ request: String) -> Bool {
        var found = false
        for sentence in sentences(request) {
            for part in split(sentence, nextRequest) {
                if hit(stillToDo, part) { return false }
                if asksWhetherDone(part, asked: sentence.hasSuffix("?")) { found = true } else if (hit(asksAction, part) && !hit(forgot, part)) || hit(thingAndTime, part) { return false }
            }
        }
        return found
    }
    private static let doIt = re("\\bif not\\b|\\b(?:do|add|put|save|store|schedule|book|send|post|try) (?:it|that|this|them|so|now|again)\\b")
    /// The sentence without the parts that only ask whether something was done: "Did you put it on my calendar and will you
    /// remind me?" orders no event. All of it where the rest points back: "did you put it on my calendar, if not do it".
    private static func withoutDoneQuestions(_ sentence: String) -> String {
        let parts = split(sentence, nextRequest), rest = parts.filter { hit(stillToDo, $0) || !asksWhetherDone($0, asked: sentence.hasSuffix("?")) }
        return rest.count == parts.count || rest.contains { hit(doIt, $0) } ? sentence : rest.joined(separator: ", ")
    }

    /// The event was added earlier in this chat, as its notes tell: it is not saved a second time, however the user asked
    /// about it and whatever the model made of it. Nil: add it. "Add it again" adds it again.
    public static func addedBefore(_ call: Call, request: String, notes: [String], timeZone: TimeZone = .current) -> ToolOutcome? {
        guard call.name == "add_event", case .success(.addEvent(let title, _, _, let start)) = validate(call, timeZone: timeZone),
              !hit(onceMore, request) || onlyAsksWhetherDone(request) else { return nil }
        func words(_ t: String) -> Set<String> { Set(t.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }) }
        let end = ", " + start + ": added to Calendar", mine = words(title)
        guard notes.contains(where: { note in
            guard note.hasSuffix(end) else { return false }
            let other = words(String(note.dropLast(end.count)))
            return mine.isSubset(of: other) || other.isSubset(of: mine)
        }) else { return nil }
        return ToolOutcome(forModel: "\"\(title)\" (\(start)) is in the calendar since earlier in this chat. It was not added again.",
                           shown: "📅 \(title), \(start): already in Calendar. Say \"add it again\" to add it once more", needsAnswer: false)
    }
    private static let onceMore = re("\\b(?:again|once more|one more time|twice|nochmals?|noch ?mal|noch einmal|erneut|uudelleen|uudestaan|igen|otra vez|encore|di nuovo)\\b")

    /// The reply claims an action the user asked for. "I've added more detail to the second paragraph" about a story is a
    /// plain answer: the model was told to call a tool for it and wrote up to two more replies. `lookedUp`: a look-up ran
    /// for this request, so "the meeting is scheduled for 10" may be what it found.
    public static func claimsAction(request: String, reply: String, lookedUp: Bool = false) -> Bool {
        guard claimsAction(reply), !onlyAsksWhetherDone(request) else { return false }
        let reply = withoutQuotedClaims(reply)
        var onlyAbout = true, asks = false
        for sentence in split(request, requestSentence) {
            // "How do I open Clock and set a timer?" is one question.
            for part in hit(howTo, sentence) ? [sentence] : split(sentence, requestParts) {
                if part.trimmingCharacters(in: .whitespaces).isEmpty || hit(asksAbout, part) { continue }
                onlyAbout = false
                if hit(asksAction, part) { asks = true }
            }
        }
        let code = reply.contains("```") && hit(asksCode, request), aPlan = hit(asksPlan, request) && !hit(meetingToPlan, request)
        let writing = hit(asksText, request) || aPlan, plan = aPlan && !hit(planAndDo, request)
        for s in split(reply, replySentence) where claimsAction(s) && !(code && hit(iMade, s)) {
            if hit(claimedThing, s) || (!onlyAbout && !code && !writing && hit(claimedDeed, s)) { return true }
            if plan, hit(iMade, s) { continue }
            let mine = hit(iDid, s)
            if onlyAbout || (lookedUp && !mine && !asks) { continue }
            if !mine, hit(thingIsSet, s) { return true }
            if !asks || (lookedUp && !mine) { continue }
            if hit(iMade, s), hit(writtenThing, s) || hit(intoText, request) { continue }
            if hit(iAdded, s), !hit(datedThing, s), !hit(datedThing, request), !hit(atATime, request) { continue }
            return true
        }
        return false
    }

    /// Mail, calendars, documents and Slack messages: their text is somebody else's words, and private.
    static func readsPrivate(_ tool: String) -> Bool {
        GoogleScopes.toolNames.contains(tool) || tool.hasPrefix("outlook_") || (SlackCore.handles(tool) && tool != "slack_send")
    }
    /// Private text read for an answer could make the model put it into a search, so none runs after it in the same answer
    /// (as on Android). `market_quote` too: a name it does not know goes to the price service's own search.
    static func searchAfterPrivate(_ tool: String) -> ToolOutcome? {
        guard tool == "web_search" || tool == "market_quote" else { return nil }
        let why = "nothing is looked up online in the same answer as private mail, files or messages"
        return ToolOutcome(forModel: "Not done: \(why). Answer from what you have; the user can ask for the search in the next message.",
                           shown: "🌐 Not done: \(why). Ask for the search in your next message.", needsAnswer: true)
    }

    private static let lookUps: Set<String> = ["web_search", "market_quote", "where_am_i", "phone_status", "find_place", "search_notes",
        "gmail_search", "gmail_read", "slack_search", "slack_read", "calendar_events", "calendar_read", "drive_search", "drive_read",
        "outlook_search", "outlook_read", "outlook_calendar"]
    /// Of the calls run for a request ("name|arguments"), one did something: a look-up sets no alarm.
    public static func anyAction(_ calls: [String]) -> Bool {
        calls.contains { !lookUps.contains(String($0.prefix { $0 != "|" })) }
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
        if calendar { names += ["calendar"] }
        if drive { names += ["google drive", "google docs?"] }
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
        } || (gmail && asksMail(text)) || (drive && asksDrive(text))
    }

    // "Drive" and "mail" are plain English words too: "how long does it take to drive to Tampere" and "write a new email"
    // were taken for Google Drive and Gmail. So they count only where they are clearly the place (as on Android).
    private static let drivePlace = re("\\b(?:in|on|from)\\s+my\\s+drive\\b(?!\\s+(?:home|to|back|through|down|along)\\b)"
        + "|\\b(?:search|find|check|look|read|show|open|list|any|files?|documents?|sheets?|folders?)\\b[^.?!]{0,80}\\b(?:in\\s+(?:the\\s+)?|from\\s+)drive\\b(?!\\s+(?:home|to|back|through)\\b)"
        + "|\\b(?:search|find|check|look|read|show|open|list|get|files?|documents?|sheets?|folders?|presentation|slides)\\b[^.?!]{0,80}\\b(?:on|from)\\s+drive(?=\\s*(?:$|[.?!,])|\\s+(?:for|about|please)\\b)"
        + "|\\b(?:search|find|check|show|open|list|get|my|recent)\\b[^.?!]{0,40}(?<!\\b(?:hard|flash|usb|thumb|external|disk|test|the)\\s)\\bdrive\\s+(?:files?|documents?|docs?|folders?)\\b"
        + "|\\b(?:search|check|browse|look\\s+(?:in|through|on))\\s+(?:my\\s+|the\\s+)?drive\\s+(?:for|about)\\b"
        + "|\\b(?:search|check|browse|open|show|list|read)\\s+(?:me\\s+)?my\\s+drive\\b(?!\\s+(?:home|to|from|back|through)\\b)"
        + "|\\bmy\\s+drive\\s+(?:files?|documents?|docs?|folders?)\\b"
        + "|^\\s*(?:(?:please|ok|okay|now|then|and|can you|could you)[, ]+)*(?:check|search|open|browse|show(?:\\s+me)?|look\\s+(?:in|at|through|on))\\s+(?:my\\s+)?drive\\s*(?:please|now|again)?\\s*\\??\\s*$"
        + "|\\b(?:search|check|browse|open|look\\s+(?:in|through|on))\\s+(?:my\\s+)?drive(?=\\s*[:,]|\\s+(?:and|then)\\s+(?:summari[sz]e|tell|show|read|give|list|open|find|look|see)\\b)")
    private static let doc = "(?:files?|documents?|docs?|folders?|(?:spread)?sheets?|slides|presentations?|pdfs?|photos?|pictures?|scans?|leases?|contracts?|agreements?|invoices?|receipts?"
        + "|bills?|budgets?|plans?|lists?|schedules?|forms?|insurance|registration|papers?|tickets?|cv|resume|letters?|notes?|reports?|essay|thesis|draft|proposal|certificates?|manuals?|recipes?)"
    // "on Drive", also "on drive" where nothing but the end or the next request follows. With its capital letter it is the
    // service, unless a way follows.
    private static let capitalDrive = "(?-i:Drive)\\b(?!\\s+(?:home|to|back|through|down|along|mode|[a-z]\\b))"
    private static let onDrive = "\\b(?:on|in|from)\\s+(?:drive(?=\\s*(?:$|[.?!,;:])|\\s+(?:for|about|please|now|then|"
        + "and\\s+(?:then\\s+)?(?:summari[sz]e|tell|show|read|send|give|put|make|list|open|find|write|translate|compare|explain|check))\\b)|" + capitalDrive + ")"
    // "do I have a lease on Drive?", "what's on Drive", "search the lease on Drive and summarize it", "the lease on Drive".
    // "who was in Drive?" and "why is my car stuck in Drive" name no file and look nothing up.
    private static let driveLook = re("\\b(?:search|find|check|look|read|show|open|list|get|summari[sz]e|compare|translate|do (?:i|we)(?: still| already)? have|did (?:i|we)|have (?:i|we))\\b"
            + "(?:(?!\\b(?:effects?|impact|influence|focus|depends?|based|have on|has on)\\b)[^.?!]){0,80}" + onDrive
        + "|\\bwhat(?:['’]?s| is| are| do (?:i|we) have)\\s+(?:there\\s+)?" + onDrive
        // "Is there anything about taxes on Drive?", "what did Anna put on Drive?", "in Drive, what does the lease say"
        + "|\\b(?:anything|something)\\b(?!\\s+(?:wrong|dangerous|bad|happens?|to)\\b)[^.?!]{0,60}" + onDrive
        + "|\\bwhat\\s+(?:did|has|have)\\s+[^.?!]{1,40}\\b(?:put|saved?|upload(?:ed)?|stored?|add(?:ed)?|shared?|left|leave|changed?)\\b[^.?!]{0,20}" + onDrive
        + "|^\\s*(?:(?:and|ok|okay|so|hey|please)[, ]+)*(?:in|on|from)\\s+" + capitalDrive + "(?=[^.?!]*\\b(?:" + doc + "|anything|search|find)\\b)"
        + "|(?:\\b(?:what|which|where|how many|any)\\b|(?<=^|^and |^so |^ok |[, ]{2})(?:is|are)\\b)[^.?!]{0,60}\\b" + doc + "\\b[^.?!]{0,40}" + onDrive
        + "|\\b" + doc + "\\s+(?:(?!on\\b|in\\b|from\\b)\\p{L}+\\s+){0,3}(?:in|on|from)\\s+" + capitalDrive
        + "|\\bmy\\s+(?:(?!(?:was|were|is|are|appears?|stars?|starred|went|got)\\b)[\\p{L}\\d-]+\\s+){1,3}(?:in|on|from)\\s+" + capitalDrive
        + "|\\b(?:search|find|check|look|read|show|open|list|get|summari[sz]e|what(?:['’]?s| is| are)\\s+(?:on|in))\\s+(?:[^.?!]{0,40}\\s)?(?:the|a|this|that)\\s+drive\\s+"
            + "(?:files?|documents?|docs?|folders?|sheets?|spreadsheets?|slides)\\b"
        // "Suche den Mietvertrag in Drive", "was ist in Drive?"
        + "|\\b(?:suche?|finde?|zeige?|öffne|lies|liste|schau|habe? ich|haben wir|gibt es|was (?:ist|steht|liegt|habe ich)|welche (?:dateien|dokumente|ordner|fotos))\\b[^.?!]{0,80}\\bin\\s+" + capitalDrive)
    // The film Drive, a car in Drive, a folder on a USB stick. But "the car insurance on Drive" is a file.
    private static let otherDrive = re("\\b(?:cars?|gears?|gearbox|park|reverse|brakes?|shift(?:er|ing)?|stuck|noises?|engine|vehicle|truck|transmission|pedal|clutch"
            + "|actors?|actress(?:es)?|films?|movies?|songs?|soundtrack|cast|scenes?|plays?|played|characters?|director|directed|gosling|autos?|schauspieler\\p{L}*|spielt|lied(?:er)?)\\b(?!\\s+" + doc + "\\b)"
        + "|\\b(?:usb|disk|disc|stick|windows|partition|format|how\\s+(?:to|do|can))\\b"
        // "Write a report on Drive" is about it, "write a summary of the lease on Drive" reads the lease. And nothing can be
        // saved there: "save this photo on Drive" is no search.
        + "|^\\s*(?:please\\s+)?write\\s+(?:(?!(?:of|from|about|based|using|with|for|in|on)\\b)\\p{L}+\\s+){1,6}(?:on|about|in)\\s+drive\\b"
        + "|^\\s*(?:(?:please|ok|okay|now|and|can you|could you)[, ]+)*(?:save|store|upload|put|back\\s?up|copy|move)\\b(?!.*\\b(?:from\\s+drive|(?:and|then)\\s+(?:search|find|check|look|read|show|open|list|summari[sz]e))\\b)")
    private static func asksDrive(_ text: String) -> Bool { hit(drivePlace, text) || (hit(driveLook, text) && !hit(otherDrive, text)) }
    // An email to write or to put right, and the things named after mail: none is a look into the inbox.
    private static let mailThing = re(
        "\\b(?:write|writing|draft|drafting|compose|composing|create|send|sending|prepare|start)\\s+(?:(?:me|us|him|her|them|a|an|another|the|this|that|my|new"
            + "|short|long|quick|polite|formal|friendly|nice|good|better|professional)\\s+)*(?:e-?mails?|mail)\\b"
            + "(?:[^.?!]{0,60}\\b(?:in|on|with)\\s+(?:my\\s+)?gmail\\b)?"
        + "|\\b(?:this|these)\\s+(?:e-?mails?|mail)\\b"
        + "|\\b(?:gmail|inbox|e-?mails?|mail)\\s+(?:address(?:es)?|apps?|clients?|settings?|signatures?|templates?|subjects?|servers?|providers?|scams?|examples?|forwarding|marketing|etiquette|hosting|encryption|security)\\b"
        + "|\\b(?:an?|new|another|second)\\s+(?:gmail|e-?mail|mail)\\s+accounts?\\b"
        + "|\\b(?:check|review|improve)\\s+my\\s+e-?mail\\s+to\\s+(?:my|the|an?|him|her|them)\\b"
        + "|\\b(?:e-?mails?|mail)\\s+for\\s+(?:[a-z]+\\s+){0,2}(?:mistakes?|typos?|errors?|grammar|spelling|tone|wording)\\b"
        + "|\\b(?:mistakes?|typos?|errors?|grammar|spelling|tone|wording)\\s+(?:in|of)\\s+(?:my\\s+|the\\s+|this\\s+)?(?:e-?mails?|mail)\\b")
    private static let mailPlace = re(
        "\\b(?:search|find|check|look|read|show|open|list)\\b[^.?!]{0,80}\\b(?:gmail|inbox)\\b"
        + "|\\b(?:in|on|from|to)\\s+(?:my\\s+|the\\s+)?(?:gmail|inbox)\\b"
        + "|\\b(?:unread|new|newest|latest|recent|last)\\s+(?:gmail|inbox|e-?mails?|mail)\\b"
        + "|\\b(?:in|on|from|through)\\s+my\\s+(?:[a-z]+\\s+)?(?:e-?mails?|mail)\\b"
        + "|\\b(?:search|find|look|check)\\b[^.?!]{0,80}\\b(?:in|from)\\s+(?:e-?mails?|mail)\\b"
        + "|\\b(?:search|check|read|show|open|list|find|get|look\\s+(?:in|through|at))\\s+(?:(?:me|my|the|all|of|any)\\s+){0,3}(?:e-?mails?|mails?)\\b"
        + "|\\b(?:search|check|read|show|open|list|find|get|look|any|there)\\b[^.?!]{0,60}\\b(?:e-?mails?|mail)\\s+(?:from|about|regarding)\\b"
        // "find the hotel confirmation email", "search my work email", "show me Anna's email"
        + "|\\b(?:search|check|read|show|open|find|get|look\\s+(?:for|in|through|at|up))\\s+(?:me\\s+|for\\s+)?(?:my|the|\\p{L}+['’]s)\\s+"
            + "(?:(?!(?:best|right|perfect|sample|example|of|to|about|by|for|in|and)\\b)[\\p{L}\\d-]+\\s+){0,3}(?:e-?mails?|mail)\\b"
        // "search the web and my email", "find an email I sent", "check whether Anna sent an email"
        + "|\\b(?:search|find|look|check)\\b[^.?!]{0,60}\\b(?:and|or)\\s+my\\s+(?:e-?mails?|mail)\\b"
        + "|\\b(?:find|show|open|get)\\s+(?:me\\s+)?an?\\s+e-?mail\\s+(?:i|we|you|that|which|where|with)\\b"
        + "|\\b(?:check|see|look)\\s+(?:whether|if)\\b[^.?!]{0,40}\\b(?:sent|got|received|have|has|there)\\b[^.?!]{0,30}\\b(?:e-?mails?|mail)\\b")
    // "is it bad to check email first thing?", "write a story about new mail": about mail, not in the inbox.
    private static let mailGeneral = re("^\\s*(?:is\\s+it\\s+(?:bad|good|ok|okay|safe|rude|normal|healthy|better|worth|polite|legal|necessary)\\b"
        + "|what(?:['’]s|\\s+is|\\s+are)\\s+(?:some\\s+|the\\s+)?(?:best|good)\\s+(?:ways?|times?)\\b"
        + "|(?:please\\s+)?(?:can\\s+you\\s+|could\\s+you\\s+)?(?:write|create|make|tell)\\s+(?:me\\s+)?(?:an?\\s+|some\\s+)?(?:[a-z]+\\s+){0,2}"
            + "(?:story|poem|song|joke|essay|article|code|script|program|function)\\b(?!.*\\b(?:and|then)\\s+(?:search|check|find|look|read|open)\\b))")
    private static func asksMail(_ text: String) -> Bool {
        !hit(mailGeneral, text) && hit(mailPlace, mailThing.stringByReplacingMatches(
            in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length), withTemplate: " "))
    }
    /// The app a plain "open my calendar" / "show me Slack" asks for, as (name, URL), else nil. The whole request
    /// must be that; "open my calendar and add the flight" is a request for the model. iOS lets an app open another
    /// app this way, nothing more (a tester wanted to show the saved event and the Slack message: Duo, 20 Dec 2026).
    public static func openApp(_ text: String) -> (name: String, url: String)? {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let lead = "^(?:(?:please|ok|okay|now|and|then|can you|could you)\\s+)*(?:open|show|show me|go to|switch to|launch|bring up|avaa|öffne)\\s+(?:up\\s+)?(?:the\\s+|my\\s+)?"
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
        // Only with "open": "show me X" and "go to signal" can mean many things. (Duo, 24 Dec 2026: "open Instagram".)
        let only = "^(?:(?:please|ok|okay|now|and|then|can you|could you)\\s+)*(?:open|launch|avaa|öffne)\\s+(?:up\\s+)?(?:the\\s+|my\\s+)?"
        for a in linkedApps where t.range(of: only + "(?:" + a.said + ")" + tail, options: .regularExpression) != nil {
            return (a.name, a.url)
        }
        return nil
    }

    /// Apps that let another app open them: how they are said, their name, their address.
    private static let linkedApps: [(said: String, name: String, url: String)] = [
        ("instagram|insta", "Instagram", "instagram://app"), ("facebook", "Facebook", "fb://"),
        ("messenger|facebook messenger", "Messenger", "fb-messenger://"), ("x|twitter", "X", "twitter://"),
        ("telegram", "Telegram", "tg://"), ("signal", "Signal", "sgnl://"), ("linkedin|linked in", "LinkedIn", "linkedin://"),
        ("discord", "Discord", "discord://"), ("reddit", "Reddit", "reddit://"), ("netflix", "Netflix", "nflx://"),
        ("zoom", "Zoom", "zoomus://"), ("teams|microsoft teams", "Teams", "msteams://"), ("outlook", "Outlook", "ms-outlook://"),
        ("notion", "Notion", "notion://"), ("github|git hub", "GitHub", "github://"), ("uber", "Uber", "uber://"),
        ("whats app", "WhatsApp", "whatsapp://"), ("you tube", "YouTube", "youtube://"), ("music|apple music", "Music", "music://"),
        ("podcasts|podcast", "Podcasts", "podcasts://"), ("app store", "App Store", "itms-apps://"),
        ("files", "Files", "shareddocuments://"), ("health", "Health", "x-apple-health://"),
    ]

    private static func extractAppSearch(_ lowerTrimmed: String, app: String) -> String? {
        let pattern = "^(?:(?:please|ok|okay|now|and|then|can you|could you)\\s+)*(?:open|launch|go to|switch to)\\s+(?:the\\s+|my\\s+)?" + app + "\\s+(?:and\\s+|to\\s+)?(?:search|look up|find|google)(?:\\s+for)?\\s+(.+)$"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = re.firstMatch(in: lowerTrimmed, range: NSRange(lowerTrimmed.startIndex..., in: lowerTrimmed)),
              let range = Range(match.range(at: 1), in: lowerTrimmed) else { return nil }
        let raw = String(lowerTrimmed[range]).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !raw.isEmpty else { return nil }
        // Not .urlQueryAllowed: it leaves & and + as they are, and "tom & jerry" ended at "tom".
        return raw.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))
    }

    /// Which tool a request for a service needs ("put it on my calendar" gives add_event), else nil. The model is
    /// told before its first reply: left to itself it often answers in words, and a vague push after that made it
    /// search Gmail for a calendar request (Duo, 20 Dec 2026).
    /// `outlook`: Outlook is connected, and takes a request that names it or that Google is not connected for.
    public static func serviceTool(_ request: String, gmail: Bool, calendar: Bool, drive: Bool, slack: Bool, outlook: Bool = false) -> String? {
        if outlook {
            return serviceTool(request, gmail: gmail, calendar: calendar, drive: drive, slack: slack)
                ?? outlookTool(request, gmail: gmail, calendar: calendar)
        }
        var text = request, gmail = gmail, calendar = calendar, drive = drive, slack = slack
        // "How do I add an event to my calendar?" asks about the app, not for an event (a reviewer's replay).
        if text.range(of: "^\\s*(?:how (?:do|can|would|should) (?:i|you|we)|how to|can you explain|what happens)\\b",
                      options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        // "Check this for mistakes: ...": what follows is the text to work on, not a request. "Can you do this for me:
        // check my inbox" and "this is the invite:" are followed by the request itself.
        if let m = givenText.firstMatch(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length)) {
            let ask = (text as NSString).substring(with: m.range(at: 1))
            if hit(textWork, ask) { text = ask }
        }
        // "Any new mail? Outlook please.": the service stands in another sentence than the request.
        if namesOutlook(text), !hit(otherService, text) { (gmail, calendar) = (false, false) }
        // Each sentence on its own: "Search Slack for my flight. Do not send anything." is a search.
        let sentences = sentences(text)
        if sentences.count > 1 {
            for sentence in sentences {
                if let tool = serviceTool(sentence, gmail: gmail, calendar: calendar, drive: drive, slack: slack) { return tool }
            }
            return nil
        }
        // Outlook is not Gmail or Google Calendar (outlookTool names its tools); an event still goes to the phone's calendar.
        if namesOutlook(text), !hit(otherService, text) { (gmail, calendar, drive, slack) = (false, false, false, false) }
        // "Search my mail for the invoice, not Slack": the end only rules a place out, the request before it stands.
        text = text.replacingOccurrences(of: ",\\s*(?:and\\s+|but\\s+)?not\\s+(?:in\\s+|on\\s+|from\\s+)?(?:my\\s+|the\\s+)?(?:slack|gmail|mail|e-?mail|inbox|calendar|(?:google\\s+)?drive|outlook|notes?|web|internet)\\s*[.!]?\\s*$",
                                         with: "", options: [.regularExpression, .caseInsensitive])
        guard asksService(text, gmail: gmail, calendar: calendar, drive: drive, slack: slack) else { return nil }
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        // "Don't add this flight to my calendar", "do not send a message on Slack": no tool is named (a reviewer).
        if has("\\b(?:don['’]t|dont|do not|never|without|no need to|not)\\b") { return nil }
        // Looking something up comes first: "search Slack about my flight", "read the message on Slack".
        let looks = "\\b(?:search|find|check|look|read|show|open|list|what|when|any)\\b"
        if slack, has(looks + "[^.?!]{0,80}\\bslack\\b") { return "slack_search" }
        if calendar, has(looks + "[^.?!]{0,80}\\bcalendar\\b") { return "calendar_events" }
        // "Did you add it to my calendar?" is looked up where that is possible, never added again.
        let order = withoutDoneQuestions(text)
        func orders(_ pattern: String) -> Bool { order.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        if orders("\\b(?:put|add|save|store|schedule|book)\\b[^.?!]{0,60}\\bcalendar\\b") { return "add_event" }
        if slack, orders("\\b(?:message|send|post|tell|write|reply|notify|ping)\\b[^.?!]{0,80}\\bslack\\b")
            || orders("\\bslack\\b[^.?!]{0,40}\\b(?:message|about|that)\\b") { return "slack_send" }
        if slack, has("\\bslack\\b") { return "slack_search" }
        if calendar, has("\\bcalendar\\b") { return "calendar_events" }
        if drive, asksDrive(text) || has("\\bgoogle\\s+(?:drive|docs?)\\b") { return "drive_search" }
        // "Can Outlook sort my mail?" is never answered from Gmail.
        if gmail, asksMail(text), !hit(asksOfOutlook, text) || has("\\bgmail\\b") { return "gmail_search" }
        return nil
    }
    private static let asksOfOutlook = re("\\b(?:does|do|did|has|is|can|could|will)\\s+(?:my\\s+|the\\s+)?outlook\\b")
    private static let givenText = re("^([^.!?;:\\n]{0,80}\\b(?:this|these|following|below)\\b[^.!?;:\\n]{0,60})(?::\\s|\\n)")
    private static let textWork = re("\\b(?:check|fix|proof-?read|correct|translate|summari[sz]e|rewrite|rephrase|reword|improve|shorten|edit|review"
        + "|explain|(?:reply|respond|answer)\\s+to|mistakes?|typos?|grammar|spelling)\\b")
    private static let otherService = re("\\b(?:gmail|google|slack)\\b")

    // Outlook the service, not "the weather outlook for Berlin": in Outlook, my Outlook, Outlook mail, "search Outlook for ...".
    private static let outlookPlace = re("\\bmy\\s+(?:(?:work|office|company|school|personal)\\s+)?outlook\\b(?!\\s+on\\b)"
        + "|\\b(?:in|on|from|through|via|with|using|use)\\s+outlook\\b(?!\\s+(?:for|on|of)\\b)"
        + "|\\b(?:search|check|look|find)\\b[^.?!]{0,60}(?<!\\bchanges?\\s)\\b(?:in|on|through)\\s+outlook\\b"
        + "|\\boutlook\\s+(?:e-?mails?|mail|inbox|calendar|accounts?|messages?|meetings?|events?|app|settings?)\\b"
        + "|\\b(?:search|check|open|browse|read|show(?:\\s+me)?)\\s+outlook(?=\\s*(?:$|[.?!,])|\\s+(?:for|about|and|please)\\b)")
    // "Any new mail? Outlook please.", "does Outlook have any new mail?", "show Outlook's inbox": Outlook on its own, in a
    // request that also has a mail or calendar word.
    private static let outlookAlone = re("(?:^|[,:;.!?\\n(-]\\s*|\\b(?:show|show me|check|open|read|search|see|use|and|or|hey|ok|okay|please|mail|emails?|inbox|calendar|messages?)\\s+)"
        + "outlook(?:['’]s)?\\b(?!\\s+(?:for|on|of|is|looks?|was|remains|seems)\\b|\\s+(?!365\\b)\\d)"
        // "Does Outlook have any new mail?", "can Outlook find my flight?", but "does Outlook support IMAP email?" is about the app.
        + "|(?<!\\b(?:why|how|when|where)\\s)\\b(?:does|did|has|is|can|could|will)\\s+outlook\\s+(?:(?:have|got|get|getting|receive|received|show|showing|find|search|check|read|open|fetch|look\\s+(?:in|for|at|through)|contain|list|see)\\s+(?:me\\s+|for\\s+)?)?"
            + "(?:any|new|unread|my|the|an?\\s+(?:new\\s+)?(?=e-?mail|message|mail)|e-?mails?(?=\\s+(?:from|about)\\b|\\W*$)|mail|messages?)\\b")
    private static let outlookThing = re("\\b(?:e-?mails?|mails?|inbox|calendar|messages?|meetings?|appointments?|flights?|bookings?|reservations?|tickets?|itinerary|invoices?|receipts?|orders?|delivery|package|parcel|hotel|train|trip|refund|bill)\\b")
    private static let notOutlook = re("\\b(?:not|don['’]?t|never|without|except|instead of)\\s+(?:\\p{L}+\\s+){0,3}outlook\\b")
    private static func namesOutlook(_ text: String) -> Bool {
        !hit(notOutlook, text) && (hit(outlookPlace, text) || (hit(outlookAlone, text) && hit(outlookThing, text)))
    }

    /// The Outlook tool a request needs: it names Outlook ("check my Outlook inbox"), or it asks for mail or the calendar
    /// and Google's is not connected (`gmail`, `calendar`). Nil: no Outlook request.
    static func outlookTool(_ text: String, gmail: Bool, calendar: Bool) -> String? {
        func all(_ t: String) -> String? {
            serviceTool(t, gmail: true, calendar: true, drive: false, slack: false) ?? (gmailAsk(t) != nil ? "gmail_search" : nil)
        }
        var t = text
        if namesOutlook(text) {
            // Read as if it said Gmail: "find my flight in Outlook", "my Outlook calendar" is "my calendar".
            t = t.replacingOccurrences(of: "\\boutlook\\s+(?=(?:calendar|inbox|e-?mails?|mail)\\b)", with: "", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: "^\\s*(?:hey\\s+)?outlook\\s*[,:]\\s*", with: "", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: "\\boutlook\\b", with: "gmail", options: [.regularExpression, .caseInsensitive])
        } else {
            // Gmail or Google Calendar asked for by name, or Slack or Drive: Outlook does not stand in for it.
            if hit(re("\\b(?:gmail|google)\\b"), text) { return nil }
            let asked = gmailAsk(text) != nil ? "gmail_search" : serviceTool(text, gmail: true, calendar: true, drive: true, slack: true)
            guard (asked == "gmail_search" && !gmail) || ((asked == "calendar_events" || asked == "add_event") && !calendar) else { return nil }
        }
        guard let tool = all(t) else { return nil }
        if tool == "add_event" { return tool }
        let days = tool == "calendar_events" || (hit(re("\\b(?:meetings?|appointments?)\\b"), t) && !hit(re("\\b(?:e-?mails?|mail|inbox)\\b"), t))
        return days ? "outlook_calendar" : "outlook_search"
    }
    private static func toolArgs(_ tool: String) -> String {
        switch tool {
        case "add_event": return "title, start as YYYY-MM-DD HH:MM"
        case "slack_send": return "channel, text"
        case "calendar_events": return "the days asked about"
        case "outlook_calendar": return "days: how many days ahead"
        case "outlook_search": return "query: one or two key words, left out for the newest mail"
        default: return "one or two key words"
        }
    }
    /// Goes after the user's words, unseen: names the one tool this request needs.
    public static func toolHint(_ tool: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        // Today's weekday and date: Slack drafts called Tuesday "tomorrow" on a Sunday (a reviewer's Mac runs, 20 Dec 2026).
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
        if first("\\b(?:without|don'?t|don\u{2019}t|do not|not|never|no(?! (?:rush|hurry|worries|problem|stress)\\b))\\b") != nil { return nil }
        // Outlook is another place (outlookTool), and "check the email for mistakes" is about a text.
        if namesOutlook(trimmed) && first("\\bgmail\\b") == nil || hit(mailThing, trimmed) && !asksMail(trimmed) { return nil }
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
        + " Reply only with the call, in this form:\n" + callForm

    /// The one way to write a call. Shown next to a request, or the model writes it in a new way each time.
    public static let callForm = "<tool_call>\n<function=name>\n<parameter=name>\nvalue\n</parameter>\n</function>\n</tool_call>"

    /// Go after the user's words, unseen, when they ask for one of the phone's own tools: `sureHint` with a plain order
    /// ("Set a timer for 3 minutes"), `callHint` when the words only hint at one. With the tool list alone Qwen4 answered
    /// 7 of 16 such requests in words ("I've set a timer for 10 minutes", nothing set) and wrote 3 calls in odd forms
    /// (Mac, 24 Dec 2026). `sureHint`: 19 of 20 orders called the tool in English, Finnish and German. `callHint`: 9 of 10
    /// English, 10 of 12 others, and plain questions stayed words. An "if ..., reply only with the call" first gave 3 of 8.
    public static let callHint = "\n\n[App: if this only asks a question or wants a text, just answer it. If it asks for a timer, an alarm, a note, an event or a message, it needs a tool: reply only with the call, in this form:\n"
        + callForm + "]"
    public static let sureHint = "\n\nThis needs a tool. Reply only with the call, in this form:\n" + callForm

    private static let sure = re("^\\s*(?:(?:please|hey|ok|okay|qwen|now|and|so|then|bitte|ole hyv[äa]|(?:can|could|will|would) you)[,!. ]+)*(?:(?:set|start|put|make|create|add) (?:(?:me|up|an?|the|my|another|new) ){0,3}(?:[\\p{L}\\d:.,-]+ ){0,3}(?:timer|alarm|reminder)(?!\\p{L})|(?:timer|alarm) (?:for |at |in )?\\d|wake me|remind me (?:to|about|that|at|in|on|tomorrow|tonight|every)|remember (?:that|to|my|our)(?!\\p{L})|(?:make a )?note (?:that|down|to self)|don['’]?t (?:let me )?forget (?:that|to|my)|(?:save|add|make|take|write) (?:(?:a|this|that|it|as|to|in|my|the|new) ){0,3}notes?(?!\\p{L}| about)|(?:text|message|sms) (?!me|us|about|of|for|with|size)\\p{L}+(?::| (?:that|to|and|saying|i['’]?m|i will|i['’]ll|we))|jot (?:down|this|that|it)|send (?:an? |the )?(?:text|message|sms) to |(?:add|put) [^?]{1,80} (?:to|in|on|into) (?:my|the|our) calendar|(?:laita|aseta|k[äa]ynnist[äa]|pist[äa]) (?:\\p{L}+ ){0,2}(?:ajasti|her[äa]tys)\\p{L}*|her[äa]t[äa] minut|muistuta minua|muista,? ett[äa]|merkitse muistiin|l[äa]het[äa] \\p{L}+ (?:teksti)?viesti|(?:ajastin|her[äa]tys) (?:kello |klo )?\\d|stelle? (?:\\p{L}+ ){0,3}(?:timer|wecker)(?!\\p{L})|weck(?:e)? mich|erinnere? mich|merke? dir|notiere?(?!\\p{L})|schick(?:e)? \\p{L}+ (?:eine )?nachricht|schreib(?:e)? \\p{L}+,? dass)")

    /// The hint for this request, "" for an ordinary one. A question ("...?") is never taken for a plain order.
    public static func hint(for request: String) -> String {
        guard mayAskTool(request) else { return "" }
        return hit(sure, request) && !request.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") ? sureHint : callHint
    }

    private static let mayAsk = re("(?<!\\p{L})(?:timers?|alarms?|wake|remind(?:er|ers)?|remember|forget|notes?|jot|calendar|appointments?|events?|meetings?|schedule"
        + "|texts?|messages?|sms|send|save|book|tell(?! (?:me|us)(?!\\p{L}))"
        // Finnish, with and without the dots, and German
        + "|ajasti\\p{L}*|her[äa]t\\p{L}*|muist(?!o)\\p{L}*|viesti\\p{L}*|kalenteri\\p{L}*|l[äa]het[äa]\\p{L}*|tallenna\\p{L}*|merkitse\\p{L}*|kerro(?! (?:minulle|mulle|meille)(?!\\p{L}))"
        + "|weck\\p{L}*|aufwecken|erinner\\p{L}*|merke? dir|notier\\p{L}*|notiz\\p{L}*|termine?|nachricht(?:en)?|kalender|schick\\p{L}*|sende?|speicher[en]?)(?!\\p{L})")

    /// The request may be for a timer, an alarm, a note, an event or a message: `callHint` goes with it.
    public static func mayAskTool(_ request: String) -> Bool { hit(mayAsk, request) || hit(asksAction, request) }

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

        // A card in the private chat (ChatSession, iOSAgentRunner.proposeCall); never from a room or another phone.
        case "call_contact":
            return .failure(ValidationError("calls are made only from a private chat"))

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
        // "TV" or "\u{96FB}\u{8A71}": too short for stemWords. Only an empty query asks for the latest notes.
        let short = qWords.isEmpty ? Self.shortWords(query) : []
        // Chinese, Japanese and Korean words are written together with others, so theirs are looked for inside the text.
        let inside = Self.allWords(query).filter { $0.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) || (0xAC00...0xD7A3).contains($0.value) } }
        let words = Array(qWords), insides = Array(inside), shorts = Array(short)
        // Which notes, newest first, have each word of the query.
        let newest = Array(entries.reversed())
        var has: [[Bool]] = []
        if !words.isEmpty {
            let noteWords = newest.map { Self.stemWords($0.t) }
            has += words.map { w in noteWords.map { $0.contains(w) } }
        } else {
            has += shorts.map { w in newest.map { Self.startsWord([w], in: $0.t) } }
        }
        has += insides.map { w in newest.map { $0.t.contains(w) } }
        // A word that few notes have says more than "the" or "for": the best notes come first, the newest first among equals.
        let weights = has.map { row in log(Double(newest.count) / Double(max(1, row.filter { $0 }.count))) }
        let ranked = newest.indices.compactMap { i -> (at: Int, score: Double)? in
            let own = has.indices.filter { has[$0][i] }
            guard !own.isEmpty || has.isEmpty else { return nil }
            return (i, own.reduce(0) { $0 + weights[$1] })
        }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.at < $1.at }
        let hits = ranked.prefix(limit).map { newest[$0.at].t }
        if hits.isEmpty {
            return AgentToolsCore.ToolOutcome(forModel: "No saved note matches.", shown: "Notes: nothing found", needsAnswer: true)
        }
        let body = "Saved notes:\n" + hits.map { "- \($0)" }.joined(separator: "\n")
        return AgentToolsCore.ToolOutcome(forModel: body, shown: "Notes: \(hits.count) found", needsAnswer: true)
    }

    private static func allWords(_ s: String) -> Set<String> {
        Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    /// "TV" also finds "TVs", and Finnish "y\u{F6}" finds "y\u{F6}ll\u{E4}". A single letter has to be the whole word.
    private static func startsWord(_ short: Set<String>, in note: String) -> Bool {
        allWords(note).contains { w in short.contains { $0.count == 1 ? w == $0 : w.hasPrefix($0) } }
    }

    /// The words of a query that has only short ones, without "my" and the like unless there is nothing else.
    static func shortWords(_ s: String) -> Set<String> {
        let all = allWords(s), told = all.subtracting(["a", "i", "my", "me", "we", "is", "it", "in", "on", "at", "to", "of", "do"])
        return told.isEmpty ? all : told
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
