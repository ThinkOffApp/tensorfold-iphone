import Foundation

/// Puts a dictation's pieces together: words that will not change any more, then the current guess behind them.
public struct HeardText: Sendable {
    private var settled = ""
    private var guess = ""

    public init() {}

    /// One result; returns everything heard so far.
    public mutating func add(_ text: String, final: Bool) -> String {
        if final {
            settled = Self.join(settled, text)
            guess = ""
        } else {
            guess = text
        }
        return Self.join(settled, guess)
    }

    /// The recognizer usually sends its own space between two pieces, but not always.
    static func join(_ a: String, _ b: String) -> String {
        let left = a.trimmingCharacters(in: .whitespacesAndNewlines), right = b.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty else { return right }
        guard let first = right.first else { return left }
        // A full stop or comma that arrives alone, and languages written without spaces.
        if ",.;:!?\u{2026}\u{3002}\u{3001}\u{FF0C}\u{FF1F}\u{FF01}".contains(first) || !spaced(left.last) || !spaced(first) { return left + right }
        return left + " " + right
    }

    /// Chinese, Japanese and Thai put no space between words.
    private static func spaced(_ c: Character?) -> Bool {
        guard let v = c?.unicodeScalars.first?.value else { return true }
        return !(0x0E00...0x0E7F ~= v || 0x3000...0x30FF ~= v || 0x3400...0x9FFF ~= v || 0xF900...0xFAFF ~= v || 0xFF00...0xFFEF ~= v)
    }
}
