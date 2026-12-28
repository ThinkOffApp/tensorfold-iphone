import Foundation

/// The languages offered under Settings, Voice, "I speak": one row per language, in the user's own region where there is
/// one. The phone's languages come first, then English, then the rest by name.
public enum ListeningChoices {
    public struct Choice: Equatable, Sendable, Identifiable {
        public let id: String      // the locale, such as "fi-FI"
        public let name: String    // in the language itself: "Suomi"
        public init(id: String, name: String) { self.id = id; self.name = name }
    }

    public static func base(_ id: String) -> String { String(id.prefix { $0 != "-" && $0 != "_" }).lowercased() }

    public static func list(supported: [String], preferred: [String]) -> [Choice] {
        let all = supported.map { $0.replacingOccurrences(of: "_", with: "-") }
        var regions: [String: [String]] = [:]
        for id in all { regions[base(id), default: []].append(id) }
        // The phone writes "zh-Hant-TW", the recognizer's list "zh-TW": the script is left out. Traditional Chinese in
        // another region is Taiwan's.
        let mine = preferred.map { id -> String in
            let parts = id.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
            let short = parts.enumerated().filter { $0.offset == 0 || $0.element.count != 4 }.map(\.element).joined(separator: "-")
            return parts.contains("Hant") && !all.contains(short) ? "zh-TW" : short
        }
        func pick(_ code: String) -> String? {
            guard let r = regions[code]?.sorted() else { return nil }
            if let own = mine.first(where: { r.contains($0) }) { return own }
            // "de-DE", "fi-FI"; English and Chinese have no region of their own name.
            let usual = ["en": "en-US", "zh": "zh-CN", "sv": "sv-SE", "da": "da-DK", "nb": "nb-NO", "ja": "ja-JP", "ko": "ko-KR",
                         "cs": "cs-CZ", "el": "el-GR", "uk": "uk-UA", "he": "he-IL", "ar": "ar-SA"]
            if let u = usual[code], r.contains(u) { return u }
            return r.first { $0.lowercased() == code + "-" + code } ?? r.first
        }
        func name(_ id: String) -> String {
            let l = Locale(identifier: id)
            let n = l.localizedString(forLanguageCode: base(id)) ?? id
            return n.prefix(1).uppercased(with: l) + n.dropFirst()
        }
        var order: [String] = []
        for code in mine.map(base) + ["en"] where regions[code] != nil && !order.contains(code) { order.append(code) }
        let rest = regions.keys.filter { !order.contains($0) }.compactMap { c in pick(c).map { (c, name($0)) } }
            .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }.map(\.0)
        return (order + rest).compactMap { pick($0).map { Choice(id: $0, name: name($0)) } }
    }
}
