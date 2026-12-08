import AVFoundation
import NaturalLanguage

/// Picks the speech voice for one sentence by detecting its language on device
/// (`NLLanguageRecognizer`). Falls back to the given voice when the sentence is too short
/// to judge, the detection is not confident, or no voice is installed for the language.
final class SpokenLanguage {
    static let minimumLetters = 12
    static let minimumConfidence = 0.6

    private var cache: [String: AVSpeechSynthesisVoice?] = [:]

    /// A voice the user picked in the menu (nil: automatic). It is used for sentences in its own language.
    var chosen: AVSpeechSynthesisVoice? { didSet { cache.removeAll() } }

    func voice(for sentence: String, fallback: AVSpeechSynthesisVoice?) -> AVSpeechSynthesisVoice? {
        let fallback = chosen ?? fallback ?? Self.best(for: Self.base(Locale.current.identifier))
        guard let code = Self.detect(sentence) else { return fallback }
        // Same language as the fallback: keep it, it carries the user's regional variant.
        if let fallback, Self.base(fallback.language) == Self.base(code) { return fallback }
        if let cached = cache[code] { return cached ?? fallback }
        let found = Self.installedVoice(for: code)
        cache[code] = found
        return found ?? fallback
    }

    /// Detected language code (e.g. "fi", "zh-Hans"), or nil when short or uncertain.
    static func detect(_ sentence: String) -> String? {
        guard sentence.lazy.filter(\.isLetter).count >= minimumLetters else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sentence)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= minimumConfidence, language != .undetermined else { return nil }
        return language.rawValue
    }

    private static func installedVoice(for code: String) -> AVSpeechSynthesisVoice? {
        let scriptRegions = ["zh-Hans": "zh-CN", "zh-Hant": "zh-TW"]
        return best(for: scriptRegions[code] ?? code)
    }

    /// The natural voices installed for a language (a base code such as "en", or a full one such as "zh-CN"),
    /// best first: no novelty or robotic voices, then by quality (premium, enhanced, standard), then the user's own
    /// regional variant, then a short list of clear, bright voices.
    static func choices(for code: String) -> [AVSpeechSynthesisVoice] {
        let prefix = base(code) + "-"
        let exact = code.contains("-") ? code : nil
        let preferred = Locale.preferredLanguages.first { $0.hasPrefix(prefix) }
        let bright = ["Samantha", "Ava", "Zoe", "Allison", "Joelle", "Noelle", "Serena", "Kate", "Karen", "Satu"]
        func score(_ v: AVSpeechSynthesisVoice) -> Int {
            var s = 0
            switch v.quality {
            case .premium: s += 300
            case .enhanced: s += 200
            default: s += 100
            }
            if let exact, v.language == exact { s += 50 }
            if v.language == preferred { s += 40 }
            if bright.contains(where: { v.name.hasPrefix($0) }) { s += 20 }
            return s
        }
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(prefix) || $0.language == base(code) }
            .filter { !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.identifier.contains("eloquence") && !$0.identifier.contains("speech.synthesis.voice") }
            .sorted { (score($0), $1.name) > (score($1), $0.name) }
    }

    static func best(for code: String) -> AVSpeechSynthesisVoice? {
        choices(for: code).first ?? AVSpeechSynthesisVoice(language: code)
    }

    static func qualityName(_ v: AVSpeechSynthesisVoice) -> String {
        switch v.quality {
        case .premium: return "premium"
        case .enhanced: return "enhanced"
        default: return "standard"
        }
    }

    static func base(_ identifier: String) -> String {
        String(identifier.prefix { $0 != "-" && $0 != "_" })
    }
}
