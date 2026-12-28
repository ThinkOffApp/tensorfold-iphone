import Foundation

/// "Call Margit" (23 Dec 2026): who is meant and which number, without the model. The Android app has the same
/// rules in CallCore.java. A call starts by itself only for the user's own words and one clear match (iOS then shows
/// its own Call button). Anything less is a question.
public enum CallCore {
    public static let tool = "call_contact"
    public static let toolLine = "call_contact: name (phones a person in the user's contacts; the user confirms)\n"

    /// What the user asked for: a name, or a number they said themselves.
    public struct Ask: Equatable, Sendable {
        public var who = ""
        /// "mobile", "work", "home" or "".
        public var kind = ""
        /// Digits and a leading plus, or nil.
        public var number: String?
        /// Finnish "soita Margitille": the name is inflected.
        public var finnish = false
        /// Clearly a person, so the app itself says when no contact fits; else the model gets the line.
        public var certain = false
        /// Said as an order. "Just call Margit?" and "ring bell" are not quite: with a match, the app asks first.
        public var sure = true
        /// Reads like a call and not like "ring theory": worth asking for the contacts.
        public var likely = false
    }

    /// One number of one person.
    public struct Entry: Equatable, Sendable {
        /// The contact card: two people can have the same name.
        public let id, name, nick, number, kind: String
        public init(id: String, name: String, nick: String = "", number: String, kind: String = "") {
            self.id = id
            self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            self.nick = nick.trimmingCharacters(in: .whitespacesAndNewlines)
            self.number = number.trimmingCharacters(in: .whitespacesAndNewlines)
            self.kind = kind
        }
        public var label: String { name + (kind.isEmpty ? "" : " (\(kind))") }
    }

    public enum Found: Equatable, Sendable {
        case call(Entry), ask([Entry]), nobody
        /// For the log: how many, never who.
        public var count: Int {
            switch self {
            case .call: return 1
            case .ask(let l): return l.count
            case .nobody: return 0
            }
        }
    }

    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static let lead = re("^(?:(?:hey|hi|please|ok|okay|now|and|then|just|qwen|can you|could you|would you|will you|"
        + "i want to|i want you to|i need to|i'd like to|let's|go ahead and)[\\s,]+)+")
    /// "Can you call Margit?" is an order with a question mark; "Just call Margit?" is not.
    private static let asking = re("\\b(?:can|could|would|will) you\\b|^\\W*soita(?:tko|isitko)\\b")
    private static let tail = re("[\\s,]+(?:please|now|right now|for me|back|thanks|thank you|bitte|jetzt|kiitos|nyt|heti)$")
    private static let orders = [
        "^(?:make|place|start) a (?:phone )?call (?:to|with) (.+)$",
        "^give (.+?) a (?:phone )?(?:call|ring)$",
        "^get (.+?) on the phone$",
        "^(?:call|phone|ring|dial)(?: up)? (.+)$",
        "^rufe? (?:bitte )?(.+?)(?: bitte)? an$",
    ].map(re)
    private static let finnishOrder = re("^soita(?:tko|isitko)?(?: numeroon)? (.+)$")
    private static let kindTail = re("(?:'s|\u{2019}s)?(?:\\s+(?:on|at|in)(?:\\s+(?:his|her|their|the|my))?)?\\s+"
        + "(mobile|cell|cell phone|mobile phone|cellphone|work|office|home)(?:\\s+(?:number|phone))?$")
    private static let digits = re("^\\+?[0-9][0-9 ()./\\-]*$")
    private static let otherVerb = re("^(?:phone|ring|dial) (?!up )")
    /// First words that make it something else: "call me later", "call it a day", "call of duty", "ring a bell".
    private static let notAName: Set<String> = ["me", "it", "this", "that", "these", "those", "a", "an",
        "of", "off", "for", "him", "her", "them", "you", "us", "on", "out", "in", "into", "to", "everyone", "anyone", "someone",
        "somebody", "anybody", "nobody", "back", "again", "upon", "center", "centre", "waiting", "forwarding", "log", "logs", "history", "recording", "recorder", "tone", "sign", "sheet", "option", "options", "stack", "function", "method",
        "one", "mich", "ihn", "sie", "uns", "minulle", "mulle", "hanelle", "sille"]

    private static func group(_ r: NSRegularExpression, _ s: String) -> (range: NSRange, first: String)? {
        let ns = s as NSString
        guard let m = r.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let g = m.numberOfRanges > 1 && m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)) : ""
        return (m.range, g)
    }

    public static func asked(_ raw: String) -> Ask? {
        let one = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !one.contains(where: \.isNewline), one.count <= 90 else { return nil }
        var t = one.replacingOccurrences(of: "[\\s.!?\u{2026}]+$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        if let m = group(lead, t) { t = (t as NSString).substring(from: m.range.length) }
        while let m = group(tail, t) { t = (t as NSString).substring(to: m.range.location) }
        var ask = Ask()
        var who: String?
        if let m = group(finnishOrder, t) {
            who = m.first
            ask.finnish = true
        }
        for r in orders where who == nil { who = group(r, t)?.first }
        guard var who = who?.trimmingCharacters(in: .whitespaces) else { return nil }
        let bare = who.replacingOccurrences(of: "^(?:the )?number ", with: "", options: [.regularExpression, .caseInsensitive])
        if group(digits, bare) != nil {
            let n = dialable(bare), count = n.filter(\.isNumber).count
            return (3...15).contains(count) ? Ask(number: n, certain: true, likely: true) : nil
        }
        if let k = group(kindTail, who), k.range.location > 0 {
            ask.kind = kindOf(k.first)
            who = (who as NSString).substring(to: k.range.location)
        }
        who = who.replacingOccurrences(of: "^(?:my|the)\\s+", with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
        let w = words(who)
        guard let first = w.first, w.count <= 4, !notAName.contains(first) else { return nil }
        ask.who = who
        let name = capitals(who), other = group(otherVerb, t) != nil
        ask.certain = name && !other
        ask.likely = !other && (name || w.count <= 2)
        ask.sure = !other && !(one.hasSuffix("?") && group(asking, one) == nil)
        return ask
    }

    /// Every word starts with a capital, as the speech recognizer writes a name it knows.
    private static func capitals(_ who: String) -> Bool {
        let w = who.split { $0.isWhitespace || $0 == "-" }
        return !w.isEmpty && w.count <= 3 && w.allSatisfy { $0.first?.isUppercase == true }
    }

    public static func kindOf(_ word: String) -> String {
        let w = word.lowercased()
        if ["mobile", "cell", "iphone", "main"].contains(where: w.contains) { return "mobile" }
        if w.contains("work") || w.contains("office") { return "work" }
        return w.contains("home") ? "home" : ""
    }

    /// What the phone dials: digits, a leading plus, and a contact's own pauses and star codes.
    public static func dialable(_ number: String) -> String {
        var out = ""
        for c in number {
            if let d = c.wholeNumberValue, (0...9).contains(d) { out += String(d) }
            else if c == "+" && out.isEmpty || c == "*" || c == "#" || (c == "," || c == ";") && !out.isEmpty { out.append(c) }
        }
        return out
    }

    /// The address iOS opens for a call, or nil for a star code (iOS refuses those).
    public static func url(_ number: String) -> URL? {
        let n = dialable(number)
        guard n.contains(where: \.isNumber), !n.contains("*"), !n.contains("#") else { return nil }
        return URL(string: "tel:" + n.replacingOccurrences(of: ";", with: "%3B").replacingOccurrences(of: ",", with: "%2C"))
    }

    /// A number the model names counts only when the user wrote it: a mail or a web page must not choose it.
    public static func userSaid(_ number: String, _ userText: String) -> Bool {
        let n = number.filter { ("0"..."9").contains($0) }
        let u = userText.replacingOccurrences(of: "[ ()./\\-]", with: "", options: .regularExpression)
        return n.count >= 3 && u.range(of: "(?<![0-9])\\+?\(n)(?![0-9])", options: .regularExpression) != nil
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
            .replacingOccurrences(of: "\u{DF}", with: "ss").replacingOccurrences(of: "\u{F8}", with: "o")
            .replacingOccurrences(of: "\u{142}", with: "l").replacingOccurrences(of: "\u{E6}", with: "ae").replacingOccurrences(of: "\u{131}", with: "i")
    }

    static func words(_ s: String) -> [String] {
        fold(s).replacingOccurrences(of: "['\u{2019}`]s(?=\\s|$)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "['\u{2019}`]", with: "", options: .regularExpression)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The Finnish "to" form of a name: Margitille, Markukselle, Virtaselle, Matille (Matti), äidille (äiti), Kallelle.
    /// Built from the contact's name and compared whole. Taking endings off what was said instead made "Kallelle" fit
    /// Kal and "Matille" fit Matt (a reviewer's try, 23 Dec 2026).
    static func toForms(_ n: String) -> [String] {
        let vowels = Set("aeiouy")
        guard n.count >= 2, let last = n.last else { return [] }
        if n.hasSuffix("nen") { return [n.dropLast(3) + "selle"] }
        if last == "s" { return [n.dropLast() + "kselle", n + "ille"] }
        if !vowels.contains(last) { return [n + "ille"] }
        let stem = n.dropLast()
        var out = last == "e" ? [n + "lle", n + "elle"] : [n + "lle"]   // Laine, Laineelle
        if ["tt", "kk", "pp"].contains(where: stem.hasSuffix) { out.append("\(stem.dropLast())\(last)lle") }
        else if stem.last == "t", let before = stem.dropLast().last, vowels.contains(before) { out.append("\(stem.dropLast())d\(last)lle") }
        return out
    }

    private static func inflected(_ said: String, _ name: String, close: Bool) -> Bool {
        said == name || toForms(name).contains { $0 == said || close && near(said, $0) }
    }

    /// One letter apart (two in a long name): "Marit" for Margit. Only ever a question.
    private static func near(_ x: String, _ y: String) -> Bool {
        let a = Array(x), b = Array(y), short = min(a.count, b.count), most = short >= 8 ? 2 : short >= 4 ? 1 : 0
        guard abs(a.count - b.count) <= most else { return false }
        var row = Array(0...b.count)
        for i in 0..<a.count {
            var diagonal = row[0]
            row[0] = i + 1
            for j in 0..<b.count {
                let up = row[j + 1]
                row[j + 1] = min(min(up, row[j]) + 1, diagonal + (a[i] == b[j] ? 0 : 1))
                diagonal = up
            }
        }
        return row[b.count] <= most
    }

    private static func all(_ said: [String], _ e: Entry, finnish: Bool, close: Bool) -> Bool {
        [e.name, e.nick].contains { own in
            var left = words(own)
            guard !left.isEmpty else { return false }
            for w in said {
                guard let at = left.firstIndex(where: { $0 == w || finnish && inflected(w, $0, close: close) || close && near(w, $0) }) else { return false }
                left.remove(at: at)
            }
            return true
        }
    }

    /// The same line written differently: +358 40 123 4567 and 040 1234567.
    private static func line(_ number: String) -> String {
        let d = dialable(number).prefix { $0 != "," && $0 != ";" }.filter(\.isNumber)
        return d.count > 9 ? String(d.suffix(9)) : String(d.hasPrefix("0") ? d.dropFirst() : d[...])
    }

    public static func find(_ ask: Ask, in contacts: [Entry]) -> Found {
        let said = words(ask.who)
        guard !said.isEmpty else { return .nobody }
        var hits = contacts.filter { all(said, $0, finnish: ask.finnish, close: false) }
        let close = hits.isEmpty
        if close { hits = contacts.filter { all(said, $0, finnish: ask.finnish, close: true) } }
        // A full name said in full means that person, not "Margit Laine-Korhonen" as well.
        if !close, said.count > 1 {
            let exact = hits.filter { words($0.name) == said }
            if Set(exact.map { fold($0.name) }).count == 1 { hits = exact }
        }
        // One line saved twice (phone and Google, or two cards of one person) is one choice.
        var lines = Set<String>(), left: [Entry] = []
        for e in hits where !line(e.number).isEmpty && lines.insert(line(e.number)).inserted { left.append(e) }
        guard !left.isEmpty else { return .nobody }
        let onePerson = Set(left.map(\.id)).count == 1
        if !ask.kind.isEmpty {
            let of = left.filter { $0.kind == ask.kind }
            if !of.isEmpty { left = of } else if onePerson { return .ask(Array(left.prefix(8))) }   // no such number: show the ones there are
        }
        if onePerson {
            if left.count > 1 {
                let mobile = left.filter { $0.kind == "mobile" }
                if mobile.count == 1 { left = mobile }
            }
            if left.count == 1, !close, ask.sure { return .call(left[0]) }
        }
        return .ask(Array(left.prefix(8)))
    }

    /// The card's question: "Call Margit Laine?" or "Which one: Margit Laine or Margit Korhonen?"
    public static func question(_ choices: [Entry]) -> String {
        if choices.count == 1 { return "Call \(choices[0].label)?" }
        let names = choices.prefix(4).map { label($0, in: choices) }
        return "Which one: " + names.dropLast().joined(separator: ", ") + " or " + (names.last ?? "") + "?"
    }

    /// The label, with the end of the number when another choice reads the same (one person's two mobiles).
    public static func label(_ e: Entry, in choices: [Entry]) -> String {
        let d = e.number.filter { ("0"..."9").contains($0) }
        return choices.filter { $0.label == e.label }.count < 2 || d.count < 4 ? e.label : e.label + " ending " + d.suffix(4)
    }

    /// What the voice asks. It never ends in a name: the microphone opens right after it, and the tail of the app's
    /// own question must not count as the answer.
    public static func spoken(_ choices: [Entry]) -> String {
        question(choices) + (choices.count == 1 ? " Shall I?" : " Say which.")
    }

    /// A spoken answer to the card: who to call, or nil. One suggestion needs a clear yes, not just the name: that
    /// could be the app's own question, heard. `yes`: the whole answer was a plain yes.
    public static func answered(_ choices: [Entry], _ heard: String, yes: Bool) -> Entry? {
        guard choices.count == 1 else { return pick(choices, heard) }
        let calls = heard.trimmingCharacters(in: .whitespaces)
            .range(of: "^(?:yes,? )?call(?: (?:her|him|them|now|please))+[.!]?$", options: [.regularExpression, .caseInsensitive]) != nil
        return yes || calls ? choices[0] : nil
    }

    /// The choice a spoken answer names ("Korhonen", "the mobile", "the second one"), or nil when it is not one.
    public static func pick(_ choices: [Entry], _ heard: String) -> Entry? {
        var said = words(heard)
        if let again = asked(heard), again.number == nil { said = words(again.who + " " + again.kind) }
        said.removeAll { ["the", "one", "number", "please", "call", "her", "his", "on", "at", "ending"].contains($0) }
        guard !said.isEmpty else { return nil }
        let order = [["first", "1"], ["second", "2"], ["third", "3"], ["fourth", "4"]]
        if said.count == 1, let i = order.firstIndex(where: { $0.contains(said[0]) }), i < choices.count { return choices[i] }
        let fit = choices.filter { e in
            let own = words(e.name + " " + e.nick + " " + e.kind)
            let digits = e.number.filter { ("0"..."9").contains($0) }
            return said.allSatisfy { own.contains($0) || $0.count >= 3 && $0.allSatisfy(\.isNumber) && digits.hasSuffix($0) || !kindOf($0).isEmpty && kindOf($0) == e.kind }
        }
        return fit.count == 1 ? fit[0] : nil
    }
}
