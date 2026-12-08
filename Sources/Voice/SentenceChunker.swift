import Foundation

/// Buffers streamed model text and emits speakable sentences as soon as they are complete.
/// A sentence ends at a newline, or at `.`, `!`, `?` followed by whitespace (so "3.5" and
/// "v1.2" stay intact, at the cost of waiting for the next token). List markers such as
/// "1." are not treated as a sentence on their own.
struct SentenceChunker {
    private var buffer = ""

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
            }
            if cut {
                let sentence = Self.speakable(String(buffer[..<next]))
                if !sentence.isEmpty { out.append(sentence) }
                buffer.removeSubrange(..<next)
                scan = buffer.startIndex
            } else {
                scan = next
            }
        }
        return out
    }

    /// End of answer: returns whatever is left, cleaned, or nil if nothing speakable remains.
    mutating func flush() -> String? {
        let rest = Self.speakable(buffer)
        buffer = ""
        return rest.isEmpty ? nil : rest
    }

    mutating func reset() { buffer = "" }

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
