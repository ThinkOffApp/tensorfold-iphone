import Foundation

/// Caramel reads digits wrong about one time in ten (its makers say so), so numbers reach it as words.
enum SpokenNumbers {
    static func words(_ text: String) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .spellOut
        guard let find = try? NSRegularExpression(pattern: #"(?<![\w.,])(\$|€|£)?(\d{1,3}(?:,\d{3})+|\d+)(\.\d+)?(%|°C|°F|°)?(?![\w])((?<=[\d]) (?:thousand|million|billion|trillion)\b)?"#) else { return text }
        var out = text
        for m in find.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            func part(_ i: Int) -> String { Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
            let whole = part(2).replacingOccurrences(of: ",", with: "")
            guard whole.count <= 12, let n = Int(whole), let range = Range(m.range, in: out) else { continue }
            var said = whole.count == 4 && part(2).count == 4 && part(3).isEmpty && part(1).isEmpty && part(4).isEmpty
                ? year(n, formatter) : formatter.string(from: n as NSNumber) ?? whole
            if !part(3).isEmpty {
                said += " point " + part(3).dropFirst().compactMap { $0.wholeNumberValue }
                    .compactMap { formatter.string(from: $0 as NSNumber) }.joined(separator: " ")
            }
            // "$5 million" is "five million dollars".
            said += part(5)
            let one = n == 1 && part(3).isEmpty && part(5).isEmpty
            switch part(1) {
            case "$": said += one ? " dollar" : " dollars"
            case "€": said += one ? " euro" : " euros"
            case "£": said += one ? " pound" : " pounds"
            default: break
            }
            switch part(4) {
            case "%": said += " percent"
            case "°C": said += " degrees Celsius"
            case "°F": said += " degrees Fahrenheit"
            case "°": said += " degrees"
            default: break
            }
            out.replaceSubrange(range, with: said)
        }
        return out
    }

    /// 1969 is "nineteen sixty-nine", 2026 "twenty twenty-six"; 2000 to 2009 and round thousands stay plain numbers.
    private static func year(_ n: Int, _ f: NumberFormatter) -> String {
        let plain = f.string(from: n as NSNumber) ?? String(n), high = n / 100, low = n % 100
        guard (1100...2099).contains(n), !(2000...2009).contains(n),
              let a = f.string(from: high as NSNumber), let b = f.string(from: low as NSNumber) else { return plain }
        return low == 0 ? a + " hundred" : low < 10 ? "\(a) oh \(b)" : "\(a) \(b)"
    }
}
