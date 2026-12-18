#if SENSORS_ENABLED
import AVFoundation

/// How loud this phone's own voice is, every 20 ms, for the face: each sentence is made a second time, without sound, and
/// its loudness goes to the page while the real one plays. For when the microphone does not hear the phone itself.
@MainActor final class SpokenLevels {
    nonisolated static let stepMs = 20

    /// Filled on the synthesizer's thread, read on the main one.
    private final class Track: @unchecked Sendable {
        private let lock = NSLock()
        private var levels: [Float] = []
        private var sum: Float = 0
        private var count = 0

        func add(_ buffer: AVAudioPCMBuffer) {
            let n = Int(buffer.frameLength), step = max(1, Int(buffer.format.sampleRate) * SpokenLevels.stepMs / 1000)
            let floats = buffer.floatChannelData?[0], shorts = buffer.int16ChannelData?[0]
            guard n > 0, floats != nil || shorts != nil else { return }
            lock.lock()
            defer { lock.unlock() }
            let stride = buffer.stride
            for i in 0..<n {
                sum += floats.map { abs($0[i * stride]) } ?? abs(Float(shorts![i * stride])) / 32768
                count += 1
                if count == step {
                    levels.append(sum / Float(step))
                    sum = 0
                    count = 0
                }
            }
        }

        func slice(_ from: Int, _ to: Int) -> [Float] {
            lock.lock()
            defer { lock.unlock() }
            return from < min(to, levels.count) ? Array(levels[from..<min(to, levels.count)]) : []
        }
    }

    private let silent = AVSpeechSynthesizer()
    private var tracks: [ObjectIdentifier: Track] = [:]
    private var playing: Task<Void, Never>?

    func prepare(_ utterance: AVSpeechUtterance, id: ObjectIdentifier) {
        let copy = AVSpeechUtterance(string: utterance.speechString)
        copy.voice = utterance.voice
        copy.pitchMultiplier = utterance.pitchMultiplier
        copy.rate = utterance.rate
        let track = Track()
        tracks[id] = track
        // Called on a thread of the synthesizer's.
        silent.write(copy) { @Sendable buffer in
            if let pcm = buffer as? AVAudioPCMBuffer { track.add(pcm) }
        }
    }

    func began(_ id: ObjectIdentifier) {
        guard let track = tracks[id] else { return }
        let start = ContinuousClock.now
        playing?.cancel()
        playing = Task {
            var sent = 0
            while !Task.isCancelled {
                // 40 ms ahead, so the page never runs dry between two calls; what came too late is left out.
                let gone = (ContinuousClock.now - start) / .milliseconds(Self.stepMs)
                let now = Int(gone), levels = track.slice(max(sent, now), now + 4)
                if !levels.isEmpty {
                    sent = max(sent, now) + levels.count
                    StageLevels.send(levels, Self.stepMs)
                }
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    func ended(_ id: ObjectIdentifier) {
        guard tracks.removeValue(forKey: id) != nil else { return }
        playing?.cancel()
        playing = nil
    }

    func stop() {
        silent.stopSpeaking(at: .immediate)
        tracks = [:]
        playing?.cancel()
        playing = nil
    }
}
#endif
