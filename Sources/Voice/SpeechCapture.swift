import AVFoundation
import Speech

/// Microphone -> on-device speech recognition. Never uses server recognition:
/// every request sets `requiresOnDeviceRecognition`, and a recognizer is only
/// handed out if it reports `supportsOnDeviceRecognition`.
///
/// Deliberately not actor-isolated: the audio tap runs on a realtime audio thread
/// and the recognition handler on the recognizer's queue. Callers hop to their own actor.
final class SpeechCapture {
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    /// First recognizer that can run fully on device: the language chosen in Settings, then the user's language order.
    /// `chosen: false` leaves the choice out (Voice Remote: its commands are English).
    static func onDeviceRecognizer(chosen: Bool = true) -> SFSpeechRecognizer? {
        var identifiers = [chosen ? UserDefaults.standard.string(forKey: ListeningLanguage.key) : nil].compactMap { $0 }
        identifiers.append(Locale.current.identifier)
        identifiers += Locale.preferredLanguages
        var seen = Set<String>()
        for id in identifiers where seen.insert(id).inserted {
            if let r = SFSpeechRecognizer(locale: Locale(identifier: id)), r.supportsOnDeviceRecognition {
                return r
            }
        }
        return nil
    }

    /// Asks for speech recognition and microphone permission. Returns nil when both are granted,
    /// otherwise a message for the user.
    static func requestPermissions() async -> String? {
        let speech = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        guard speech == .authorized else {
            return "Voice input needs Speech Recognition permission (Settings > TensorFold)."
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            return "Voice input needs Microphone permission (Settings > TensorFold)."
        }
        return nil
    }

    /// Starts capturing. `onUpdate` gets the transcript so far and whether it is final;
    /// `onEnd` is called if recognition stops on its own (error or end of audio).
    /// The audio session must already be active with a recording category.
    func start(
        recognizer: SFSpeechRecognizer,
        onUpdate: @escaping @Sendable (String, Bool) -> Void,
        onEnd: @escaping @Sendable (Error?) -> Void
    ) throws {
        stop()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "TensorFoldVoice", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "No microphone input is available."])
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }

        self.engine = engine
        self.request = request
        self.task = recognizer.recognitionTask(with: request) { result, error in
            if let result {
                onUpdate(result.bestTranscription.formattedString, result.isFinal)
            }
            if error != nil || result?.isFinal == true {
                onEnd(error)
            }
        }
    }

    /// Stops the microphone and the recognition task. Safe to call repeatedly.
    func stop() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        request?.endAudio()
        task?.cancel()
        engine = nil
        request = nil
        task = nil
    }
}
