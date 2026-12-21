import Foundation

/// A reply that has started to repeat itself (the phone's model sometimes writes the same lines over and over until
/// the reply limit: Duo, 20 Dec 2026, 500 tokens read aloud). Pure text check, no model involved.
public enum LoopGuard {
    /// Where the repetition starts, when the end of `text` is the same block three times in a row (a block of 12 to
    /// 240 characters), or a short block of 2 to 11 characters eight times in a row. The text up to the returned
    /// offset keeps one copy of the block. nil: no repetition.
    public static func repeatStart(_ text: String) -> Int? {
        let all = Array(text.unicodeScalars)
        let n = all.count
        guard n >= 16 else { return nil }
        func repeats(_ p: Int, _ times: Int) -> Bool {
            guard p * times <= n else { return false }
            for k in 1..<times {
                for i in 0..<p where all[n - p + i] != all[n - p - k * p + i] { return false }
            }
            // A run of one character (a line of dashes, spaces) is not a loop of words.
            return Set(all[(n - p)..<n]).count > 1 || p == 1
        }
        for p in 12...240 where repeats(p, 3) { return n - 2 * p }
        for p in 2...11 where repeats(p, 8) { return n - 7 * p }
        return nil
    }

    /// `text` without the repeated copies at its end; unchanged when nothing repeats.
    public static func trimmed(_ text: String) -> String {
        guard let start = repeatStart(text) else { return text }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: Array(text.unicodeScalars).prefix(start))
        return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
