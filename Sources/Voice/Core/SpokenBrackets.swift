import Foundation

/// Round brackets never reach Caramel: a leading "(style)" is how the app tells that voice how to sound. With brackets in
/// the text the male voice said the phrase twice or went on for seconds in babble (reproduced on the Mac, 24 Dec 2026,
/// after a TestFlight report on 0.7.1); with commas it read the same sentences once.
enum SpokenBrackets {
    static func words(_ text: String) -> String {
        guard text.contains("(") || text.contains(")") else { return text }
        var s = text
        // "word(s)" is "words"; the space matters, "f (s)" is something else.
        s = s.replacingOccurrences(of: #"(?<=\p{L})\((s|es)\)"#, with: "$1", options: [.regularExpression, .caseInsensitive])
        // "twenty (twenty)": the bracket only repeats the words before it.
        s = s.replacingOccurrences(of: #"(?i)(\b[\p{L}\p{N}][\p{L}\p{N} '-]*?)\s*\(\s*\1\s*\)"#, with: "$1", options: .regularExpression)
        s = withoutInitials(s)
        s = s.replacingOccurrences(of: #"\s*\(\s*"#, with: ", ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s*\)"#, with: ",", options: .regularExpression)
        // Tidy up: commas in a row, one beside a stronger mark, one at the start.
        s = s.replacingOccurrences(of: #",(\s*,)+"#, with: ",", options: .regularExpression)
        s = s.replacingOccurrences(of: #",\s*([.!?:;])"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"([.!?:;])\s*,\s*"#, with: "$1 ", options: .regularExpression)
        s = s.replacingOccurrences(of: #",(?=[\p{L}\p{N}])(?<!\p{N},)"#, with: ", ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^[\s,]+"#, with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// "World Health Organization (WHO)": the letters are the first ones of the words before them, and the voice mangles
    /// them, so they are left out. Any other abbreviation is said.
    private static func withoutInitials(_ text: String) -> String {
        guard let find = try? NSRegularExpression(pattern: #"\s*\(([A-Z]{2,8})s?\)"#) else { return text }
        var out = text
        for m in find.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let whole = Range(m.range, in: text), let short = Range(m.range(at: 1), in: text),
                  let cut = Range(m.range, in: out) else { continue }
            let before = text[..<whole.lowerBound].split(whereSeparator: { !$0.isLetter }).suffix(text[short].count)
            if String(before.compactMap(\.first)).uppercased() == text[short] { out.removeSubrange(cut) }
        }
        return out
    }
}
