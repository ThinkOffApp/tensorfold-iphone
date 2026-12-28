import AVFoundation
import QuartzCore
import UIKit
#if canImport(MLX)
import MLX
#endif

/// Caramel 2 (Cloudy, Apache 2.0) as LocalFrontier's voice: English, on the phone's own graphics chip, heard while it is
/// still being made. The model's files are in Documents/caramel-2; without them, or without the MLX package in the
/// build, nothing here runs and the system voice speaks.
@MainActor final class CaramelVoice {
    nonisolated static let prefix = "caramel"
    /// What the Voice menu offers: the face's own voice, or one of the two always.
    static let choices: [(id: String, title: String)] = [
        ("caramel", "Caramel (matches the face)"), ("caramel-female", "Caramel Lobster"), ("caramel-male", "Caramel HAL"),
    ]
    /// Sound quality: how many steps each piece of sound is refined. Alone on the iPhone Duo they make speech 3.8, 2.9 and
    /// 2.0 times as fast as it plays (17 Dec 2026).
    enum Quality: Int, CaseIterable {
        case fast = 7, better = 10, best = 16
        var title: String { self == .fast ? "Fast" : self == .better ? "Better" : "Best" }
        static let key = "tf.voice.quality"
        static var saved: Quality { Quality(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .best }
    }
    nonisolated static let folder = URL.documentsDirectory.appendingPathComponent("caramel-2")
    static var installed: Bool {
        #if canImport(MLX)
        return ["model", "vocoder", "voices"].allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0 + ".safetensors").path)
        }
        #else
        return false
        #endif
    }

    /// Silent test runs.
    nonisolated static let muted = ProcessInfo.processInfo.environment["TF_VOICE_MUTE"] != nil

    private(set) var ready = false
    private(set) var loading = false
    private var failed = false
    /// Whether it still has to load, and when it may (the app was behind another one).
    private(set) var turn = ModelRest.VoiceLoad()
    /// A load was stopped because the app was left.
    var onStopped: (() -> Void)?
    /// The voice is heard (id of the sentence), and its last sound has been played.
    var onStart: ((Int) -> Void)?
    var onEnd: ((Int) -> Void)?
    var onReady: (() -> Void)?

    /// What the model's thread asks between two tokens: the voice has words to say and less than 1.5 s of sound ready.
    private final class Supply: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting = 0, until = 0.0
        func change(_ work: (inout Int, inout Double) -> Void) { lock.lock(); work(&waiting, &until); lock.unlock() }
        var short: Bool { lock.lock(); defer { lock.unlock() }; return waiting > 0 && until - CACurrentMediaTime() < 1.5 }
    }
    private nonisolated static let supply = Supply()
    nonisolated static var runningShort: Bool { supply.short }

    /// Whether the app is behind another one, for the load, which runs on its own thread. The voice remote keeps the app
    /// running there; builds without it never count as behind.
    final class Front: @unchecked Sendable {
        private let lock = NSLock()
        private var away = false, count = 0
        var behind: Bool { lock.lock(); defer { lock.unlock() }; return away }
        /// How often the app was left.
        var leaves: Int { lock.lock(); defer { lock.unlock() }; return count }
        #if VOICE_REMOTE
        private func set(_ on: Bool) { lock.lock(); away = on; if on { count += 1 }; lock.unlock() }
        init() {
            let center = NotificationCenter.default
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in self?.set(true) }
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in self?.set(false) }
        }
        #endif
    }
    let front = Front()

    #if canImport(MLX)
    /// The engine is only touched on `queue`; `epoch` tells a running sentence that it was stopped.
    private final class Shared: @unchecked Sendable {
        let queue = DispatchQueue(label: "caramel", qos: .userInteractive)
        var engine: CaramelEngine?
        private let lock = NSLock()
        private var value = 0
        var epoch: Int { lock.lock(); defer { lock.unlock() }; return value }
        func next() { lock.lock(); value += 1; lines = []; lock.unlock() }

        struct Line { let id: Int, text: String, male: Bool, tone: String, levels: Bool, steps: Int }
        private var lines: [Line] = []
        func add(_ line: Line) { lock.lock(); lines.append(line); lock.unlock() }
        /// The next line, with up to two more that already wait for the same voice. Spoken in one go: a stray syllable
        /// comes where the model starts, and with three sentences to a start there were half as many (10 of 216
        /// against 20).
        func take(_ epoch: Int) -> [Line] {
            lock.lock(); defer { lock.unlock() }
            guard epoch == value, let a = lines.first else { return [] }
            var n = 1, length = a.text.count
            while n < min(3, lines.count) {
                let b = lines[n]
                guard b.male == a.male, b.tone == a.tone, b.levels == a.levels, b.steps == a.steps, length + b.text.count <= 300 else { break }
                length += b.text.count
                n += 1
            }
            defer { lines.removeFirst(n) }
            return Array(lines.prefix(n))
        }
    }
    private let shared = Shared()
    private let output = AVAudioEngine(), node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    private var playEnd = 0.0       // when everything handed to the player has been heard (CACurrentMediaTime)
    private var fresh = true        // nothing played since the last stop or rest
    /// For the log: how long speech paused inside an answer because the next sound was not ready.
    private(set) var gaps = 0.0
    /// The last sentence at Best was made too slowly (a hot phone): Better until the phone has cooled.
    private var tooHotForBest = false

    init() {
        output.attach(node)
        output.connect(node, to: output.mainMixerNode, format: format)
        if Self.muted { output.mainMixerNode.outputVolume = 0 }
    }

    /// Loads the model once, after the chat model, when there is room for both. Never behind another app: see
    /// ModelRest.VoiceLoad.
    func load() {
        guard !ready, !loading, !failed, Self.installed else { return }
        let again = turn.stopped
        guard turn.mayStart(inFront: !front.behind) else { return }
        let free = Int(EngineMemory.availableBytes() >> 20)
        guard EngineMemory.voiceFits() else {
            EventLog.add("caramel: not loaded, \(free) MB free")
            if ChatSession.voiceTest { print("TF caramel: not loaded, \(free) MB free") }
            return
        }
        loading = true
        EngineMemory.voiceLoading = true
        let shared = shared, front = front, leaves = front.leaves
        shared.queue.async {
            let t = CACurrentMediaTime()
            var made: CaramelEngine?, problem = ""
            // An error a stopped load left behind would be reported to this one.
            if again { withErrorHandler({ _ in }) { Stream.gpu.synchronize() } }
            do {
                // The chip refused in the middle is an error here; without withError it ends the app.
                made = try withError { error in
                    let e = try CaramelEngine(Self.folder, vocoderType: .float16) { front.behind || error.firstError != nil }
                    e.speak("Hi there, nice to meet you.", tone: "happy") { _ in true }      // builds the shaders, unheard
                    if front.behind { throw CaramelHalted() }
                    return e
                }
            } catch { problem = error.localizedDescription }
            if made == nil { Memory.clearCache() }
            shared.engine = made
            let seconds = CACurrentMediaTime() - t, ok = made != nil
            DispatchQueue.main.async {
                self.loading = false
                self.ready = ok
                EngineMemory.voiceLoaded = ok
                EngineMemory.voiceLoading = false
                let left = front.leaves != leaves
                self.failed = self.turn.ended(ok: ok, appWasLeft: left)
                let line = ok ? String(format: "caramel: ready in %.1f s, %d MB free before, %d after", seconds, free,
                                       Int(EngineMemory.availableBytes() >> 20))
                    : left ? "caramel: load stopped, the app was left" : "caramel: did not load: \(problem)"
                EventLog.add(line)
                if ChatSession.voiceTest { print("TF " + line) }
                if ok { self.onReady?() } else if left { self.onStopped?() }
            }
        }
    }

    /// Gives the voice's memory back to the chat model; `load` brings it again when there is room.
    func unload(_ done: @escaping @MainActor () -> Void) {
        stop()
        ready = false
        let shared = shared
        shared.queue.async {
            shared.engine = nil
            Memory.clearCache()
            DispatchQueue.main.async {
                EngineMemory.voiceLoaded = false
                EventLog.add("caramel: let go, \(Int(EngineMemory.availableBytes() >> 20)) MB free after")
                if ChatSession.voiceTest { print("TF caramel: let go, \(Int(EngineMemory.availableBytes() >> 20)) MB free after") }
                done()
            }
        }
    }

    /// Starts the sound output ahead of the first sentence. The audio session must be active.
    func warm() {
        guard ready else { return }
        if !output.isRunning {
            output.prepare()
            do { try output.start() } catch { EventLog.add("caramel: output did not start: \(error.localizedDescription)"); return }
        }
        if !node.isPlaying { node.play() }
    }

    /// `levels`: the face's mouth follows this voice's loudness (off when the microphone already measures it).
    func say(_ id: Int, _ text: String, male: Bool, tone: String, levels: Bool) {
        let shared = shared, epoch = shared.epoch, asked = CACurrentMediaTime()
        let words = SpokenBrackets.words(SpokenNumbers.words(text))
        if tooHotForBest, ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue { tooHotForBest = false }
        let quality = Quality.saved == .best && tooHotForBest ? .better : Quality.saved
        Self.supply.change { n, _ in n += 1 }
        shared.add(.init(id: id, text: words, male: male, tone: tone, levels: levels, steps: quality.rawValue))
        shared.queue.async {
            guard epoch == shared.epoch, let engine = shared.engine else { return }
            let lines = shared.take(epoch)
            guard let line = lines.first else { return }        // spoken already, together with an earlier one
            let ids = lines.map(\.id), quality = Quality(rawValue: line.steps) ?? .best
            let text = lines.map { l in ".!?:;,".contains(l.text.last ?? ".") ? l.text : l.text + "." }.joined(separator: " ")
            var first = true
            let s = engine.speak(lines.count == 1 ? line.text : text, voice: CaramelEngine.voices[line.male ? 1 : 0],
                                 tone: line.tone, steps: line.steps) { wav in
                let begins = first
                first = false
                DispatchQueue.main.async {
                    guard epoch == shared.epoch else { return }
                    self.play(wav, ids: ids, begins: begins, asked: asked, levels: line.levels, epoch: epoch)
                }
                return epoch == shared.epoch
            }
            let note = String(format: "caramel: %@ \(quality.title)\(s.finished ? "" : ", did not end by itself"), %.1f s of speech for \(text.split(separator: " ").count) words in %.2f s (%.1fx), first sound %.2f s, waited %.2f s",
                              ids.map(String.init).joined(separator: "+"), s.audio, s.total, s.speed, s.firstSound,
                              max(0, CACurrentMediaTime() - asked - s.total))
            DispatchQueue.main.async {
                EventLog.add(note)
                if ChatSession.voiceTest { print("TF " + note) }
                guard epoch == shared.epoch else { return }
                if quality == .best, s.audio > 2, s.speed < 1.15 { self.tooHotForBest = true }
                Self.supply.change { n, _ in n = max(0, n - ids.count) }
                self.after(self.playEnd, epoch) { for id in ids { self.onEnd?(id) } }
            }
        }
    }

    private func play(_ wav: [Float], ids: [Int], begins: Bool, asked: Double, levels: Bool, epoch: Int) {
        guard !wav.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(wav.count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        wav.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: wav.count) }
        warm()
        guard output.isRunning else { return }
        let now = CACurrentMediaTime() + AVAudioSession.sharedInstance().outputLatency
        if playEnd < now {
            // Silence counts as a gap only while a sentence was waiting for this voice, not while the model wrote.
            if !fresh { gaps += now - max(playEnd, begins ? min(asked, now) : playEnd) }
            playEnd = now
        }
        let starts = playEnd, seconds = Double(wav.count) / 48000
        if ChatSession.voiceTest, fresh {
            node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
                print(String(format: "TF caramel: first sound really heard %.2f s after its sentence was queued",
                             CACurrentMediaTime() - seconds - asked))
            }
        } else {
            node.scheduleBuffer(buffer)
        }
        fresh = false
        playEnd += seconds
        Self.supply.change { _, until in until = self.playEnd }
        if begins { after(starts, epoch) { for id in ids { self.onStart?(id) } } }
        // The face's mouth: this piece's loudness, every 20 ms, when the piece is heard.
        guard levels else { return }
        let step = 960
        let heard = stride(from: 0, to: wav.count, by: step).map { i -> Float in
            let part = wav[i..<min(i + step, wav.count)]
            return part.reduce(0) { $0 + abs($1) } / Float(part.count)
        }
        after(starts, epoch) { StageLevels.send(heard, 20) }
    }

    private func after(_ time: Double, _ epoch: Int, _ work: @escaping @MainActor () -> Void) {
        let wait = max(0, time - CACurrentMediaTime())
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [shared] in
            MainActor.assumeIsolated { if epoch == shared.epoch { work() } }
        }
    }

    /// Silence at once; what was still being made is dropped within a third of a second.
    func stop() {
        shared.next()
        Self.supply.change { n, until in n = 0; until = 0 }
        node.stop()
        playEnd = 0
        fresh = true
        gaps = 0
    }

    /// Nothing more to say: lets go of the sound output, so the audio session can be given back.
    func rest() {
        if node.isPlaying { node.stop() }
        if output.isRunning { output.stop() }
        playEnd = 0
        fresh = true
        gaps = 0
    }
    #else
    var gaps: Double { 0 }
    func load() {}
    func unload(_ done: @escaping @MainActor () -> Void) { done() }
    func warm() {}
    func say(_ id: Int, _ text: String, male: Bool, tone: String, levels: Bool) {}
    func stop() {}
    func rest() {}
    #endif
}
