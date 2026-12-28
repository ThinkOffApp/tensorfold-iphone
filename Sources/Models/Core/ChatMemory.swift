import Foundation

/// What the chat model and its memory of a conversation take, in MB. The numbers only: EngineMemory asks the phone.
public enum ChatMemory {
    public static let usualTokens = 4096
    public static let extendedTokens = 16384

    /// Opt-in 16K context window for Qwen4 on 10+ GiB RAM devices with >= 5.6 GiB app headroom; 4096 otherwise.
    public static func contextTokens(qwen4: Bool, enabled: Bool, phoneIsLarge: Bool, availableMB: Int) -> Int {
        qwen4 && enabled && phoneIsLarge && availableMB >= 5600 ? extendedTokens : usualTokens
    }

    /// Conservative extra reserve over 4K (110 MB per 4K step covers Fast Mode's 305 MiB at 16K).
    public static func extraMB(qwen4: Bool, contextTokens: Int) -> Int {
        guard qwen4, contextTokens > usualTokens else { return 0 }
        return ((contextTokens - usualTokens + 4095) / 4096) * 110
    }

    /// The expert cache that fits. The voice loads after the chat model: its memory is kept free when 1024 MB of cache
    /// still fit beside it. Otherwise the model gets the room, and voiceFits keeps the voice out.
    public static func cacheMB(wantedMB: Int, availableMB: Int, needMB: Int, voiceToComeMB: Int, voiceIsComing: Bool) -> Int {
        guard availableMB > 0 else { return min(wantedMB, 1024) }     // unknown: a size that fits every phone we support
        let room = availableMB - needMB
        let besideVoice = (room - voiceToComeMB) / 64 * 64
        if voiceIsComing || besideVoice >= min(wantedMB, 1024) { return min(wantedMB, max(128, besideVoice)) }
        return min(wantedMB, max(128, room / 64 * 64))
    }

    /// Whether the model still gets a usable cache (1024 MB, or less if it wants less) beside the loaded voice.
    public static func fitsBesideVoice(wantedMB: Int, availableMB: Int, needMB: Int) -> Bool {
        availableMB > 0 && availableMB - needMB >= min(wantedMB, 1024)
    }
}
