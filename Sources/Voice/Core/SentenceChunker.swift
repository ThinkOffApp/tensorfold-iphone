import Foundation

/// Buffers streamed model text and emits speakable sentences as soon as they are complete.
/// A sentence ends at a newline, or at `.`, `!`, `?` followed by whitespace (so "3.5" and
/// "v1.2" stay intact, at the cost of waiting for the next token). List markers such as
/// "1." are not treated as a sentence on their own.
///
/// The first piece of an answer may also end at a clause (`,` `;` `:` followed by whitespace) once it has
/// `earlyClauseWords` words, so that speech starts before the whole first sentence has been generated. With no
/// punctuation at all, the first piece ends after `earlyWords` complete words: a first sentence without a comma
/// otherwise keeps the voice silent for seconds while its text is already on screen. Later pieces are whole
/// sentences: by then the model is ahead of the voice.
struct SentenceChunker {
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
        var scan = buffer.startIndex
        while scan < buffer.endIndex {
            let ch = buffer[scan]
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
            if cut {
                let sentence = spoken(String(buffer[..<next]))
                if !sentence.isEmpty { out.append(sentence); first = false }
                buffer.removeSubrange(..<next)
                scan = buffer.startIndex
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

    mutating func reset() { buffer = ""; first = true; inCode = false; saidCode = false }

    /// A cut piece as it should be spoken: code (inside a fence, or a line that reads as HTML, CSS or script)
    /// becomes `codeNote` once per answer and silence after that; anything else is `speakable`.
    private mutating func spoken(_ raw: String) -> String {
        let fences = raw.components(separatedBy: "```").count - 1
        guard inCode || fences > 0 || Self.looksLikeCode(raw) else { return Self.speakable(raw) }
        if fences % 2 == 1 { inCode.toggle() }
        if saidCode { return "" }
        saidCode = true
        return Self.codeNote
    }

    /// A line of markup or code: starts with a tag, closes one, or ends like a statement or block.
    static func looksLikeCode(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if t.hasPrefix("<") && t.contains(">") { return true }
        if t.contains("</") || t.contains("/>") { return true }
        if let last = t.last, "{};".contains(last) { return true }
        if t.hasPrefix("}") { return true }
        return t.range(of: #"^(const|let|var|function|return|if|for|while)\b.*[=({]"#, options: .regularExpression) != nil
            || t.range(of: #"[A-Za-z0-9_\]\)]\s*(=>|===|!==|\+=|-=)\s*"#, options: .regularExpression) != nil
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
