#if os(iOS) && VOICE_REMOTE
import AVFoundation

/// The voice of Voice Remote's short answers: always a voice of iOS, never the Caramel voice, whose GPU work ends the app
/// behind another one. It uses the app's own audio session, which the remote's microphone keeps active.
@MainActor
final class RemoteVoice: NSObject, AVSpeechSynthesizerDelegate {
    private static let longest = 10.0   // seconds; an answer takes about two

    private let synthesizer = AVSpeechSynthesizer()
    private lazy var english = SpokenLanguage.best(for: "en")
    private var now: (utterance: AVSpeechUtterance, done: CheckedContinuation<Bool, Never>)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// Returns when it was said, or false when it was cut or iOS did not say it in time.
    func say(_ line: String) async -> Bool {
        cut()
        let utterance = AVSpeechUtterance(string: line)
        utterance.voice = english
        let id = ObjectIdentifier(utterance)
        let limit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.longest))
            guard !Task.isCancelled else { return }
            self?.end(id, false)
        }
        defer { limit.cancel() }
        return await withCheckedContinuation { done in
            now = (utterance, done)
            synthesizer.speak(utterance)
        }
    }

    func cut() {
        if let now { end(ObjectIdentifier(now.utterance), false) }
    }

    private func end(_ id: ObjectIdentifier, _ said: Bool) {
        guard let ending = now, ObjectIdentifier(ending.utterance) == id else { return }
        now = nil
        if !said { synthesizer.stopSpeaking(at: .immediate) }
        ending.done.resume(returning: said)
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in self.end(id, true) }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in self.end(id, false) }
    }
}
#endif
