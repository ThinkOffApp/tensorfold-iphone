import Foundation

/// "Call Margit and tell her I'm late" (23 Dec 2026): the call is one thing, what is said in it another.
/// The model writes the words, the user sees them and taps "Say it". The app cannot hear the other person.
public enum CallWords {
    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static let parts = [
        "^(.+?),? and (?:then )?((?:tell|say|ask|let|wish|thank|remind|invite|congratulate|read|sing|explain|apologi[sz]e|warn|inform)\\b.*)$",
        "^((?:.*\\b)?soita(?:tko|isitko)? .+?),? ja ((?:kerro|sano|kysy|toivota|kiit\u{e4}|muistuta|pyyd\u{e4}|kutsu|laula|lue)\\b.*)$",
        "^((?:.*\\b)?rufe? .+? an),? und ((?:sage?|frage?|erz\u{e4}hle?|w\u{fc}nsche?|erinnere?|bitte|danke|sing|lies)\\b.*)$",
    ].map(re)

    /// The call ("call Margit") and what to do in it ("tell her I'm late"), or nil when the line is not both.
    public static func split(_ raw: String) -> (call: String, words: String)? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(where: \.isNewline), t.count <= 400 else { return nil }
        let ns = t as NSString
        for r in parts {
            guard let m = r.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) else { continue }
            let words = ns.substring(with: m.range(at: 2))
            guard words.split(separator: " ").count >= 2, !forMe(words) else { return nil }
            let call = ns.substring(with: m.range(at: 1))
            return CallCore.asked(call) == nil ? nil : (call, words)
        }
        return nil
    }

    /// "…and remind me to buy milk" is for the app, not for Margit: the model gets the whole line.
    private static let me = re("^(?:tell|ask|let|wish|remind|read|warn|inform|say to|read to|explain to|sing to|sing) (?:me|us)\\b"
        + "|^\\S+ (?:minua|minulle|mulle|mua|meille|meit\u{e4}|mir|mich|uns)\\b")
    private static func forMe(_ words: String) -> Bool { me.firstMatch(in: words, range: NSRange(location: 0, length: (words as NSString).length)) != nil }

    /// What the model is asked. `owner` is the user's own name when they gave it.
    public static func prompt(_ words: String, to name: String, owner: String) -> String {
        let who = owner.isEmpty ? "the caller" : owner, language = language(of: words)
        return "[The app is phoning \(name). You will speak in that call.]\nRequest: \(words)\n\n"
            + "Write only what you say to \(name): one or two short spoken sentences, in \(language). "
            + "\"You\" is \(name). Call the user \"\(who)\", never \"I\", \"he\" or \"she\". No greeting and no introduction: the app says those. "
            + "Say only what the request says and add nothing to it. No heading, no quotation marks, no tool call."
    }

    /// Named outright, because a Finnish name made the model answer an English request in Finnish.
    static func language(of words: String) -> String {
        let first = words.lowercased().prefix { $0.isLetter }
        if ["kerro", "sano", "kysy", "toivota", "kiit\u{e4}", "muistuta", "pyyd\u{e4}", "kutsu", "laula", "lue"].contains(first) { return "Finnish" }
        if ["sag", "sage", "frag", "frage", "erz\u{e4}hl", "erz\u{e4}hle", "w\u{fc}nsch", "w\u{fc}nsche", "erinner", "erinnere", "bitte", "danke", "lies"].contains(first) { return "German" }
        return "English"
    }

    /// The most that is ever put in the bar: it has to be readable there before it is said.
    public static let most = 300

    /// A written answer as it can be said: no markup, no quotes around it, not endless.
    public static func clean(_ answer: String) -> String {
        var t = answer.replacingOccurrences(of: "(?s)```.*?(```|$)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[*_`#>|]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        let open = "\"\u{201C}\u{201E}\u{AB}\u{BB}", close = "\"\u{201D}\u{201C}\u{BB}\u{AB}"
        if t.count > 2, let a = t.first, let b = t.last, open.contains(a), close.contains(b),
           !t.dropFirst().dropLast().contains(where: { open.contains($0) || close.contains($0) }) {
            t = String(t.dropFirst().dropLast())
        }
        guard t.count > most else { return t }
        let cut = String(t.prefix(most))
        // A sentence's end has a space after it: "3.5" is none.
        let end = cut.indices.last { i in
            guard ".!?\u{2026}".contains(cut[i]) else { return false }
            let next = t.index(after: i)
            return next == t.endIndex || t[next].isWhitespace
        }
        if let end { return String(cut[...end]) }
        guard !t[cut.endIndex].isWhitespace, let space = cut.lastIndex(of: " ") else { return cut }
        return String(cut[..<space])
    }

    /// Said first in every call, so nobody takes the voice for a person. `language`: "fi", "de", anything else English.
    public static func hello(_ owner: String, language: String) -> String {
        let who = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        switch language {
        case "fi": return "Hei, t\u{e4}ss\u{e4} puhuu teko\u{e4}lyavustaja." + (who.isEmpty ? "" : " Soittaja on \(who).")
        case "de": return "Hallo, hier spricht ein KI-Assistent" + (who.isEmpty ? "." : " im Auftrag von \(who).")
        default: return "Hello, this is an AI assistant" + (who.isEmpty ? "." : " calling for \(who).")
        }
    }
    /// The language the hello is written in.
    public static func helloLanguage(_ language: String) -> String { ["fi", "de"].contains(language) ? language : "en" }

    /// 112, 911 and other short numbers: the app offers no voice there.
    public static func mayTalk(_ number: String) -> Bool {
        let main = CallCore.dialable(number).prefix { $0 != "," && $0 != ";" }
        let abroad = main.hasPrefix("+") || main.hasPrefix("00"), digits = main.filter(\.isNumber)
        guard digits.count >= (abroad ? 9 : 7) else { return false }
        return !main.contains("*") && !main.contains("#")
    }
}
