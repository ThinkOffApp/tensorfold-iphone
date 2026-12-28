import Foundation

/// The words of a room message with its web addresses as links. Other people and agents write them, so only http and
/// https stay links: a setup code (RoomPhoneLink) works through the camera only, and nothing opens another app's scheme.
enum RoomLinks {
    /// Inline Markdown, with links on what is a web address: written bare, as [text](address), or alone in backticks.
    /// The characters are those of the Markdown; only links are added and taken away.
    static func styled(_ text: String) -> AttributedString {
        let marked = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        // Looked through as an array, which is much faster than the AttributedString itself.
        let u = Array(String(marked.characters).unicodeScalars), places = marked.unicodeScalars
        var out = marked, runEnd = 0
        for run in marked.runs {
            let runStart = runEnd
            runEnd += places.distance(from: run.range.lowerBound, to: run.range.upperBound)
            var range = runStart..<runEnd
            func link(_ found: [(range: Range<Int>, url: URL)]) {
                var at = run.range.lowerBound, offset = runStart
                for f in found {
                    let start = places.index(at, offsetBy: f.range.lowerBound - offset)
                    at = places.index(start, offsetBy: f.range.count)
                    offset = f.range.upperBound
                    out[start..<at].link = f.url
                }
            }
            if run.inlinePresentationIntent?.contains(.code) == true, run.link == nil {
                while let c = u[range].first, c.properties.isWhitespace { range = range.lowerBound + 1..<range.upperBound }
                while let c = u[range].last, c.properties.isWhitespace { range = range.lowerBound..<range.upperBound - 1 }
                link(addresses(in: u[range], range, trimmed: false).filter { $0.range == range })
                continue
            }
            if let own = run.link {
                // The words of a [text](address). An address the Markdown found by itself is looked at again below: it
                // takes a "]" or "}" after it along, and finds none inside brackets.
                if own != URL(string: string(u[range])) {
                    if !isWeb(own) { out[run.range].link = nil }
                    continue
                }
                out[run.range].link = nil
                // It also leaves out a "_" or a quote at the end, which can be the address's own.
                var end = runEnd
                while end < u.count, !isStop(u[end]), u[end] == "_" || endsAddress(u[end]) { end += 1 }
                if end == u.count || isStop(u[end]) { range = runStart..<end }
            }
            link(addresses(in: u[...], range, wholeRun: run.link != nil))
        }
        return out
    }

    static func isWeb(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host?.isEmpty == false
    }

    private static func string(_ u: ArraySlice<Unicode.Scalar>) -> String { String(String.UnicodeScalarView(u)) }

    /// The bare web addresses in a range of a text, without the punctuation and brackets around them. One pass, whatever
    /// the text. An address that seems to go on after the range is left out, unless the range is known to be whole.
    private static func addresses(in u: ArraySlice<Unicode.Scalar>, _ range: Range<Int>, trimmed: Bool = true, wholeRun: Bool = false) -> [(range: Range<Int>, url: URL)] {
        var out: [(range: Range<Int>, url: URL)] = []
        var from = range.lowerBound
        while let mark = u[from..<range.upperBound].firstIndex(of: ":") {
            let after = mark + 1
            guard u[after..<range.upperBound].starts(with: "//".unicodeScalars), let start = scheme(before: mark, notBefore: from, in: u) else { from = after; continue }
            let before = start > u.startIndex ? u[start - 1] : nil
            // Up to a space, or a quote, a bar or a bracket that closes nothing in the address.
            var end = after, open: [Unicode.Scalar] = []
            while end < range.upperBound {
                let c = u[end], next = end + 1
                if c == "\\", trimmed, next < range.upperBound, escaped.contains(u[next]) { end = next + 1; continue }
                if isStop(c) { break }
                if open.last == "\"" {
                    if c == "\"" { open.removeLast() }
                } else if c == "\"" || c == "|" {
                    if open.isEmpty, c == before || closes(c, before: next, in: u) { break }
                    if c == "\"" { open.append(c) }
                } else if let close = brackets[c] { open.append(close) }
                else if closing.contains(c) {
                    guard open.last == c else { break }
                    open.removeLast()
                }
                end = next
            }
            from = end
            // "[http://a/x.__b__]": the Markdown took a part of the address as bold, so what is left of it is another one.
            if !wholeRun, end == range.upperBound, end < u.endIndex, !endsAddress(u[end]) { continue }
            var last = end
            while trimmed, last > after, trailing.contains(u[last - 1]) { last -= 1 }
            // A "\" still in it is Markdown's, as in "my\_page".
            if let url = URL(string: string(u[start..<last]).filter { $0 != "\\" }), isWeb(url) { out.append((start..<last, url)) }
        }
        return out
    }

    private static func isStop(_ c: Unicode.Scalar) -> Bool { stops.contains(c) || c.properties.isWhitespace || c.value < 32 }
    private static func endsAddress(_ c: Unicode.Scalar) -> Bool { isStop(c) || closing.contains(c) || trailing.contains(c) || c == "\"" }

    /// If a quote or a bar with this after it ends an address: the word ends too, or the next address begins. Between
    /// other letters it is a part of it: "?family=Inter|Roboto", "?expr=up{job="api"}".
    private static func closes(_ c: Unicode.Scalar, before next: Int, in u: ArraySlice<Unicode.Scalar>) -> Bool {
        guard next < u.endIndex else { return true }
        let n = u[next]
        if n == "," || isStop(n) || closing.contains(n) { return true }
        if ".;:!?".unicodeScalars.contains(n) {
            return next + 1 == u.endIndex || isStop(u[next + 1])
        }
        let word = string(u[next...].prefix(8)).lowercased()
        return c == "|" && (word.hasPrefix("http://") || word == "https://")
    }

    /// Where "http" or "https" before a ":" starts, if it is a word of its own.
    private static func scheme(before mark: Int, notBefore from: Int, in u: ArraySlice<Unicode.Scalar>) -> Int? {
        var start = mark, name = ""
        while start > from, name.count < 6 {
            let c = u[start - 1]
            guard c.isASCII, c.properties.isAlphabetic || c.properties.numericType != nil else { break }
            name = String(c) + name
            start -= 1
        }
        return ["http", "https"].contains(name.lowercased()) ? start : nil
    }

    private static let brackets: [Unicode.Scalar: Unicode.Scalar] = ["(": ")", "[": "]", "{": "}"]
    private static let closing = Set(")]}".unicodeScalars)
    private static let stops = Set("<>`\\“”„«»，。、；！？）】」』》\u{FFFC}".unicodeScalars)
    private static let trailing = Set(".,:;!?'’*~…([{|\\".unicodeScalars)
    private static let escaped = Set("_*~-&#=+.|/()[]{}!".unicodeScalars)
}
