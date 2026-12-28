import Foundation

/// How far a growing answer was handed to the voice. Counted in Unicode scalars: a sign that joins the letter before it
/// (the vowel signs of Hindi and Thai, an emoji's skin tone) adds no Character, and was left out of what is read.
struct HandedOver {
    private(set) var count = 0

    /// What came after the part handed over before, or nil when nothing did.
    mutating func next(_ text: String) -> String? {
        let all = text.unicodeScalars
        guard all.count > count else { return nil }
        defer { count = all.count }
        return String(all.dropFirst(count))
    }

    /// How much of what was handed over is no longer in `text` (a loop was cut off).
    func gone(from text: String) -> Int { max(0, count - text.unicodeScalars.count) }
}

/// Buffers streamed model text and emits speakable sentences as soon as they are complete.
/// A sentence ends at a newline, or at `.`, `!`, `?` followed by whitespace (so "3.5" and
/// "v1.2" stay intact, at the cost of waiting for the next token). List markers such as
/// "1." are not treated as a sentence on their own.
///
/// The first piece of an answer may also end at a clause (`,` `;` `:` followed by whitespace) once it has
/// `earlyClauseWords` words, so that speech starts before the whole first sentence has been generated. With no
/// punctuation at all, the first piece ends after `earlyWords` complete words: a first sentence without a comma
/// otherwise keeps the voice silent for seconds while its text is already on screen. Later pieces are whole
/// sentences: by then the model is ahead of the voice. Only a very long one (a list of a thousand numbers, a paragraph
/// in Thai) is cut at a clause, a space or anywhere: Caramel has room for a limited piece, and past it the app closed.
struct SentenceChunker {
    static let longClause = 240, longest = 360
    static let earlyClauseWords = 4
    static let earlyWords = 6
    private var buffer = ""
    private var first = true
    /// Inside a ``` fence: nothing is spoken until it closes.
    private var inCode = false
    /// The answer's code was announced once already.
    private var saidCode = false
    /// Spoken once per answer in place of code or markup, which the synthesizer would read symbol by symbol.
    static let codeNote = "The code is on the screen."

    /// Feed a streamed piece; returns the sentences completed by it, already cleaned for speech.
    mutating func push(_ text: String) -> [String] {
        buffer += text
        var out: [String] = []
        var scan = buffer.startIndex, length = 0
        while scan < buffer.endIndex {
            let ch = buffer[scan]
            length += ch.unicodeScalars.count
            let next = buffer.index(after: scan)
            var cut = false
            if ch.isNewline {
                cut = true
            } else if ch == "." || ch == "!" || ch == "?", next < buffer.endIndex, buffer[next].isWhitespace {
                cut = buffer[..<next].contains(where: \.isLetter)
            } else if first, ch == "," || ch == ";" || ch == ":", next < buffer.endIndex, buffer[next].isWhitespace {
                cut = buffer[..<scan].split(whereSeparator: \.isWhitespace)
                    .filter { $0.contains(where: \.isLetter) }.count >= Self.earlyClauseWords
            }
            if !cut, !inCode, length >= Self.longClause, next < buffer.endIndex {
                cut = ",;:".contains(ch) && buffer[next].isWhitespace || length >= Self.longest && (ch.isWhitespace || length >= Self.longest + 60)
                    // A fence that is just opening stays whole.
                    && ch != "`" && buffer[next] != "`"
            }
            if cut {
                let sentence = spoken(String(buffer[..<next]))
                if !sentence.isEmpty { out.append(sentence); first = false }
                buffer.removeSubrange(..<next)
                scan = buffer.startIndex
                length = 0
            } else {
                scan = next
            }
        }
        if first, let end = Self.earlyWordsEnd(buffer) {
            let piece = spoken(String(buffer[..<end]))
            if !piece.isEmpty { out.append(piece); first = false }
            buffer.removeSubrange(..<end)
        }
        return out
    }

    /// Where the `earlyWords`-th complete word ends (a word is complete once whitespace follows it; only words
    /// with a letter count), or nil while fewer are complete.
    static func earlyWordsEnd(_ text: String) -> String.Index? {
        var words = 0
        var inWord = false
        var hasLetter = false
        for index in text.indices {
            let ch = text[index]
            if ch.isWhitespace {
                if inWord, hasLetter {
                    words += 1
                    if words == earlyWords { return index }
                }
                inWord = false
                hasLetter = false
            } else {
                inWord = true
                if ch.isLetter { hasLetter = true }
            }
        }
        return nil
    }

    /// End of answer: returns whatever is left, cleaned, or nil if nothing speakable remains.
    mutating func flush() -> String? {
        let rest = spoken(buffer)
        reset()
        return rest.isEmpty ? nil : rest
    }

    /// The last `count` Unicode scalars are taken back (the answer was cut there): what is not said yet of them is left out.
    mutating func drop(_ count: Int) { buffer = String(buffer.unicodeScalars.dropLast(count)) }

    mutating func reset() { buffer = ""; first = true; inCode = false; saidCode = false }

    /// A cut piece as it should be spoken: code (inside a fence, or a line that reads as HTML, CSS or script)
    /// becomes `codeNote` once per answer and silence after that; anything else is `speakable`.
    private mutating func spoken(_ raw: String) -> String {
        let fences = raw.components(separatedBy: "```").count - 1
        let words = Self.named(raw)
        guard inCode || fences > 0 || Self.looksLikeCode(words) else { return Self.speakable(words) }
        if fences % 2 == 1 { inCode.toggle() }
        if saidCode { return "" }
        saidCode = true
        return Self.codeNote
    }

    /// A single tag in backticks that a sentence only talks about ("Use the `</p>` tag") is a word: its name. As on Android.
    static func named(_ text: String) -> String {
        text.replacingOccurrences(of: "(?<!`)`</?([A-Za-z][A-Za-z0-9]*)(?:\\s[^`<>]*)?/?>`(?!`)", with: "$1", options: .regularExpression)
    }

    /// A line of markup or code: starts with a tag, closes one, or ends like a statement or block.
    static func looksLikeCode(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if t.hasPrefix("<") && t.contains(">") { return true }
        if t.contains("</") || t.contains("/>") { return true }
        if let last = t.last, "{}".contains(last) { return true }
        if t.hasPrefix("}") { return true }
        func has(_ pattern: String) -> Bool { t.range(of: pattern, options: .regularExpression) != nil }
        if has(#"[A-Za-z0-9_\]\)]\s*(=>|===|!==|\+=|-=)\s*"#) { return true }
        // Prose ends in ";" too ("It opens at ten;") and starts with "if" or "for" ("if you travel (it gets cold)").
        return (t.hasSuffix(";") || has(#"^(const|let|var|function|return|if|for|while)\b.*[=({]"#)) && !readsAsProse(t)
    }

    /// At least four plain words, and no sign that only code has once links, marks like [1] and asides in brackets are out.
    static func readsAsProse(_ text: String) -> Bool {
        if text.range(of: #"^import\b.*["'{*]|^[a-z]+-[a-z-]+\s*:"#, options: .regularExpression) != nil { return false }
        var t = text
        for (pattern, template) in [("!?\\[([^\\]]*)\\]\\([^)]*\\)", "$1"), ("`([^`]*)`", "x"), ("\\[\\d+\\]", ""), ("\\*{1,3}(\\S[^*]*)\\*{1,3}", "$1"),
                                    ("(?<=\\p{L})\\((s|es|en|in|inn|nen|innen)\\)", "")] {
            t = t.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        let words = t.split(whereSeparator: \.isWhitespace)
            .filter { $0.range(of: #"^["'(\u201C\u201E\u2018]*\p{L}[\p{L}'\u2019-]*["')\u201D\u201C\u2019,.:;!?]*$"#, options: .regularExpression) != nil }
        guard words.count >= 4 else { return false }
        t = t.replacingOccurrences(of: #"(^|\s)\([^()=<>{}\[\];]*\)"#, with: " ", options: .regularExpression)
        return t.range(of: #"[=<>{}()\[\]]|\$[A-Za-z{]|&&|\|\||\w\+\+"#, options: .regularExpression) == nil
    }

    /// Strips markdown so the synthesizer does not read symbols aloud.
    /// Returns "" when nothing pronounceable is left (rules, fences, blank lines).
    static func speakable(_ raw: String) -> String {
        var s = raw
        for (pattern, template) in replacements {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.contains(where: { $0.isLetter || $0.isNumber }) ? s : ""
    }

    private static let replacements: [(String, String)] = [
        ("```[A-Za-z0-9_+-]*", " "),                    // code fences (and their language tag)
        ("!?\\[([^\\]]*)\\]\\([^)]*\\)", "$1"),         // [text](url) and ![alt](url) -> text
        ("(?m)^\\s{0,3}(#{1,6}|>+|[-*+])\\s+", ""),     // headings, quotes, bullets
        ("[*`~#|]", ""),                                // emphasis, inline code, tables
        ("_", " "),                                     // _emphasis_ and snake_case
        ("\\s+", " "),
    ]
}
