import Foundation

/// Qwen4 with the tools wrote its thoughts in front of the answer, as plain text: "The user just said "hello" - a simple
/// greeting. No tool needed, just a friendly response." and the voice read them out (19 Dec 2026). This finds such
/// an opening and leaves it out of what is shown and spoken.
///
/// It works on a reply still being written and only ever grows: while the opening may still be thoughts nothing is given,
/// and once a sentence is plainly the answer everything from it on is given. A reply that does not open like thoughts is
/// given whole, and so is one that only talks about a user ("The user is authenticated with a password."): some sentence
/// of the opening must plainly be about the message or the reply. The same rules as Android's Musing.java; its patterns
/// match a whole sentence, these leave out the ".*" at their ends, which says the same.
enum Musing {
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }

    /// "Okay, " and the like in front of a thought.
    private static let lead = "(?:ok(?:ay)?|alright|so|hmm+|well)[,.]?\\s+"
    private static let who = "(?:the\\s+user|user|the\\s+person)"
    private static let opens = who + "(?:'s|\\s+(?:just|has|had|is|was|wants|wanted|asked|asks|said|says|"
        + "greet\\w*|sent|wrote|writes|typed|request\\w*(?!\\s+(?:are|were|is|was|can|go|changes)\\b)|seems|might|would|needs|mentioned|is\\s+asking))\\b"
    /// How thoughts open: someone is talked about, not talked to.
    private static let opener = rx("(?i)^\\s*(?:\(lead))?" + opens)
    /// "Okay, the user wants ...": nobody begins an answer like that.
    private static let led = rx("(?i)^" + lead + opens)
    /// "Markus just said hello.": a thought only when another sentence is plainly about the reply (`replying`).
    private static let nameVerbs = ["just", "said", "says", "asked", "asks", "wants", "greeted", "greets",
                                    "is asking", "is saying", "is greeting"]
    private static let name = rx("^(?!This |That |They |There )\\p{Lu}\\p{Ll}{2,} (?:" + nameVerbs.joined(separator: "|") + ")\\b")
    /// A sentence about the person: a thought when another one is plainly a thought.
    private static let about = rx("(?i)^(?:\(lead))?(?:the\\s+user|user|the\\s+person(?!\\s+(?:who|that|whose)\\b))\\b")
    /// A greeting right after such a sentence is the answer, so the sentence was a thought.
    private static let greeting = rx("(?i)^(?:hi|hello(?!\\s+world)|hey|hei|moi|hallo)(?:\\s+\\p{L}+)?[!,.?]")
    private static let noTool = "no\\s+tools?\\s+(?:is\\s+|are\\s+)?(?:needed|required|necessary)|(?:don't|do\\s+not|doesn't)\\s+need\\s+(?:a\\s+|any\\s+)?tools?"
        + "|just\\s+(?:a\\s+)?(?:friendly|simple|short|brief|quick)\\s+(?:response|reply|answer|greeting)|keep\\s+it\\s+(?:short|brief|friendly)"
    /// A sentence that can only be about the reply to write.
    private static let replying = rx("(?i)\\b(?:" + noTool
        + "|i\\s+(?:should|need\\s+to|must)\\s+(?:just\\s+)?(?:respond|reply|answer|greet))\\b")
    /// A sentence that is plainly thinking about the message or the reply. What a user of some system does ("The user is
    /// authenticated", "wants to log in", "needs an account") is not: that may be the answer.
    private static let thought = rx("(?i)^\\s*(?:\(lead))?"
        + who + "(?:\\s+(?:(?:is|was)\\s+(?:just\\s+)?(?:asking|saying|greeting|requesting|curious"
        + "|trying\\s+to\\s+(?:test|ask|say|tell|figure|understand|make\\s+me|get\\s+me|trick|see\\s+(?:if|whether|how)|find\\s+out|check\\s+(?:if|whether)|start|talk|chat|be|know|learn))"
        + "|(?:has\\s+)?(?:just|asked|asks|said|says|greet\\w*|sent|wrote|writes|typed|request\\w*|mentioned)"
        + "|seems|would\\s+like|wants\\s+(?:to\\s+(?:know|talk|chat|hear|learn|understand|test"
        + "|(?:set|start|cancel)\\s+(?:an?|the|my)\\s+(?:[\\w-]+\\s+){0,2}(?:timer|alarm|reminder)|(?:send|write)\\s+an?\\s+(?:text|message|e-?mail))|(?!to\\b)\\S+)"
        + "|needs\\s+(?:me|help|(?:an?|some)\\s+(?:[\\w-]+\\s+){0,3}(?:answer|reply|response|greeting|explanation|summary|translation|joke|poem|story)))\\b"
        + "|'s\\s+(?:(?:last|latest|first|new|current)\\s+)?(?:message|question|request)\\s+(?:(?:is|was)\\s+(?:just\\s+|only\\s+|simply\\s+)?"
        + "(?:about|asking|unclear|vague|short|simple|(?:an?\\s+)?(?:very\\s+)?(?:simple|short|casual|friendly|common|basic|quick|general|greeting|question|joke|test|hello|hi))"
        + "|seems|says|asks)\\b)"
        + "|\\b(?:" + noTool + "|i\\s+(?:should|need\\s+to|must)\\b"
        + "|i\\s+(?:will|'ll|can)\\s+(?:just\\s+(?:respond|reply|answer|greet|say|keep|give|be)"
        + "|(?:respond|reply|answer|greet|say|give)\\s+(?:with|briefly|directly|the\\s+user|them|him|her)|keep\\s+it)"
        + "|let\\s+me\\s+(?:respond|reply|answer|greet|think)|(?:a|the)\\s+(?:simple|friendly|casual)\\s+greeting)\\b")
    /// "The user is Markus and he wants a greeting."
    private static let named = rx("^(?:The user|User|The person) (?:is|was) \\p{Lu}\\p{Ll}+(?:,| and\\b| who\\b)")
    /// Thinking about the app's own tools ("The tool to use is save_note with the text parameter.", 24 Dec 2026). It can go
    /// on for paragraphs with half an answer in between, so all of it is held back until the reply is done. The second line
    /// of names is the iPhone's own tools. An apology is said to the user: "I'm sorry, but I don't have any tool to check the
    /// weather."
    private static let tools = rx("(?i)^(?!(?:(?:i'm|i\\s+am)\\s+)?sorry\\b|unfortunately\\b).*(?:\\b(?:set_timer|set_alarm|add_event|send_message|save_note|search_notes|web_search|market_quote"
        + "|run_shortcut|save_place|find_place|remind_at_place|change_setting|phone_control"
        + "|call_contact|phone_status|where_am_i|(?:gmail|slack|drive|calendar|outlook)_[a-z]+)\\b(?!\\s*\\()"
        + "|\\bthe\\s+(?:available\\s+)?tools\\s+(?:are|i\\s+have)\\b|\\bavailable\\s+tools\\b|\\btools\\s+available\\b"
        + "|\\b(?:no|(?:don't|do\\s+not)\\s+have\\s+an?y?)\\s+(?:[\\w\"'-]+\\s+){0,3}tools?\\b)")
    private static let rethink = rx("(?i)^(?:(?:actually|wait|hmm+|but|however|so)[,.]?\\s+)*(?:let\\s+me\\s+(?:re)?(?:consider|think|check|look)\\b|wait\\b)")
    private static let toYou = rx("(?i)\\byou(?:r|'d|'re|'ll)?\\b")
    /// A sentence can also end inside a quotation ("... How are you?" I'm fine.). "e.g." ends none, and "U.S." none before a small letter.
    private static let sentenceEnd = rx("(?<!\\b(?:Dr|Mr|Mrs|Ms|St|Prof|e\\.g|i\\.e))(?!(?<=\\bU\\.[SKN])\\.\\s+(?:\\p{Ll}|\\z))[.!?](?:(?=\\s)|[\"”“]+(?=\\s+[\\p{Lu}\\d]))|\\n")
    /// "I don't have a weather tool.": the answer when nothing else follows, or only an apology.
    private static let noSuchTool = rx("(?i)^(?:(?:but|so|however)[,]?\\s+)?(?!.*[,;_])(?:i\\s+(?:don't|do\\s+not)\\s+have|there(?:'s|\\s+is))\\s+(?:no|an?y?)\\s+(?:[\\w\"'-]+\\s+){0,3}tools?\\b")
    private static let sorryOnly = rx("(?i)^(?:(?:i'm|i\\s+am)\\s+)?(?:(?:so|very)\\s+)?sorry(?:\\s+about\\s+that)?[.!]*$")

    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(location: 0, length: s.utf16.count)) != nil
    }
    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The finished reply without its thoughts; the reply as written when it was nothing but thoughts.
    static func orWhole(_ reply: String) -> String {
        let s = strip(reply, finished: true)
        return trim(s).isEmpty ? reply : s
    }

    /// The reply without its thoughts. Not `finished`: still being written, so a sentence counts as ended only when
    /// something follows its stop. `strict`, for a room, where everyone reads it: every sentence about the user in the
    /// opening is a thought.
    static func strip(_ partial: String, finished: Bool = false, strict: Bool = false) -> String {
        if partial.isEmpty { return partial }
        // This runs for every token. How a reply opens shows in its first words, so most replies end here at once.
        let head = String(partial.drop(while: \.isWhitespace).prefix(120))
        let user = has(opener, head)
        guard user || has(name, head) else {
            // Too short to tell yet: "The us" may become "The user just said", and is held back until it can be told.
            return !finished && mayStillOpen(head) ? "" : partial
        }
        let ns = partial as NSString
        let start = partial.prefix(while: \.isWhitespace).utf16.count
        var from = start, thinking = false
        while from < ns.length {
            let stop: Int
            if let end = nextEnd(partial, ns, from) { stop = end } else if finished { stop = ns.length } else { break }
            let sentence = trim(ns.substring(with: NSRange(location: from, length: stop - from)))
            if user, has(tools, sentence), !has(toYou, sentence) { return finished ? afterTools(partial, start) : "" }
            if quoted(ns, start, from, finished) { from = stop; continue }   // more of what the person said
            let isThought = user
                ? has(thought, sentence) || has(named, sentence) || from == start && has(led, sentence) || strict && has(about, sentence)
                : from > start && has(replying, sentence)
            if isThought {
                thinking = true
            } else if !sentence.isEmpty, !has(user ? about : name, sentence) {
                return thinking || user && has(greeting, sentence)
                    ? String(ns.substring(from: from).drop(while: \.isWhitespace)) : partial
            }
            from = stop
        }
        // Every whole sentence so far may be thoughts; the one being written is held back until it ends.
        return finished && !thinking ? partial : ""
    }

    /// Where the sentence that begins at `from` ends, or nil when it has not ended.
    private static func nextEnd(_ s: String, _ ns: NSString, _ from: Int) -> Int? {
        sentenceEnd.firstMatch(in: s, range: NSRange(location: from, length: ns.length - from)).map { NSMaxRange($0.range) }
    }

    /// A finished reply that thought about its tools: what comes after the last thought, or else its last paragraph.
    private static func afterTools(_ reply: String, _ start: Int) -> String {
        let ns = reply as NSString
        var answer = start, from = start, limit: Int?
        while from < ns.length {
            let stop = nextEnd(reply, ns, from) ?? ns.length
            let s = trim(ns.substring(with: NSRange(location: from, length: stop - from)))
            if answer == from, from > start, quoted(ns, start, from, true) {
                answer = stop; from = stop; limit = nil
                continue
            }
            if !s.isEmpty, !has(toYou, s), has(tools, s) || has(thought, s) || has(about, s) || has(rethink, s) {
                answer = stop
                limit = has(noSuchTool, s) ? from : nil
            }
            from = stop
        }
        let rest = trim(ns.substring(from: answer))
        // Nothing left, or only "I'm sorry.": the thought right before it is what the user has to know.
        if let limit, rest.isEmpty || has(sorryOnly, rest) { return trim(ns.substring(from: limit)) }
        let all = trim(reply)
        guard rest.isEmpty, let last = all.range(of: "\n\n", options: .backwards) else { return rest }
        return trim(String(all[last.lowerBound...]))
    }

    /// Whether the sentence at `from` begins inside a quotation: "The user said "Hi there! How are you?" ...". A mark after a
    /// digit or a letter opens none (a 24" screen), and one that is not closed in its line does not count.
    private static func quoted(_ s: NSString, _ start: Int, _ from: Int, _ finished: Bool) -> Bool {
        var open = false
        for i in start..<s.length {
            let c = s.character(at: i)
            if c == 0x0A {
                if i >= from { return false }
                open = false
            }
            if i >= from, !open { return false }
            guard c == 0x22 || c == 0x201C || c == 0x201D || c == 0x201E else { continue }
            let before = i == start ? 0x20 : s.character(at: i - 1)
            let space = c == 0x201E || UnicodeScalar(before).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
            if i >= from { return !space }
            open = open ? space : space || "([:-–—".utf16.contains(before)
        }
        return open && !finished
    }

    /// Every way a thoughts opening can begin, with the length of what stands before "the user".
    private static let openings: [(text: String, before: Int)] = ["", "okay", "ok", "alright", "so", "hmm", "well"].flatMap { said in
        (said.isEmpty ? [""] : [" ", ", "]).flatMap { mark in
            ["the user", "user", "the person"].map { (said + mark + $0, said.count + mark.count) }
        }
    }

    /// Whether the start of a reply could still grow into a thoughts opening: it is the start of "the user" (or the like),
    /// or it begins with one and its first sentence has not ended yet ("The user manual says..." is let through at its
    /// first stop).
    private static func mayStillOpen(_ head: String) -> Bool {
        if head.utf16.count > 80 { return false }
        let l = head.lowercased()
        for o in openings {
            if o.text.hasPrefix(l) { return true }
            if l.hasPrefix(o.text), !has(sentenceEnd, String(l.dropFirst(o.before))) { return true }
        }
        // "Pet" may become "Markus just said".
        let space = head.firstIndex(of: " ")
        let word = head[..<(space ?? head.endIndex)]
        guard word.range(of: "^\\p{Lu}\\p{Ll}*$", options: .regularExpression) != nil else { return false }
        guard let space else { return true }
        if word.utf16.count < 3 { return false }
        let verb = head[head.index(after: space)...]
        return nameVerbs.contains { $0.hasPrefix(verb) }
    }
}
