#if canImport(MLX)
import Foundation

/// The byte-fallback BPE of tokenizer.json: text goes in whole, spaces become ▁.
final class CaramelTokenizer {
    private var vocab: [String: Int32] = [:]
    private var ranks: [String: Int] = [:]
    private static let pauses: [(String, Int32)] = [("<p:200>", 73442), ("<p:500>", 73443), ("<p:900>", 73444)]

    init(_ url: URL) throws {
        let j = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let m = j["model"] as! [String: Any]
        for (k, v) in m["vocab"] as! [String: NSNumber] { vocab[k] = v.int32Value }
        for (i, s) in (m["merges"] as! [String]).enumerated() { ranks[s] = i }
    }

    func encode(_ raw: String) -> [Int32] {
        let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var ids: [Int32] = [1], rest = Substring(text)
        while !rest.isEmpty {
            let hit = Self.pauses.compactMap { p in rest.range(of: p.0).map { ($0, p.1) } }.min { $0.0.lowerBound < $1.0.lowerBound }
            ids += piece(String(rest[..<(hit?.0.lowerBound ?? rest.endIndex)]))
            guard let hit else { break }
            ids.append(hit.1)
            rest = rest[hit.0.upperBound...]
        }
        return ids
    }

    private func piece(_ s: String) -> [Int32] {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return [] }
        var parts = ("▁" + t.replacingOccurrences(of: " ", with: "▁")).unicodeScalars.map { String($0) }
        while parts.count > 1 {
            var best = Int.max, at = 0
            for i in 0..<(parts.count - 1) {
                if let r = ranks[parts[i] + " " + parts[i + 1]], r < best { best = r; at = i }
            }
            if best == Int.max { break }
            parts[at] += parts[at + 1]
            parts.remove(at: at + 1)
        }
        return parts.flatMap { p -> [Int32] in
            if let id = vocab[p] { return [id] }
            return p.utf8.map { vocab[String(format: "<0x%02X>", $0)] ?? 0 }
        }
    }
}
#endif
