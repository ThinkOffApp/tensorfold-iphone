// Hidden in TestFlight builds: compiled only when the SENSORS_ENABLED build setting is YES (see project.yml).
#if os(iOS) && SENSORS_ENABLED
import AVFoundation
import os
import SwiftUI

extension Notification.Name {
    /// Hand sonar's estimate for open Canvas pages (userInfo: x, y, range, present), about 25 a second while it runs.
    static let localFrontierHand = Notification.Name("localfrontier.hand")
}

/// Hand sonar's audio: the speaker plays the chirp train, the built-in microphones record it back, and each chirp
/// period of the recording goes to HandSonarProcessor (Sources/Sensors/Core/HandSonarCore.swift). Nothing is recorded
/// to storage; the samples live only until their frame has been processed.
final class HandSonarAudio {
    struct Settings {
        var level: Float = 0.5
        var detectionRatio = 6.0
        var lateralFrom = HandSonarConfig.Lateral.delay
        var flip = false
    }

    /// What the microphone gate found: the stereo-pattern selection, and what the session actually gives.
    struct Route {
        var channels = 0
        var stereoSelected = false
        var lines: [String] = []
    }

    var onEstimate: ((HandSonarEstimate) -> Void)?
    var onRoute: ((Route) -> Void)?
    var onStopped: ((String) -> Void)?

    private static let log = Logger(subsystem: "app.localfrontier.ios", category: "HandSonar")
    private var engine: AVAudioEngine?
    private var source: AVAudioSourceNode?
    private var table: UnsafeMutablePointer<Float>?
    private let queue = DispatchQueue(label: "localfrontier.handsonar")
    private var processor: HandSonarProcessor?
    private var pending: [[Float]] = []
    private var nextSampleTime: AVAudioFramePosition?
    private var frameCount = 0
    private var glitches = 0
    private var observers: [NSObjectProtocol] = []
    private(set) var running = false

    var level: Float = 0.5 { didSet { engine?.mainMixerNode.outputVolume = level } }

    func update(_ settings: Settings) {
        level = settings.level
        queue.async { [weak self] in
            guard let p = self?.processor else { return }
            p.config.detectionRatio = settings.detectionRatio
            p.config.lateralFrom = settings.lateralFrom
            p.config.flipLateral = settings.flip
        }
    }

    func recalibrate() {
        queue.async { [weak self] in self?.processor?.recalibrate() }
    }

    private var lastSettings = Settings()
    private var startedAt = Date.distantPast
    private var autoRestarts = 0

    func start(_ settings: Settings) throws {
        autoRestarts = 0
        try begin(settings)
    }

    private func begin(_ settings: Settings) throws {
        stop()
        lastSettings = settings
        startedAt = Date()
        let session = AVAudioSession.sharedInstance()
        // Measurement mode: no voice processing, no automatic gain, no echo cancellation (which would remove the very
        // echo we listen for). defaultToSpeaker: the loudspeaker, not the earpiece.
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
        try? session.setPreferredSampleRate(48_000)
        try? session.setPreferredIOBufferDuration(0.005)
        try session.setActive(true)
        sessionActive = true
        do {
            let route = selectMicrophones(session)
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let inFormat = input.outputFormat(forBus: 0)
            let rate = inFormat.sampleRate
            guard rate > 0, inFormat.channelCount > 0 else { throw SonarError("No microphone input (format \(inFormat)).") }
            let outRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
            var lines = route.lines
            lines.append("engine input: \(inFormat.channelCount) ch at \(Int(rate)) Hz; output \(Int(outRate)) Hz")
            if abs(outRate - rate) > 1 {
                // The chirp schedule must run on the microphone's clock; a resampled speaker drifts against it.
                throw SonarError("Speaker runs at \(Int(outRate)) Hz and microphone at \(Int(rate)) Hz; hand sonar needs one rate.")
            }
            let channels = min(Int(inFormat.channelCount), 2)
            var config = HandSonarConfig(sampleRate: rate)
            config.detectionRatio = settings.detectionRatio
            config.lateralFrom = settings.lateralFrom
            config.flipLateral = settings.flip
            lines.append(String(format: "chirp %.1f-%.1f kHz, %.0f ms every %.0f ms",
                                config.startHz / 1000, config.endHz / 1000, config.chirpSeconds * 1000, config.periodSeconds * 1000))

            // The speaker side: one chirp period, played back to back, read straight from a fixed table on the
            // real-time thread (no allocation, no locks).
            let period = HandSonarChirp.period(config, amplitude: 0.9)
            let table = UnsafeMutablePointer<Float>.allocate(capacity: period.count)
            table.initialize(from: period, count: period.count)
            self.table = table
            let length = period.count
            let cursor = UnsafeMutablePointer<Int>.allocate(capacity: 1)
            cursor.initialize(to: 0)
            let outFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            let source = AVAudioSourceNode(format: outFormat) { _, _, frames, list -> OSStatus in
                let buffers = UnsafeMutableAudioBufferListPointer(list)
                let start = cursor.pointee
                for buffer in buffers {
                    guard let out = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    var k = start
                    for i in 0..<Int(frames) {
                        out[i] = table[k]
                        k += 1
                        if k == length { k = 0 }
                    }
                }
                cursor.pointee = (start + Int(frames)) % length
                return noErr
            }
            // The cursor lives as long as the node; freed with it in stop().
            sourceCursor = cursor
            engine.attach(source)
            engine.connect(source, to: engine.mainMixerNode, format: outFormat)
            engine.mainMixerNode.outputVolume = settings.level
            level = settings.level

            let processor = HandSonarProcessor(config: config, channels: channels)
            queue.sync {
                self.processor = processor
                self.pending = Array(repeating: [], count: channels)
                self.nextSampleTime = nil
                self.frameCount = 0
                self.glitches = 0
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, when in
                guard let self, let data = buffer.floatChannelData, Int(buffer.format.channelCount) >= channels else { return }
                let n = Int(buffer.frameLength)
                // Copy out of the borrowed buffer before leaving the callback.
                let copied = (0..<channels).map { Array(UnsafeBufferPointer(start: data[$0], count: n)) }
                let time: AVAudioFramePosition? = when.isSampleTimeValid ? when.sampleTime : nil
                self.queue.async { self.consume(copied, at: time) }
            }
            self.engine = engine
            self.source = source
            try? session.overrideOutputAudioPort(.speaker)
            engine.prepare()
            try engine.start()
            running = true
            lines.append("output: " + session.currentRoute.outputs.map { "\($0.portName) (\($0.portType.rawValue))" }.joined(separator: ", "))
            for line in lines { Self.log.info("\(line, privacy: .public)") }
            var shown = route
            shown.lines = lines
            shown.channels = channels
            onRoute?(shown)
            watch(session)
        } catch {
            stop()
            throw error
        }
    }

    private var sourceCursor: UnsafeMutablePointer<Int>?
    private var sessionActive = false

    func stop() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            if let source { engine.detach(source) }
        }
        engine = nil
        source = nil
        queue.sync { processor = nil; pending = [] }
        table?.deallocate(); table = nil
        sourceCursor?.deallocate(); sourceCursor = nil
        running = false
        if sessionActive { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        sessionActive = false
    }

    /// The first gate (codexmb): ask the built-in microphone for its data sources and their polar patterns, pick the
    /// stereo pattern when one is offered (front-facing first: the hand is in front of the screen), and log what the
    /// session then actually gives. Two channels from a stereo pattern are a beamformed pair, not proof of two raw
    /// microphones; the processor separately checks that the two channels are not copies of one signal.
    private func selectMicrophones(_ session: AVAudioSession) -> Route {
        var route = Route()
        guard let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else {
            route.lines.append("no built-in microphone in availableInputs: \(session.availableInputs?.map(\.portName) ?? [])")
            return route
        }
        do { try session.setPreferredInput(mic) } catch { route.lines.append("setPreferredInput failed: \(error.localizedDescription)") }
        let sources = mic.dataSources ?? []
        route.lines.append("built-in mic data sources: " + (sources.isEmpty ? "none" : sources.map { source in
            let patterns = (source.supportedPolarPatterns ?? []).map(\.rawValue).joined(separator: "/")
            return "\(source.dataSourceName) [\(source.orientation?.rawValue ?? "?")] {\(patterns)}"
        }.joined(separator: "; ")))
        let stereo = sources.filter { $0.supportedPolarPatterns?.contains(.stereo) == true }
        if let pick = stereo.first(where: { $0.orientation == .front }) ?? stereo.first {
            do {
                try pick.setPreferredPolarPattern(.stereo)
                try mic.setPreferredDataSource(pick)
                try session.setPreferredInputOrientation(.portrait)
                route.stereoSelected = true
                route.lines.append("asked for stereo pattern on \(pick.dataSourceName), input orientation portrait")
            } catch {
                route.lines.append("stereo pattern on \(pick.dataSourceName) refused: \(error.localizedDescription)")
            }
        } else {
            route.lines.append("no data source offers the stereo polar pattern")
        }
        if session.maximumInputNumberOfChannels >= 2 {
            do { try session.setPreferredInputNumberOfChannels(2) }
            catch { route.lines.append("2 input channels refused: \(error.localizedDescription)") }
        }
        let selected = session.currentRoute.inputs.first
        route.lines.append("got: inputNumberOfChannels \(session.inputNumberOfChannels) (max \(session.maximumInputNumberOfChannels)), "
            + "data source \(selected?.selectedDataSource?.dataSourceName ?? "none"), "
            + "pattern \(selected?.selectedDataSource?.selectedPolarPattern?.rawValue ?? "none"), "
            + "orientation \(session.inputOrientation.rawValue), \(Int(session.sampleRate)) Hz, "
            + String(format: "IO buffer %.1f ms", session.ioBufferDuration * 1000))
        route.channels = session.inputNumberOfChannels
        return route
    }

    private func watch(_ session: AVAudioSession) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] _ in
            self?.halt("Hand sonar stopped by an audio interruption.")
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            // Our own setup changes the route too (category, data source); only a new or lost device stops the sonar.
            guard reason == .newDeviceAvailable || reason == .oldDeviceUnavailable else { return }
            self?.halt("Hand sonar stopped: the audio route changed (headphones or Bluetooth?). It needs the phone's own speaker and microphones.")
        })
        if let engine {
            observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                guard let self, self.running else { return }
                // Switching to the stereo data source can reconfigure the hardware just after the engine started:
                // build the engine again on the new format (twice at most), instead of stopping.
                if Date().timeIntervalSince(self.startedAt) < 3, self.autoRestarts < 2 {
                    self.autoRestarts += 1
                    do { try self.begin(self.lastSettings); return }
                    catch { self.stop(); self.onStopped?("Hand sonar stopped: \(error.localizedDescription)"); return }
                }
                self.halt("Hand sonar stopped: the audio hardware was reconfigured. Start it again.")
            })
        }
    }

    private func halt(_ why: String) {
        guard running else { return }
        stop()
        onStopped?(why)
    }

    /// On the processing queue: line the samples up on the chirp schedule and process each full period.
    private func consume(_ chunk: [[Float]], at time: AVAudioFramePosition?) {
        guard let processor, pending.count == chunk.count else { return }
        let p = processor.config.periodSamples
        let n = chunk.first?.count ?? 0
        if let time, let expected = nextSampleTime, time != expected {
            let gap = time - expected
            if gap > 0 && gap < AVAudioFramePosition(processor.config.sampleRate) {
                // Lost input: fill the hole so the following frames stay on the chirp schedule.
                for ch in pending.indices { pending[ch].append(contentsOf: repeatElement(0, count: Int(gap))) }
            } else {
                for ch in pending.indices { pending[ch].removeAll() }
                processor.recalibrate()
            }
            glitches += 1
        }
        if let time { nextSampleTime = time + AVAudioFramePosition(n) }
        for ch in pending.indices { pending[ch].append(contentsOf: chunk[ch]) }
        while let first = pending.first, first.count >= p {
            let frame = pending.map { Array($0[0..<p]) }
            for ch in pending.indices { pending[ch].removeFirst(p) }
            var estimate = processor.process(frame)
            estimate.audioGaps = glitches
            frameCount += 1
            if frameCount % 2 == 0 { onEstimate?(estimate) }
        }
    }
}

struct SonarError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
final class HandSonarModel: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var estimate = HandSonarEstimate()
    @Published private(set) var status = "Off. Start it, keep hands away for 3 s while it calibrates, then move a hand 10-60 cm in front of the screen."
    @Published private(set) var route = HandSonarAudio.Route()
    @Published var level = 0.5 { didSet { push() } }
    @Published var sensitivity = 6.0 { didSet { push() } }
    @Published var lateralFrom = HandSonarConfig.Lateral.delay { didSet { push() } }
    @Published var flip = false { didSet { push() } }
    @Published var sendToCanvas = true
    /// Called before the sonar takes the microphone (PhoneSensors stops sound listening).
    var willStart: (() -> Void)?
    private let audio = HandSonarAudio()
    private var generation = 0

    init() {
        audio.onEstimate = { [weak self] estimate in
            Task { @MainActor in self?.show(estimate) }
        }
        audio.onRoute = { [weak self] route in
            Task { @MainActor in self?.route = route }
        }
        audio.onStopped = { [weak self] why in
            Task { @MainActor in self?.stopped(why) }
        }
    }

    private var settings: HandSonarAudio.Settings {
        .init(level: Float(level), detectionRatio: sensitivity, lateralFrom: lateralFrom, flip: flip)
    }

    private func push() { if running { audio.update(settings) } }

    /// "2 mics", "1 mic" or what is still unknown, from what the session gave and what the signals look like.
    var microphones: String {
        let ch = estimate.channels
        if !running && route.channels == 0 { return "not started" }
        if ch < 2 { return "1 mic (range only, no left/right)" }
        if case .tracking = estimate.phase {
            return estimate.independentChannels ? "2 mics (stereo pattern, beamformed pair)" : "1 mic (2 channels carry the same signal)"
        }
        return "2 channels (checking they differ)"
    }

    func start() async {
        guard !running else { return }
        generation += 1
        let mine = generation
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard mine == generation else { return }
        guard allowed else { status = "Hand sonar needs microphone permission (Settings > LocalFrontier > Microphone)."; return }
        willStart?()
        do {
            try audio.start(settings)
            running = true
            estimate = HandSonarEstimate()
            status = "Playing chirps (18-21.5 kHz) and listening. Nothing is recorded or kept."
        } catch {
            status = "Cannot start hand sonar: \(error.localizedDescription)"
        }
    }

    func stop() {
        generation += 1
        guard running else { return }
        audio.stop()
        stopped("Hand sonar is off. The microphone and speaker are released.")
    }

    func recalibrate() {
        guard running else { return }
        audio.recalibrate()
        estimate = HandSonarEstimate()
    }

    private func stopped(_ why: String) {
        running = false
        status = why
        estimate.present = false
        estimate.detected = false
        if sendToCanvas { post(estimate) }
    }

    private func show(_ value: HandSonarEstimate) {
        guard running else { return }
        estimate = value
        if case .tracking = value.phase, !value.chirpHeard {
            status = "The microphones do not hear the chirp. Turn the volume up, take off any case covering the speaker, and press Recalibrate."
        } else if case .tracking = value.phase, status.hasPrefix("The microphones") {
            status = "Playing chirps (18-21.5 kHz) and listening. Nothing is recorded or kept."
        }
        if sendToCanvas { post(value) }
    }

    private func post(_ value: HandSonarEstimate) {
        NotificationCenter.default.post(name: .localFrontierHand, object: nil, userInfo: [
            "x": value.x, "y": value.y, "range": value.rangeCm ?? -1, "present": value.present,
        ])
    }
}
#endif
