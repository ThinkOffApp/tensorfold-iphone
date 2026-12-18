import Foundation

/// The plain-words part of the stats line after a reply: reading speed from the measured decode speed, and how warm
/// the phone is. Nothing here is estimated beyond the fixed 0.75 words per token.
public enum FriendlyStats {
    /// English text runs at about 0.75 words per token.
    public static let wordsPerToken = 0.75

    /// "about 7 words a second" from the measured decode tokens per second; nil when there is no measurement
    /// (0, negative or not a number, as from the Simulator's stand-in engine).
    public static func wordsLine(decodeTokPerSec: Double) -> String? {
        guard decodeTokPerSec.isFinite, decodeTokPerSec > 0 else { return nil }
        let words = Int((decodeTokPerSec * wordsPerToken).rounded())
        if words < 1 { return "less than 1 word a second" }
        return words == 1 ? "about 1 word a second" : "about \(words) words a second"
    }

    public enum Heat: Equatable, Sendable {
        case cool, warm, hot

        public var label: String {
            switch self {
            case .cool: return "cool"
            case .warm: return "warm"
            case .hot: return "hot"
            }
        }
    }

    /// ProcessInfo.ThermalState's raw value: 0 nominal is cool, 1 fair and 2 serious warm, 3 critical (or above) hot.
    public static func heat(thermalState raw: Int) -> Heat {
        switch raw {
        case ..<1: return .cool
        case 1...2: return .warm
        default: return .hot
        }
    }
}
