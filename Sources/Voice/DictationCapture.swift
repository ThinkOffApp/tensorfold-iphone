import AVFoundation
import Speech

/// Microphone -> Apple's dictation on this iPhone, for languages `SFSpeechRecognizer` cannot do on device (Finnish).
/// Nothing is sent to a server: `DictationTranscriber` has no server mode. Same callbacks as `SpeechCapture`.
final class DictationCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var feed: AsyncStream<AnalyzerInput>.Continuation?
    private var reading: Task<Void, Never>?

    static func transcriber(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(locale: locale, preset: .progressiveShortDictation)
    }

    /// The audio session must already be active with a recording category. Returns when the microphone is open.
    func start(
        locale: Locale,
        onUpdate: @escaping @Sendable (String, Bool) -> Void,
        onEnd: @escaping @Sendable (Error?) -> Void
    ) async throws {
        stop()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let natural = input.outputFormat(forBus: 0)
        guard natural.sampleRate > 0, natural.channelCount > 0 else { throw Self.problem("No microphone input is available.") }
        let push = try await open(locale: locale, natural: natural, onUpdate: onUpdate, onEnd: onEnd)
        // A headset plugged in meanwhile changes the format, and a tap in the old one ends the app.
        let live = input.outputFormat(forBus: 0)
        guard live.sampleRate == natural.sampleRate, live.channelCount == natural.channelCount else {
            throw Self.problem("The microphone changed. Tap it again.")
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: natural) { buffer, _ in push(buffer) }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            stop()
            throw error
        }
        lock.withLock { self.engine = engine }
    }

    /// The recognizer without the microphone: what it returns takes the sound (a test on a Mac feeds it a file).
    func open(
        locale: Locale, natural: AVAudioFormat,
        onUpdate: @escaping @Sendable (String, Bool) -> Void,
        onEnd: @escaping @Sendable (Error?) -> Void
    ) async throws -> (AVAudioPCMBuffer) -> Void {
        let transcriber = Self.transcriber(locale)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: natural),
              let converter = AVAudioConverter(from: natural, to: format) else {
            throw Self.problem("This language is not ready on this device.")
        }
        converter.primeMethod = .none
        // A microphone with several unnamed channels would come out silent: take its first one.
        if converter.channelMap.allSatisfy({ $0.intValue < 0 }) { converter.channelMap = [0] }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (sound, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        try await analyzer.start(inputSequence: sound)
        let reading = Task {
            var heard = HeardText()
            do {
                for try await r in transcriber.results {
                    onUpdate(heard.add(String(r.text.characters), final: r.isFinal), false)
                }
                onEnd(nil)
            } catch {
                onEnd(error)
            }
        }
        lock.withLock {
            self.analyzer = analyzer
            self.feed = feed
            self.reading = reading
        }
        return { buffer in
            let room = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / natural.sampleRate) + 32
            guard buffer.frameLength > 0, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
            var given = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true
                status.pointee = .haveData
                return buffer
            }
            if error == nil, out.frameLength > 0 { feed.yield(AnalyzerInput(buffer: out)) }
        }
    }

    /// Stops the microphone and the recognizer. Safe to call repeatedly.
    func stop() {
        let (engine, analyzer, feed, reading) = lock.withLock {
            defer { self.engine = nil; self.analyzer = nil; self.feed = nil; self.reading = nil }
            return (self.engine, self.analyzer, self.feed, self.reading)
        }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        feed?.finish()
        reading?.cancel()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
    }

    private static func problem(_ text: String) -> NSError {
        NSError(domain: "TensorFoldVoice", code: 2, userInfo: [NSLocalizedDescriptionKey: text])
    }
}
