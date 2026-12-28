import Foundation

/// The text of an attached document: how a text file's bytes become words, and how much of it goes to the model.
public enum DocumentText {
    /// A text file's words: UTF-16 when it starts with that mark, else UTF-8, else Windows-1252 (older Windows programs
    /// save ä, ö and ü that way, and read as UTF-8 each of them was lost). `cut`: the bytes end at a read limit, perhaps
    /// in the middle of a character.
    public static func decode(_ data: Data, cut: Bool) -> String {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            let low = bytes[0] == 0xFF ? 0 : 1   // which byte of a pair is the small one
            let units = stride(from: 2, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0 + low]) | UInt16(bytes[$0 + 1 - low]) << 8 }
            return String(decoding: units, as: UTF16.self)
        }
        let body = data.dropFirst(bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0)
        for drop in 0...(cut ? 3 : 0) {
            if let text = String(data: body.dropLast(drop), encoding: .utf8) { return text }
        }
        // One damaged byte does not turn a UTF-8 file into another encoding: its other letters say what it is.
        let loose = String(decoding: body, as: UTF8.self)
        var bad = 0, good = 0
        for u in loose.unicodeScalars where u.value >= 0x80 { if u.value == 0xFFFD { bad += 1 } else { good += 1 } }
        if good > bad { return loose }
        return String(data: body, encoding: .windowsCP1252) ?? String(data: body, encoding: .isoLatin1) ?? loose
    }

    /// Spaces and empty lines that only cost tokens: runs of spaces become one, three or more line breaks two.
    /// Tabs stay: they say which column of a table a value is in, also after an empty one.
    /// Control characters other than tab and line break are taken out: they are not text.
    public static func clean(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        s = s.replacingOccurrences(of: "[\\u0000-\\u0008\\u000B\\u000C\\u000E-\\u001F\\u007F]", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "[ \\u00A0]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: " ?\\t ?", with: "\t", options: .regularExpression)
        s = s.replacingOccurrences(of: "[ \\t]*\\n *", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The document cut to about `maxTokens` (as ChatArchive.tokens counts): whole pages from the start while they fit,
    /// or the start of the text, ended at a word, when not even the first page does. `wholePages` counts those pages
    /// (0 for a part of one); a text file is cut at a word.
    public static func fit(_ pages: [String], separator: String, byPage: Bool, maxTokens: Int)
        -> (text: String, wholePages: Int, all: Bool) {
        guard maxTokens > 0 else { return ("", 0, false) }
        var count = 0, left = maxTokens
        for page in pages {
            let start = ChatArchive.start(of: page, maxTokens: left)
            guard start.endIndex == page.endIndex else { break }
            left -= ChatArchive.tokens(page) + separator.count
            count += 1
            if left <= 0 { break }
        }
        let whole = pages.prefix(count).joined(separator: separator)
        if count == pages.count { return (whole, count, true) }
        if byPage, !whole.isEmpty { return (whole, count, false) }
        let all = pages.joined(separator: separator)
        var cut = ChatArchive.start(of: all, maxTokens: maxTokens)
        if let space = cut.lastIndex(where: { $0 == " " || $0 == "\n" || $0 == "\t" }), space.utf16Offset(in: all) > cut.utf16.count / 2 {
            cut = cut[..<space]
        }
        return (String(cut), 0, false)
    }
}
