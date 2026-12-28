import Foundation

/// A model's answer as pieces to draw: **bold**, *italic*, `code`, ``` blocks, "# headings" and "- " points without their marks.
/// Until 0.8 the chat showed the marks themselves (seen in a tester's video, 27 Dec 2026). Android's RichText does the same.
/// Marks without a partner stay as typed. Only what is drawn changes: the text that is copied, read aloud or sent on is the model's.
public enum ReplyText {
    public enum Kind: Equatable { case plain, bold, italic, code, block, label }
    public struct Piece: Equatable {
        public let text: String
        public let kind: Kind
        public init(_ text: String, _ kind: Kind = .plain) { self.text = text; self.kind = kind }
    }

    /// `writing`: the end is still missing, so an opened mark counts already and does not flash up as stars.
    public static func pieces(_ reply: String, writing: Bool = false) -> [Piece] {
        guard reply.contains(where: { $0 == "*" || $0 == "`" || $0 == "#" || $0 == "-" || $0 == "+" }) else {
            return reply.isEmpty ? [] : [Piece(reply)]
        }
        var out: [Piece] = []
        func add(_ text: String, _ kind: Kind = .plain) {
            guard !text.isEmpty else { return }
            if let last = out.last, last.kind == kind { out[out.count - 1] = Piece(last.text + text, kind) } else { out.append(Piece(text, kind)) }
        }
        let lines = reply.split(separator: "\n", omittingEmptySubsequences: false)
        var i = 0
        while i < lines.count {
            if i > 0 { add("\n") }
            let line = lines[i], bare = line.drop { $0 == " " || $0 == "\t" }
            if bare.hasPrefix("```"), !bare.dropFirst(3).contains("`") {
                let name = bare.dropFirst(3).trimmingCharacters(in: .whitespaces)
                let end = lines[(i + 1)...].firstIndex { $0.drop { $0 == " " || $0 == "\t" }.hasPrefix("```") }
                if end == nil, !writing, i + 1 >= lines.count { add(String(line)); i += 1; continue }
                if !name.isEmpty { add(name, .label); add("\n") }
                add(lines[(i + 1)..<(end ?? lines.count)].joined(separator: "\n"), .block)
                i = (end ?? lines.count) + 1
                continue
            }
            let indent = String(line.prefix(line.count - bare.count))
            let marks = bare.prefix { $0 == "#" }.count
            if (1...6).contains(marks), bare.dropFirst(marks).first == " " {
                add(inline(bare.dropFirst(marks).drop { $0 == " " }, writing: writing).map(\.text).joined(), .bold)
            } else if let first = bare.first, "-*+".contains(first), bare.dropFirst().first == " ", bare.dropFirst().contains(where: { $0 != " " }) {
                add(indent + "•  ")
                for p in inline(bare.dropFirst().drop { $0 == " " }, writing: writing && i == lines.count - 1) { add(p.text, p.kind) }
            } else {
                for p in inline(line, writing: writing && i == lines.count - 1) { add(p.text, p.kind) }
            }
            i += 1
        }
        return out
    }

    /// One line's **bold**, *italic* and `code`. One star counts only around words: "2*3*4" and "*.txt" keep theirs.
    private static func inline(_ line: Substring, writing: Bool) -> [Piece] {
        var out: [Piece] = [], plain = "", rest = line
        func word(_ c: Character?) -> Bool { c.map { $0.isLetter || $0.isNumber } ?? false }
        func flush() { if !plain.isEmpty { out.append(Piece(plain)); plain = "" } }
        while let c = rest.first {
            if c == "`" {
                let after = rest.dropFirst()
                if let end = after.firstIndex(of: "`"), end > after.startIndex {
                    flush(); out.append(Piece(String(after[..<end]), .code))
                    rest = after[after.index(after: end)...]
                    continue
                }
            } else if c == "*", rest.hasPrefix("**"), let first = rest.dropFirst(2).first ?? (writing ? "x" : nil), first != " ", first != "*" {
                let after = rest.dropFirst(2)
                if let end = after.range(of: "**"), end.lowerBound > after.startIndex {
                    flush(); out.append(Piece(after[..<end.lowerBound].replacingOccurrences(of: "`", with: ""), .bold))
                    rest = after[end.upperBound...]
                    continue
                }
                if writing {
                    // The closing stars come one at a time.
                    let soFar = after.last == "*" ? after.dropLast() : after
                    flush(); if !soFar.isEmpty { out.append(Piece(soFar.replacingOccurrences(of: "`", with: ""), .bold)) }
                    return out
                }
            } else if c == "*", word(rest.dropFirst().first), !word(plain.last ?? out.last?.text.last) {
                let after = rest.dropFirst()
                if let end = after.firstIndex(of: "*"), after[after.index(before: end)] != " " {
                    let next = after[after.index(after: end)...]
                    if next.first != "*", !word(next.first) {
                        flush(); out.append(Piece(after[..<end].replacingOccurrences(of: "`", with: ""), .italic))
                        rest = next
                        continue
                    }
                }
            }
            plain.append(c)
            rest = rest.dropFirst()
        }
        flush()
        return out
    }
}
