import Foundation

/// More ways to say what Voice Remote already does, for when another app is in front. Asked only after `remoteOrder` found
/// nothing, and never in front of the chat, where "write a poem" and "what's the weather" are for the model.
/// From 372 lines a reviewer ran and 24 spoken ones on a tester's iPhone, 27 Dec 2026. Whole sentences only, as everywhere here.
extension PendantHIDCore {
    /// "Swipe up" as the recognizers write it: "swag up", "wipe up", "swipe Bob". None of them means anything else.
    static func swipeHeardWrong(_ line: String) -> RemoteOrder? {
        func fits(_ pattern: String) -> Bool { line.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil }
        if fits("(?:swipe|swag|swab|swiped|wipe|swype|swagg?ob) ?(?:up|bob|of|op)|swagg?[oa]b|swab|sweet up") { return motion(["swipe", "up"]).map { .tool($0) } }
        if fits("(?:swag|swab|wipe|swiped|swype) down") { return motion(["swipe", "down"]).map { .tool($0) } }
        return nil
    }

    public static func otherOrder(for raw: String, atChat: Bool) -> RemoteOrder? {
        let line = commandWords(raw).joined(separator: " ")
        if let swipe = swipeHeardWrong(line) { return swipe }
        guard !atChat else { return nil }
        func fits(_ pattern: String) -> Bool { line.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil }
        func same(_ words: String) -> RemoteOrder? { remoteOrder(for: words) }

        if fits("(?:go|return|take me|bring me|get me)(?: back)?(?: to)? home(?: page of my phone)?") { return same("go home") }
        // "Will you go back?" stays a question to somebody.
        if fits("go back|go to the previous page"), raw.range(of: "\\b(?:can|could)\\s+you\\b", options: [.regularExpression, .caseInsensitive]) != nil { return .back }
        if fits("recents|switch back|go back to (?:the )?app switcher") { return same("app switcher") }
        if fits("(?:go|jump|scroll|get|move)(?: back| all the way| up)* to the (?:very )?(?:top|start|beginning)(?: of (?:the|this) (?:page|site|list))?") { return same("scroll to the top") }
        if fits("(?:go|jump|scroll|get|move)(?: back| all the way| down)* to the (?:very )?(?:bottom|end)(?: of (?:the|this) (?:page|site|list))?") { return same("scroll to the bottom") }
        if fits("last (?:track|song)") { return same("previous song") }
        if fits("(?:show|see|view|look at) my (?:photos|pictures|gallery)") { return .open("Photos") }
        if fits("take (?:a|another) (?:selfie|photo|picture)|snap a (?:photo|picture)") { return .open("Camera") }

        if let order = writeOrder(withoutLead(raw)) { return order }
        if let site = siteOrder(withoutLead(raw)) { return site }

        let thing = "(?:the |my )?(?:wi ?fi|bluetooth|dark (?:mode|theme)|light mode|(?:battery|power) sav(?:er|ing)|low power mode|do not disturb|air ?plane mode|flight mode|location|gps|mobile data|hotspot)"
        if fits("(?:turn|switch) (?:on|off) \(thing)|(?:turn|switch) \(thing) (?:on|off)|(?:enable|disable) \(thing)|\(thing) (?:on|off)")
            || fits("(?:take a |take )?screenshot|lock (?:the |my )?(?:screen|phone|iphone)|turn off the screen|(?:set )?(?:the )?volume (?:to )?\\w+(?: percent)?|(?:max|maximum|full) volume|brighter|dimmer") {
            return .answer(.phone)
        }
        let clock = "(?:timer|alarm|alarms)"
        if fits("(?:set|start|stop|cancel|dismiss|snooze|show|check)(?: \\w+){0,4} \(clock)(?: \\w+){0,6}|\(clock) (?:off|for )?(?:\\w+ ?){0,3}|wake me up at .+|when is my next alarm|next alarm|is my alarm set") {
            return .answer(.clock)
        }
        return nil
    }

    /// "Write hello", "enter hello world". Not "write that down", "write me a letter" or "enter the room".
    private static func writeOrder(_ said: String) -> RemoteOrder? {
        guard let m = parts("^(?:write|enter)\\s+((?!(?:that|this|it|me|us|him|her|them|to|down|up|a|an|the|about|back|your|my|his|our|their|something|some|in|into|on|at|for|and)\\b)\\S+(?:\\s+\\S+){0,5})$", said)
        else { return nil }
        return typeOrder("type " + m[0])
    }

    /// "Look up ramen on Chrome" names the browser, "search YouTube for cats" the site: neither belongs in the question.
    static func placed(_ order: RemoteOrder) -> RemoteOrder {
        guard case .search(let what, in: nil) = order else { return order }
        if let m = parts("^you\\s?tube\\s+for\\s+(.+)$", what), let site = siteOrder("search youtube for " + m[0]) { return site }
        let browsers = ["chrome": "Chrome", "google chrome": "Google Chrome", "safari": "Safari", "firefox": "Firefox", "microsoft edge": "Microsoft Edge"]
        if let m = parts("^(.+?)\\s+(?:on|in|with|using)\\s+(google chrome|chrome|safari|firefox|microsoft edge)$", what), let app = browsers[m[1].lowercased()] {
            return .search(m[0], in: app)
        }
        return order
    }

    /// Sites with a page for what was asked: the address goes into the browser's own bar.
    private static func siteOrder(_ said: String) -> RemoteOrder? {
        let line = said.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".?!")))
        func page(_ address: String, _ what: String) -> RemoteOrder? {
            let keep = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
            let plain = what.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX")).lowercased()
            let words = plain.components(separatedBy: keep.inverted).filter { !$0.isEmpty }
            return words.isEmpty || words.count > 10 ? nil : .search(address + words.joined(separator: "+"), in: nil)
        }
        if let m = parts("^visit\\s+(\\S+\\.\\S+)$", line) { return remoteOrder(for: "open " + m[0]) }
        if let m = parts("^(?:open youtube and (?:watch|play|find|search for)|search youtube for|find on youtube)\\s+(.+)$", line)
            ?? parts("^(?:play|watch|find|search for)\\s+(.+?)\\s+on\\s+you\\s?tube$", line) { return page("youtube.com/results?search_query=", m[0]) }
        if let m = parts("^open spotify and (?:play|find|search for)\\s+(.+)$", line)
            ?? parts("^(?:play|listen to|find|search for)\\s+(.+?)\\s+on\\s+spotify$", line) { return page("open.spotify.com/search/", m[0]) }
        if let m = parts("^(?:navigate|directions|give me directions|show me the way|take me|drive)\\s+to\\s+(?!(?:the|my|your|a|bed|work|school|him|her|them|us)\\b)(.+)$", line) { return page("google.com/maps/dir//", m[0]) }
        if let m = parts("^walk(?:ing directions)?\\s+to\\s+(?!(?:the|my|your|a|bed|work|school|him|her|them|us)\\b)(.+)$", line),
           case .search(let place, _)? = page("", m[0]) { return .search("google.com/maps/dir/?api=1&travelmode=walking&destination=" + place, in: nil) }
        if let m = parts("^(?:find|search for|show me|look for)\\s+(.+?)\\s+(?:on|in)\\s+(?:google\\s+)?maps$", line) { return page("google.com/maps/search/", m[0]) }
        // The question as it was said is what a search engine answers best.
        if let m = parts("^((?:(?:what|how)(?:['’]?s| is)\\s+the\\s+)?weather(?:\\s+(?:today|tomorrow|tonight|this\\s+week|(?:in|for)\\s+\\S+(?:\\s\\S+)?))?)$", line) { return .search(m[0], in: nil) }
        return nil
    }
}
