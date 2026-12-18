import Foundation

/// How Caramel says a sentence. The raw values are Caramel's own tone names.
public enum VoiceMood: String, CaseIterable, Sendable {
    case normal, happy, excited, serious, thinking, shout

    public var title: String { self == .normal ? "Calm" : rawValue.capitalized }
    /// The same mood on the face (stage.mood in stage.html).
    public var face: String {
        switch self {
        case .normal: return "calm"
        case .thinking: return "curious"
        case .shout: return "excited"
        default: return rawValue
        }
    }

    /// A mood by the words people use for it; nil for anything else.
    public static func named(_ word: String) -> VoiceMood? {
        switch word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "normal", "calm", "neutral", "relaxed": return .normal
        case "happy", "cheerful", "friendly", "warm", "joyful": return .happy
        case "excited", "enthusiastic", "energetic": return .excited
        case "serious", "sad", "grave", "solemn", "formal": return .serious
        case "thinking", "thoughtful", "curious", "pensive": return .thinking
        case "shout", "shouting", "loud", "angry", "yell": return .shout
        default: return nil
        }
    }

    /// Automatic: the mood a sentence asks for by itself, or `current` (the answer's mood so far). Never shouts.
    public static func guess(_ sentence: String, current: VoiceMood) -> VoiceMood {
        let t = sentence.lowercased()
        func has(_ words: [String]) -> Bool {
            words.contains { t.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }
        }
        if has(["sorry", "unfortunately", "sadly", "warning", "danger", "dangerous", "died", "death", "killed", "war", "emergency"]) {
            return .serious
        }
        if t.hasPrefix("hmm") || has(["let me think", "i wonder"]) { return .thinking }
        if t.hasSuffix("!!") || has(["wow", "amazing", "incredible", "congratulations", "awesome"]) { return .excited }
        if t.hasSuffix("!") || has(["glad", "happy to", "haha", "great question"]) { return .happy }
        return current
    }
}
