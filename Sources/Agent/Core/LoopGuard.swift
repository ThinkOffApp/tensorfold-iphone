import Foundation

/// A reply that has started to repeat itself (the phone's model sometimes writes the same lines over and over until
/// the reply limit: Duo, 20 Dec 2026, 500 tokens read aloud). Pure text check, no model involved.
public enum LoopGuard {
    /// Where the repetition starts, when the end of `text` is the same block of 2 to 240 characters again and again (see
    /// `copies`; the same numbers as Android's BridgesCore). The text up to the returned offset keeps one copy of the
    /// block. nil: no repetition, or the end is inside a code block that is still open: a page or a program repeats a line
    /// for good reasons (the nine cells of a board, a grid of zeros), and the reply limit ends a real loop there.
    /// `atLimit`: a short reply (a room's, or face to face) ran into its token limit before the loop was long enough. Then 8
    /// copies of a block under 12 characters or 3 of a longer one are a loop. Never for a reply that ended by itself: three
    /// equal rows or lines are an answer.
    public static func repeatStart(_ text: String, atLimit: Bool = false) -> Int? {
        let all = Array(text.unicodeScalars)
        let n = all.count, least = atLimit ? 3 : 4
        var unit = 241, unitFrom = -1
        for p in 2...240 {
            // The space after the last sentence is not there when the reply is over.
            let open = atLimit && p >= 12 ? 1 : 0
            guard least * p <= n + open else { return nil }
            let from = repeatedFrom(all, p)
            let length = n - from + open
            // The same repeat in blocks of two or three copies: its single copies are counted.
            if length < least * p || p % unit == 0 && from == unitFrom { continue }
            if length >= p * copies(all, p, atLimit: atLimit) { return codeIsOpen(text) ? nil : copyEnd(all, from, p) }
            unit = p
            unitFrom = from
        }
        return nil
    }

    /// The end of `text` repeats, but it may be what the user asked for: the voice waits for how it goes on.
    public static func repeating(_ text: String) -> Bool {
        let all = Array(text.unicodeScalars.suffix(3 * 240))
        for p in 2...240 where 3 * p <= all.count {
            if all.count - repeatedFrom(all, p) >= p * (p < 12 ? 8 : 3) { return true }
        }
        return false
    }

    /// From where on `all` is one block of p characters again and again; its length when it is not.
    private static func repeatedFrom(_ all: [Unicode.Scalar], _ p: Int) -> Int {
        var from = all.count - p
        // A run of one character (a line of dashes, spaces) is not a loop of words.
        guard all[from...].contains(where: { $0 != all[from] }) else { return all.count }
        while from > 0, all[from - 1] == all[from - 1 + p] { from -= 1 }
        return from
    }

    /// How many equal blocks of p characters in a row are a loop. A sentence stops within about 500 to 1000 characters,
    /// blocks without words (zeros, empty rows of a board) later, table lines and small cells last: a habit table has a
    /// box or a short word ("No", "Not done") for each of the 31 days of a month in one row.
    private static func copies(_ all: [Unicode.Scalar], _ p: Int, atLimit: Bool) -> Int {
        var table = true, cell = false, box = false, line = false, words = false
        for i in (all.count - p)..<all.count {
            table = table && tableMarks.contains(all[i])
            cell = cell || all[i] == "|"
            box = box || all[i] == "["
            line = line || all[i] == "\n"
            words = words || isLetter(all[i]) && isLetter(all[i - 1])
        }
        /// How many blocks make at least so many characters.
        func over(_ chars: Int) -> Int { (chars + p - 1) / p }
        if table || cell && p < (line ? 12 : 20) || box && p < 12 && !words { return 60 }
        if atLimit { return p < 12 ? 8 : 3 }
        if p < 12 { return max(24, over(120)) }
        if !words { return min(24, over(1440)) }
        return max(min(24, over(540)), min(12, over(960)))
    }

    private static let tableMarks = Set("|-:+= \t\r\n".unicodeScalars)

    private static func isLetter(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    /// Where the first copy ends: at the end of its line or sentence when it has one, however the text came in.
    private static func copyEnd(_ all: [Unicode.Scalar], _ from: Int, _ p: Int) -> Int {
        for e in (from + p)..<min(from + 2 * p, all.count) {
            if all[e] == "\n" || all[e - 1] == "\n" { return e }
            var last = e
            while last > 0, all[last - 1].properties.isWhitespace { last -= 1 }
            if last > 0, last < e || all[e].properties.isWhitespace, ".!?…".unicodeScalars.contains(all[last - 1]) { return e }
            if "。！？".unicodeScalars.contains(all[e - 1]) { return e }
        }
        return from + p
    }

    /// The end of `text` is inside a code block. A ``` counts when it starts a line, or ends one with at most the
    /// language after it; one named in a sentence does not. A page is over at its </html>, also without its fence.
    static func codeIsOpen(_ text: String) -> Bool {
        var open = false, ended = false
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.components(separatedBy: "```")
            if parts.count % 2 == 0, parts[0].allSatisfy(\.isWhitespace)
                || parts[parts.count - 1].allSatisfy({ $0.isLetter || $0.isNumber || "+#-_".contains($0) }) {
                open.toggle()
                ended = false
            } else if open, line.range(of: "</html>", options: .caseInsensitive) != nil {
                ended = true
            }
        }
        return open && !ended
    }

    /// `text` without the repeated copies at its end; unchanged when nothing repeats.
    public static func trimmed(_ text: String, atLimit: Bool = false) -> String {
        guard let start = repeatStart(text, atLimit: atLimit) else { return text }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: Array(text.unicodeScalars).prefix(start))
        return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
