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
                                   places: Bool = placeToolsOn) -> String {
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
            + (places ? "where_am_i: none (this phone's place and surroundings now: city, altitude, air pressure, battery; for any question about where it is or what is around it)\nsave_place: name (e.g. car, home)\nfind_place: name\n"
                + "remind_at_place: place (saved name or here), text\n" : "")
            + "run_shortcut: name, input (optional)"
            + (webSearch ? "\nweb_search: query (internet, for news or facts you may not know)\n"
                + "market_quote: symbol (live price now: index, stock, crypto, currency, e.g. Nasdaq, AAPL, bitcoin)\n"
                + "These two go online: use them for anything current; never say you are offline." : "\nNo live data here (prices, news, weather): if asked, say so and that Web search can be turned on in Settings.")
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
        case changeSetting(name: String, value: String)
        case whereAmI
        case savePlace(name: String)
        case findPlace(name: String)
        case remindAtPlace(place: String, text: String)
    }

    // Special tokens like <tool_call> may be stripped by the engine decoder, so bare <function=...>
    // and missing leading "<" ("function=NAME>") are both accepted.
    private static let blockRegex = try! NSRegularExpression(
        pattern: "(?:<tool_call>\\s*)?<?function=([A-Za-z_]+)>(.*?)</function>(?:\\s*</tool(?:_call)?>)?",
        options: [.dotMatchesLineSeparators]
    )
    private static let callStartRegex = try! NSRegularExpression(
        pattern: "<tool_call>|<?function=[A-Za-z_]+>",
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
        let matches = blockRegex.matches(in: reply, options: [], range: NSRange(location: 0, length: ns.length))
            .filter { !quotedExample(ns, $0.range.location) }

        // Walk back from the end: a call counts while only whitespace (or a closing tag) follows it.
        var first = matches.count
        var tail = ns.length
        for k in stride(from: matches.count - 1, through: 0, by: -1) {
            let end = matches[k].range.location + matches[k].range.length
            let after = ns.substring(with: NSRange(location: end, length: tail - end))
                .replacingOccurrences(of: "</tool_call>", with: "")
                .replacingOccurrences(of: "<tool_call>", with: "")
            if !after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
            first = k
            tail = matches[k].range.location
        }

        var calls: [Call] = []
        for m in matches[first...] {
            let body = ns.substring(with: m.range(at: 2))
            let bodyNS = body as NSString
            var args: [String: String] = [:]
            for pm in paramRegex.matches(in: body, options: [], range: NSRange(location: 0, length: bodyNS.length)) {
                args[bodyNS.substring(with: pm.range(at: 1))] =
                    bodyNS.substring(with: pm.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            calls.append(Call(name: ns.substring(with: m.range(at: 1)), args: args))
        }
        let text = first < matches.count ? ns.substring(to: matches[first].range.location) : reply
        let cleaned = text
            .replacingOccurrences(of: "<tool_call>", with: "")
            .replacingOccurrences(of: "</tool_call>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Parsed(text: cleaned, calls: calls)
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
        let lead = onLine.trimmingCharacters(in: .whitespaces)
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

    /// Unseen follow-up turn sent when `claimsAction` fires with zero tool calls.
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
