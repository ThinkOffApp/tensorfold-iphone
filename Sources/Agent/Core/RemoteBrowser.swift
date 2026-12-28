import Foundation

/// Voice Remote in a browser: what "search for …" asks for, whether the app opened last is a browser, and what the
/// board does for each spoken order. Pure, so every phrase is tested on a Mac.
extension PendantHIDCore {
    /// The browsers whose address bar takes the cursor with cmd+l, by the letters of their spoken names. Not the
    /// Google app: it is no browser with an address bar.
    private static let browsers = [
        "safari": "Safari", "chrome": "Chrome", "googlechrome": "Google Chrome", "firefox": "Firefox",
        "mozillafirefox": "Firefox", "edge": "Edge", "microsoftedge": "Microsoft Edge", "brave": "Brave",
        "duckduckgo": "DuckDuckGo", "opera": "Opera",
    ]
    static let browserWords = "google chrome|chrome|safari|mozilla firefox|firefox|microsoft edge|edge|brave|duck\\s?duck\\s?go|opera"

    /// The browser that this app name means ("Chrome", "duck duck go", "Brave browser"), or nil.
    public static func browser(_ name: String) -> String? {
        var key = String(name.lowercased().filter { $0.isLetter })
        if browsers[key] == nil, key.hasSuffix("browser") { key = String(key.dropLast(7)) }
        return browsers[key]
    }

    /// The recognizer writes a full stop after what was dictated; one alone at the end is its own.
    static func withoutFullStop(_ said: String) -> String {
        guard said.hasSuffix("."), !said.dropLast().contains(where: { ".?!".contains($0) }) else { return said }
        return String(said.dropLast()).trimmingCharacters(in: .whitespaces)
    }

    // MARK: "Search for …"

    /// Longer than this is talk that happens to begin with "search".
    static let searchWords = 15, searchLength = 120

    static func parts(_ pattern: String, _ text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }

    /// "Search for X", "search X", "google X", "open Chrome and search for X"; nil for everything else. The order starts
    /// the sentence, and what looks like talk about searching ("Google is a big company", "search it") is nil.
    static func searchOrder(_ raw: String) -> RemoteOrder? {
        let said = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let m = parts("^(?:open|launch|switch to)\\s+(?:the\\s+|my\\s+)?(\(browserWords))(?:\\s+(?:app|browser))?[,.]?\\s+"
                         + "(?:(?:and|then|to)\\s+)*(?:search|look up|find|google)\\b(?:\\s+for\\b)?[:,]?\\s+(.+)$", said) {
            return whatFor(m[1]).map { .search($0, in: browser(m[0])) }
        }
        if let m = parts("^(?:search(?:\\s+(?:the\\s+(?:web|internet|net)|online|(?:on\\s+|in\\s+)?google))?|google)\\s+for[:,]?\\s+(.+)$", said) {
            return whatFor(m[0]).map { .search($0, in: nil) }
        }
        // Not "Google, …": that is how people talk to a loudspeaker.
        guard let m = parts("^(search[:,]?|google:?)\\s+(.+)$", said), let what = whatFor(m[1]) else { return nil }
        let words = plainWords(what), google = m[0].lowercased().hasPrefix("google")
        if talk.contains(words[0]) || words.starts(with: ["used", "to"]) { return nil }
        if google {
            // "Google Maps", "Google Docs crashed again": the name of a product. "Google photos of cats" is an order;
            // for "maps app" and the like there is "Google for …".
            if products.contains(words[0]), words.count < 3 || !afterProduct.contains(words[1]) { return nil }
        } else if notSearched.contains(words[0]) || words.last == "again"
                    || (words[0] == "the" && words.count > 1 && rooms.contains(words[1])) {
            return nil
        }
        return .search(what, in: nil)
    }

    /// What to type for a search, or nil when it is nothing to look for or too much for one search.
    private static func whatFor(_ said: String) -> String? {
        var what = said.trimmingCharacters(in: .whitespacesAndNewlines)
        what = withoutFullStop(what)
        what = what.trimmingCharacters(in: quotes)
        what = withoutFullStop(what)
        if let m = parts("^(.+?),?\\s+please$", what) { what = m[0] }
        let words = plainWords(what)
        guard let first = words.first, words.count <= searchWords, what.count <= searchLength else { return nil }
        // "Google that", "search for it on the table", "google it for me when you get home".
        if pronouns.contains(first), words.count == 1 { return nil }
        if ["it", "that", "this", "these", "those", "them", "him", "her"].contains(first), afterPronoun.contains(words[1]) { return nil }
        if ["it", "them", "him"].contains(first), words.count <= 3 { return nil }
        // Two sentences are talk. "St. Pauli" is not two sentences.
        if parts("([a-z0-9]{4,}[.?!]\\s+\\S)", what) != nil { return nil }
        return what
    }

    private static let quotes = CharacterSet(charactersIn: "\"“”„«»").union(.whitespacesAndNewlines)

    private static func plainWords(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.map(String.init)
    }

    private static let pronouns: Set<String> = ["it", "that", "this", "these", "those", "them", "him", "her", "me", "us", "you", "something",
                                                "someone", "everything", "one", "please"]
    /// After "it" or "that" these go on with a sentence: nothing was named to look for.
    private static let afterPronoun: Set<String> = [
        "for", "later", "when", "while", "on", "in", "at", "under", "and", "or", "but", "again", "now", "please", "before", "after", "if",
        "because", "so", "then", "too", "with", "without", "yourself", "myself", "tomorrow", "tonight", "today", "first", "somewhere",
        "everywhere", "online", "quickly", "instead", "until", "once", "just",
    ]
    /// After "google" or "search" these make a statement, not an order.
    private static let talk: Set<String> = [
        "is", "was", "are", "were", "has", "had", "have", "will", "would", "can", "could", "should", "may", "might", "does", "did", "do",
        "isn't", "isn’t", "wasn't", "wasn’t", "doesn't", "doesn’t", "didn't", "didn’t", "won't", "won’t", "can't", "can’t",
        "and", "or", "but", "just", "also", "never", "always", "says", "said", "knows", "thinks", "wants", "makes", "made", "bought",
        "announced", "released", "launched", "keeps", "gave", "gives", "gets", "got", "uses", "owns", "own", "told", "tells", "crashed", "crashes", "worked", "broke",
        "sucks", "needs", "needed", "took", "takes", "paid", "pays", "went", "goes", "came", "comes", "became", "sent", "sends", "changed",
        "sells", "hired", "sued", "invented", "started", "stopped", "seems", "seemed", "must", "shall", "already",
        "really", "probably", "actually",
    ]
    private static let products: Set<String> = ["maps", "home", "chrome", "drive", "docs", "sheets", "slides", "photos", "calendar", "translate",
                                                "play", "pay", "wallet", "earth", "meet", "pixel", "assistant", "gemini", "lens", "news", "search"]
    /// What makes "google photos …" or "google maps …" something to look for.
    private static let afterProduct: Set<String> = ["of", "in", "near", "for", "to", "about", "from"]
    /// "Search the house": nobody looks these up without "for".
    private static let rooms: Set<String> = [
        "house", "home", "room", "bedroom", "bathroom", "kitchen", "office", "garage", "basement", "attic", "garden", "yard", "building",
        "apartment", "flat", "area", "car", "trunk", "drawer", "drawers", "bag", "bags", "desk", "table", "closet", "cupboard", "shelf",
        "shelves", "pockets", "whole", "entire",
    ]
    /// "Search the drawer again", "search party", "search my mail": things and places, and what only the chat can search.
    private static let notSearched: Set<String> = [
        "for", "in", "on", "under", "through", "around", "everywhere", "again", "harder", "him", "her", "me", "them", "us", "it",
        "my", "your", "his", "our", "their", "engine", "engines", "party", "warrant", "results", "history", "bar", "button", "function",
        "gmail", "mail", "email", "emails", "inbox", "slack", "outlook", "calendar", "contacts", "notes", "messages",
    ]

    // MARK: The app the remote opened last

    /// What the board does for one spoken order.
    public enum RemoteStep: Equatable {
        case call(AgentToolsCore.Call), open(String), wait(Int)   // milliseconds
    }

    /// Whether the app the remote opened last is a browser, and whether anything was typed, clicked or pressed in it
    /// since. A browser that has just opened has the cursor nowhere: what is typed is lost (27 Dec 2026),
    /// so the first text goes into the address bar. iOS tells no app what is in front: an app the user opens by hand
    /// is not seen.
    public struct RemoteFront: Equatable {
        /// The keyboard needs this long after cmd+l until the address bar takes text.
        public static let barWait = 400
        /// From the board's "enter" in Spotlight until a browser takes keys.
        public static let startWait = 1500
        /// A search ends with "enter", which sends a message when the user has gone to a chat by hand meanwhile. So so many
        /// seconds after the browser was opened or searched in, a search opens it again first.
        public static let sure = 90.0

        /// The browser that was opened last, by the name it was opened with.
        public private(set) var browser: String?
        public private(set) var untouched = false
        private var openedAt = Date.distantPast, seenAt = Date.distantPast
        /// When the board last did something with the browser in front.
        private var usedAt = Date.distantPast
        /// "Reload" is cmd+r, which is Reply in Mail: so many seconds after `usedAt` the owner may be there.
        public static let browserTime = 120.0
        /// The texts typed since the cursor was last moved, and for each letter only whether it is a space: that much can be
        /// taken back. Never more: a Backspace in the owner's own text or in a list of mails deletes those.
        private var typed: [[Bool]] = [], typedAt = Date.distantPast
        /// "Select all" was the last thing done; the cursor is in the browser's address bar.
        private var selected = false, inBar = false
        /// The owner may have gone elsewhere by hand after this many seconds.
        public static let eraseTime = 120.0
        public var inBrowser: Bool { browser != nil }
        /// When the remote opened the list of open apps, or last swiped in it.
        private var appsAt: Date?
        public static let appsTime = 30.0
        /// Whether that list is still on the screen: "tap Chrome" then means the app.
        public func inAppList(at now: Date = Date()) -> Bool { appsAt.map { now.timeIntervalSince($0) < Self.appsTime } ?? false }

        public init() {}

        public mutating func opened(_ app: String, at now: Date = Date()) {
            left()
            browser = PendantHIDCore.browser(app) != nil ? app : nil
            untouched = inBrowser
            openedAt = now
            seenAt = now
            usedAt = now
        }

        /// The Home Screen, this app, or nobody knows what is in front.
        public mutating func left() {
            browser = nil
            untouched = false
            appsAt = nil
            forget()
        }

        private mutating func forget() { (typed, selected, inBar) = ([], false, false) }

        /// The search went into the browser's address bar.
        public mutating func searched(at now: Date = Date()) { seenAt = now }

        /// `ok`: the board carried it out. What it did not do has put the cursor nowhere, but after a failed way to
        /// another app nobody knows what is in front.
        public mutating func did(_ call: AgentToolsCore.Call, ok: Bool = true, at now: Date = Date()) {
            let key = call.arg("text").lowercased()
            remember(call, key, ok, now)
            guard ok || ["cmd+h", "cmd+space", "cmd+tab"].contains(key) || call.arg("action") == "show" else { return }
            if PendantHIDCore.isMedia(call) { return }   // the sound says nothing about the app in front
            usedAt = now
            let action = call.arg("action").lowercased()
            // A swipe up throws an app out of the list, or closes the list; sideways it stays.
            let sideways = abs(Int(call.arg("dx")) ?? 0) >= abs(Int(call.arg("dy")) ?? 0)
            let staysInList = action == "move" || ["flick", "swipe"].contains(action) && sideways && inAppList(at: now)
            if !staysInList { appsAt = nil } else if appsAt != nil { appsAt = now }
            switch call.arg("action").lowercased() {
            case "type", "click", "tap", "double_click", "long_press":
                untouched = false
            case "key":
                // Spotlight and the app switcher bring another app.
                if ["cmd+h", "cmd+space", "cmd+tab"].contains(key) { left() }
                // Another page or tab: the cursor is nowhere again.
                else if ["cmd+[", "cmd+]", "cmd+r", "cmd+t", "cmd+w", "cmd+shift+t", "ctrl+tab", "ctrl+shift+tab"].contains(key) { untouched = inBrowser }
                else { untouched = false }
            case "show":
                left()   // the app switcher, the notifications or Control Center lie over it
                if ok, key == "apps" { appsAt = now }
            case "back":
                untouched = inBrowser
            default:
                break   // scrolling and moving the pointer put the cursor nowhere
            }
        }

        private mutating func remember(_ call: AgentToolsCore.Call, _ key: String, _ ok: Bool, _ now: Date) {
            if PendantHIDCore.isMedia(call) { return }
            switch call.arg("action").lowercased() {
            case "type":
                guard ok, case .success(let cmd) = PendantHIDCore.wireCommand(for: call) else { forget(); return }
                if !canErase(at: now) { forget() }
                typed.append(cmd.wire.dropFirst("type ".count).map { $0 == " " })
                (selected, typedAt) = (false, now)
            case "key" where key == "backspace":
                guard !typed.isEmpty else { return }
                typed[typed.count - 1].removeLast()
                if typed[typed.count - 1].isEmpty { typed.removeLast() }
                typedAt = now
            case "scroll", "move", "home", "reset": break
            default:
                forget()
                guard ok else { return }
                (selected, inBar, typedAt) = (key == "cmd+a", key == "cmd+l", now)
            }
        }

        /// Whether the cursor is still behind text that the remote typed, or in the address bar. Asked again before every key
        /// of a deletion.
        public func canErase(at now: Date = Date()) -> Bool { (!typed.isEmpty || inBar) && now.timeIntervalSince(typedAt) < Self.eraseTime }

        /// Why `steps` has nothing for an order.
        public func refusal(for order: RemoteOrder) -> String {
            if case .search = order { return PendantHIDCore.cannotType }
            if case .page = order { return "This works only in a browser that was just opened or used with the remote." }
            if case .inText(let call) = order, call.arg("text") == "cmd+x" { return "Say “select all” first." }
            return "Only text that the remote has just typed can be deleted."
        }

        /// Empty when the order means nothing in the app in front.
        public func steps(for order: RemoteOrder, at now: Date = Date()) -> [RemoteStep] {
            func call(_ action: String, _ text: String) -> RemoteStep {
                .call(AgentToolsCore.Call(name: PendantHIDCore.toolName, args: ["action": action, "text": text]))
            }
            // cmd+l also selects the old address, so typing replaces it.
            let bar = [call("key", "cmd+l"), .wait(Self.barWait)]
            // The order was said while the browser was still opening.
            let left = Self.startWait - Int(max(0, min(60, now.timeIntervalSince(openedAt))) * 1000)
            let atPage = inBrowser && now.timeIntervalSince(usedAt) < Self.browserTime
            let start: [RemoteStep] = inBrowser && left > 0 ? [.wait(left)] : []
            switch order {
            case .stop, .answer, .flip, .tap: return []
            case .open(let app): return [.open(app)]
            case .tool(let c): return (c.arg("action") == "type" && untouched ? start + bar : []) + [.call(c)]
            case .search(let what, let app):
                guard let words = PendantHIDCore.typable(what) else { return [] }
                let here = app == nil && inBrowser && now.timeIntervalSince(seenAt) < Self.sure
                let open: [RemoteStep] = here ? start : [.open(app ?? browser ?? "Safari"), .wait(Self.startWait)]
                return open + bar + [call("type", words), call("key", "enter")]
            case .typeAndEnter(let text): return (untouched ? start + bar : []) + [call("type", text), call("key", "enter")]
            case .bare(let c): return [.call(c)]
            case .inText(let c):
                let cut = c.arg("text") == "cmd+x" && selected && now.timeIntervalSince(typedAt) < Self.eraseTime
                return cut || canErase(at: now) ? [.call(c)] : []
            case .back: return start + [atPage ? call("key", "cmd+[") : call("back", "")]
            case .page(let key): return atPage ? start + [call("key", key)] : []
            case .erase(let what):
                guard canErase(at: now), let last = typed.last else { return [] }
                let letters: Int, all = typed.reduce(0) { $0 + $1.count }
                switch what {
                case .that: letters = last.count
                case .word: letters = last.reversed().drop { $0 }.prefix { !$0 }.count + last.reversed().prefix { $0 }.count   // and the spaces behind it
                case .all: letters = all
                }
                // The browser may have completed the address, and then counting falls short. cmd+l selects all of it; unlike
                // cmd+a it selects nothing in a note, should the owner be there by now.
                if inBar, letters == all { return bar + [call("key", "backspace")] }
                return Array(repeating: call("key", "backspace"), count: letters)
            }
        }
    }
}
