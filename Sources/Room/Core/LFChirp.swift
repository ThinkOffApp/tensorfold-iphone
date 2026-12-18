// LF-CHIRP v1: the audible chirps two phones on one table use to say who speaks and when, with no network at all.
// This is a wire format shared with the Android app: the numbers below are the spec, not tuning knobs.
// The app compiles this file only with SENSORS_ENABLED=YES (project.yml); `swift test` on a Mac always builds it.
#if SWIFT_PACKAGE || SENSORS_ENABLED
import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

/// LF-CHIRP v1.
///  - 48 kHz mono float. Each tone is a pure sine with a 10 ms raised-cosine fade in and out, peak amplitude 0.5.
///  - Frame: preamble 4200 Hz for 100 ms, 20 ms silence, then 4 symbols of 80 ms tone + 20 ms silence: 520 ms.
///  - Symbol i (0...7) is 1500 + 300 i Hz.
///  - Payload: 12 bits as 4 symbols of 3 bits, most significant first. Bits 11-6 device id (1-63), bits 5-4 event
///    (0 START, 1 DONE, 2 HELLO), bits 3-0 checksum (id + 3 event + 5) mod 16.
enum LFChirp {
    static let sampleRate = 48_000.0
    static let preambleHz = 4_200.0
    static let preambleSeconds = 0.100
    static let preambleGapSeconds = 0.020
    static let symbolToneSeconds = 0.080
    static let symbolGapSeconds = 0.020
    static let fadeSeconds = 0.010
    static let amplitude = 0.5
    static let symbolCount = 4
    /// 0.52 s.
    static let frameSeconds = preambleSeconds + preambleGapSeconds + Double(symbolCount) * (symbolToneSeconds + symbolGapSeconds)
    static let idRange = 1...63

    static func symbolHz(_ i: Int) -> Double { 1_500 + 300 * Double(i) }

    /// Seconds from the frame start to where symbol k starts.
    static func symbolStartSeconds(_ k: Int) -> Double {
        preambleSeconds + preambleGapSeconds + Double(k) * (symbolToneSeconds + symbolGapSeconds)
    }

    /// Seconds from the frame start to the centre of symbol k's tone: 120 ms + 40 ms + 100 ms k.
    static func symbolCentreSeconds(_ k: Int) -> Double { symbolStartSeconds(k) + symbolToneSeconds / 2 }

    enum Event: Int, CaseIterable {
        case start = 0, done = 1, hello = 2

        var name: String {
            switch self {
            case .start: return "START"
            case .done: return "DONE"
            case .hello: return "HELLO"
            }
        }
    }

    struct Message: Equatable, Hashable, CustomStringConvertible {
        var id: Int
        var event: Event
        var description: String { "\(event.name) from \(id)" }
    }

    static func checksum(id: Int, event: Int) -> Int { (id + 3 * event + 5) % 16 }

    /// The 12-bit payload.
    static func payload(_ m: Message) -> Int {
        precondition(idRange.contains(m.id), "LF-CHIRP ids are 1-63")
        return (m.id << 6) | (m.event.rawValue << 4) | checksum(id: m.id, event: m.event.rawValue)
    }

    /// The 4 symbols (0...7), most significant first.
    static func symbols(_ m: Message) -> [Int] {
        let p = payload(m)
        return [9, 6, 3, 0].map { (p >> $0) & 7 }
    }

    /// The message 4 symbols carry, or nil when they are not a valid frame (checksum, id 0 or event 3).
    static func decode(symbols s: [Int]) -> Message? {
        guard s.count == symbolCount, s.allSatisfy({ (0...7).contains($0) }) else { return nil }
        let p = (s[0] << 9) | (s[1] << 6) | (s[2] << 3) | s[3]
        let id = (p >> 6) & 63, event = (p >> 4) & 3, check = p & 15
        guard idRange.contains(id), let e = Event(rawValue: event), check == checksum(id: id, event: event) else { return nil }
        return Message(id: id, event: e)
    }

    /// The frame as samples at `rate` (48 kHz on the wire): exactly 520 ms, silence included.
    static func samples(_ m: Message, sampleRate rate: Double = sampleRate) -> [Float] {
        let total = Int((frameSeconds * rate).rounded())
        var out = [Float](repeating: 0, count: total)
        func tone(_ hz: Double, from t0: Double, seconds: Double) {
            let start = Int((t0 * rate).rounded())
            let n = Int((seconds * rate).rounded())
            let fade = Int((fadeSeconds * rate).rounded())
            let w = 2 * Double.pi * hz / rate
            for j in 0..<n where start + j < total {
                var g = 1.0
                if j < fade { g = 0.5 * (1 - cos(Double.pi * Double(j) / Double(fade))) }
                let back = n - 1 - j
                if back < fade { g = min(g, 0.5 * (1 - cos(Double.pi * Double(back) / Double(fade)))) }
                out[start + j] = Float(amplitude * g * sin(w * Double(j)))
            }
        }
        tone(preambleHz, from: 0, seconds: preambleSeconds)
        for (k, s) in symbols(m).enumerated() {
            tone(symbolHz(s), from: symbolStartSeconds(k), seconds: symbolToneSeconds)
        }
        return out
    }
}

/// The detector's settings. LF-CHIRP leaves tolerances to each side; these are the iPhone's.
struct LFChirpDetectorConfig: Equatable {
    /// Analysis window and hop: 40 ms every 10 ms.
    var windowSeconds = 0.040
    var hopSeconds = 0.010
    /// A tone is present when its power is at least this many times the mean of the other 8 frequencies...
    var ratio = 6.0
    /// ...and a sine of at least this peak amplitude (full scale 1.0; 0.001 is -60 dBFS).
    var floorAmplitude = 0.001
    /// How far a symbol may sit from where the preamble says it should be.
    var driftSeconds = 0.015
    /// A preamble is a run of windows hearing 4200 Hz whose centres span this long (a clean 100 ms tone spans about
    /// 60-100 ms with a 40 ms window).
    var minPreambleSpanSeconds = 0.030
    var maxPreambleSpanSeconds = 0.150
}

/// Streaming LF-CHIRP detector: feed it the microphone's samples in order (any block size) and it returns each frame
/// whose checksum matches, with where the frame started. Not thread-safe: use it from one queue.
///
/// Per hop it computes the power at the 9 frequencies (preamble and 8 symbols) over a Hann-windowed 40 ms block, the
/// value a Goertzel filter gives, taken as two dot products. A run of windows that hear the preamble gives the frame
/// start (its middle minus 50 ms); each symbol is then read at frame start + 160 ms + 100 ms k, from the windows
/// within the drift allowance, as the present symbol frequency with the highest ratio.
final class LFChirpDetector {
    struct Detection: Equatable {
        var message: LFChirp.Message
        /// Sample index (counted from the first sample fed) where the frame's preamble began.
        var frameStart: Int
        /// The same in seconds.
        var frameStartSeconds: Double
    }

    let sampleRate: Double
    let config: LFChirpDetectorConfig
    /// Frequencies analysed: the 8 symbols (index 0...7), then the preamble (index 8).
    let frequencies: [Double]
    private let window: Int
    private let hop: Int
    private let drift: Int
    private let preambleHalf: Int
    private let symbolCentres: [Int]
    /// Windowed cosine and sine per frequency, each `window` long.
    private let cosTables: [[Float]]
    private let sinTables: [[Float]]
    /// Power of a sine of amplitude `floorAmplitude` in one window.
    private let floorPower: Double

    private var buffer: [Float] = []
    /// Absolute index of buffer[0].
    private var bufferStart = 0
    /// Absolute index of the next window's first sample.
    private var nextWindow = 0
    /// Samples fed so far.
    private(set) var position = 0

    private struct Hop { var centre: Int; var power: [Double] }
    private var hops: [Hop] = []
    private var run: (first: Int, last: Int, misses: Int)?
    /// Frame starts waiting for their symbols.
    private var pending: [Int] = []
    /// Muted (this phone is playing): nothing is analysed and nothing half-heard survives.
    var muted = false {
        didSet { if muted { forget() } }
    }

    init(sampleRate: Double, config: LFChirpDetectorConfig = LFChirpDetectorConfig()) {
        self.sampleRate = sampleRate
        self.config = config
        frequencies = (0..<8).map(LFChirp.symbolHz) + [LFChirp.preambleHz]
        window = Int((config.windowSeconds * sampleRate).rounded())
        hop = max(1, Int((config.hopSeconds * sampleRate).rounded()))
        drift = Int((config.driftSeconds * sampleRate).rounded())
        preambleHalf = Int((LFChirp.preambleSeconds / 2 * sampleRate).rounded())
        symbolCentres = (0..<LFChirp.symbolCount).map { Int((LFChirp.symbolCentreSeconds($0) * sampleRate).rounded()) }
        let n = Int((config.windowSeconds * sampleRate).rounded())
        let hann = (0..<n).map { 0.5 - 0.5 * cos(2 * Double.pi * (Double($0) + 0.5) / Double(n)) }
        let freqs = (0..<8).map(LFChirp.symbolHz) + [LFChirp.preambleHz]
        cosTables = freqs.map { hz in (0..<n).map { Float(hann[$0] * cos(2 * Double.pi * hz * Double($0) / sampleRate)) } }
        sinTables = freqs.map { hz in (0..<n).map { Float(hann[$0] * sin(2 * Double.pi * hz * Double($0) / sampleRate)) } }
        // A sine of amplitude A gives |X| = A / 2 * sum(hann) = A * window / 4.
        let a = config.floorAmplitude * Double(n) / 4
        floorPower = a * a
    }

    /// Forgets everything half-heard (a muted stretch, a gap in the input).
    func forget() {
        buffer.removeAll(keepingCapacity: true)
        bufferStart = position
        nextWindow = position
        hops.removeAll()
        run = nil
        pending.removeAll()
    }

    func process(_ samples: [Float]) -> [Detection] {
        samples.withUnsafeBufferPointer { process($0) }
    }

    func process(_ samples: UnsafeBufferPointer<Float>) -> [Detection] {
        let n = samples.count
        defer { position += n }
        if muted {
            bufferStart = position + n
            nextWindow = bufferStart
            return []
        }
        buffer.append(contentsOf: samples)
        var found: [Detection] = []
        let end = position + n
        while nextWindow + window <= end {
            let offset = nextWindow - bufferStart
            let power = buffer.withUnsafeBufferPointer { analyse(UnsafeBufferPointer(rebasing: $0[offset..<(offset + window)])) }
            let centre = nextWindow + window / 2
            hops.append(Hop(centre: centre, power: power))
            trackPreamble(centre: centre, power: power)
            found += readPending(upTo: centre)
            nextWindow += hop
        }
        // Keep only what the next window needs, and about a second of hops.
        let drop = min(nextWindow - bufferStart, buffer.count)
        if drop > 0 {
            buffer.removeFirst(drop)
            bufferStart += drop
        }
        let keepFrom = (hops.last?.centre ?? 0) - Int(1.2 * sampleRate)
        if let cut = hops.firstIndex(where: { $0.centre >= keepFrom }), cut > 0 { hops.removeFirst(cut) }
        return found
    }

    /// Power at each frequency over one window.
    private func analyse(_ x: UnsafeBufferPointer<Float>) -> [Double] {
        var out = [Double](repeating: 0, count: frequencies.count)
        for f in frequencies.indices {
            var re: Float = 0, im: Float = 0
            cosTables[f].withUnsafeBufferPointer { c in
                sinTables[f].withUnsafeBufferPointer { s in
                    #if canImport(Accelerate)
                    vDSP_dotpr(x.baseAddress!, 1, c.baseAddress!, 1, &re, vDSP_Length(window))
                    vDSP_dotpr(x.baseAddress!, 1, s.baseAddress!, 1, &im, vDSP_Length(window))
                    #else
                    for i in 0..<window { re += x[i] * c[i]; im += x[i] * s[i] }
                    #endif
                }
            }
            out[f] = Double(re) * Double(re) + Double(im) * Double(im)
        }
        return out
    }

    /// How strongly frequency `i` stands out: its power over the mean of the other 8. Nil when it is not present
    /// (under the ratio or under the floor).
    private func presence(_ power: [Double], _ i: Int) -> Double? {
        let p = power[i]
        guard p >= floorPower else { return nil }
        let others = (power.reduce(0, +) - p) / Double(power.count - 1)
        if others <= 0 { return .infinity }
        let r = p / others
        return r >= config.ratio ? r : nil
    }

    private func trackPreamble(centre: Int, power: [Double]) {
        if presence(power, 8) != nil {
            if var r = run {
                r.last = centre
                r.misses = 0
                run = r
            } else {
                run = (centre, centre, 0)
            }
            return
        }
        guard var r = run else { return }
        r.misses += 1
        // One window may miss inside a preamble (a click, a word); two in a row end it.
        if r.misses < 2 { run = r; return }
        run = nil
        let span = Double(r.last - r.first) / sampleRate
        guard span >= config.minPreambleSpanSeconds, span <= config.maxPreambleSpanSeconds else { return }
        let start = (r.first + r.last) / 2 - preambleHalf
        if !pending.contains(where: { abs($0 - start) < preambleHalf }) { pending.append(start) }
    }

    private func readPending(upTo latest: Int) -> [Detection] {
        var found: [Detection] = []
        pending.removeAll { start in
            guard latest >= start + symbolCentres[LFChirp.symbolCount - 1] + drift else { return false }
            if let m = readSymbols(frameStart: start) {
                found.append(Detection(message: m, frameStart: start, frameStartSeconds: Double(start) / sampleRate))
            }
            return true
        }
        return found
    }

    private func readSymbols(frameStart start: Int) -> LFChirp.Message? {
        var symbols: [Int] = []
        for k in 0..<LFChirp.symbolCount {
            let expected = start + symbolCentres[k]
            var best: (symbol: Int, ratio: Double)?
            for h in hops where abs(h.centre - expected) <= drift {
                for i in 0..<8 {
                    if let r = presence(h.power, i), r > (best?.ratio ?? 0) { best = (i, r) }
                }
            }
            guard let best else { return nil }
            symbols.append(best.symbol)
        }
        return LFChirp.decode(symbols: symbols)
    }
}

/// 16-bit PCM WAV files, for the fixtures the iPhone and Android sides swap.
enum LFChirpWAV {
    struct Audio { var samples: [Float]; var sampleRate: Double }
    struct BadFile: Error, CustomStringConvertible { let description: String }

    /// Mono 16-bit PCM, samples clipped to -1...1.
    static func pcm16(_ samples: [Float], sampleRate: Int) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        for s in samples {
            let v = Int16(max(-32768, min(32767, (Double(s) * 32767).rounded())))
            withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
        }
        return d
    }

    /// Reads PCM (8/16/24/32-bit) or 32/64-bit float WAV; more than one channel is averaged to mono.
    static func read(_ data: Data) throws -> Audio {
        let b = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard b.count >= 12, String(bytes: b[0..<4], encoding: .ascii) == "RIFF",
              String(bytes: b[8..<12], encoding: .ascii) == "WAVE" else { throw BadFile(description: "not a RIFF/WAVE file") }
        var i = 12
        var format = 0, channels = 0, rate = 0, bits = 0
        var dataRange: Range<Int>?
        while i + 8 <= b.count {
            let id = String(bytes: b[i..<(i + 4)], encoding: .ascii) ?? ""
            let size = u32(i + 4)
            let body = i + 8
            if id == "fmt " {
                guard body + 16 <= b.count else { throw BadFile(description: "short fmt chunk") }
                format = u16(body); channels = u16(body + 2); rate = u32(body + 4); bits = u16(body + 14)
                if format == 0xFFFE, size >= 40 { format = u16(body + 24) }   // WAVE_FORMAT_EXTENSIBLE: sub-format
            } else if id == "data" {
                dataRange = body..<min(b.count, body + size)
            }
            i = body + size + (size & 1)
        }
        guard let range = dataRange, channels > 0, rate > 0, bits > 0 else { throw BadFile(description: "no fmt or data chunk") }
        let width = bits / 8
        let frames = range.count / (width * channels)
        var out = [Float](repeating: 0, count: frames)
        for f in 0..<frames {
            var sum = 0.0
            for c in 0..<channels {
                let at = range.lowerBound + (f * channels + c) * width
                let v: Double
                switch (format, bits) {
                case (1, 8): v = (Double(b[at]) - 128) / 128
                case (1, 16): v = Double(Int16(bitPattern: UInt16(u16(at)))) / 32768
                case (1, 24):
                    var x = Int(b[at]) | Int(b[at + 1]) << 8 | Int(b[at + 2]) << 16
                    if x & 0x80_0000 != 0 { x -= 0x100_0000 }
                    v = Double(x) / 8_388_608
                case (1, 32): v = Double(Int32(bitPattern: UInt32(u32(at)))) / 2_147_483_648
                case (3, 32): v = Double(Float(bitPattern: UInt32(u32(at))))
                case (3, 64):
                    let lo = UInt64(u32(at)), hi = UInt64(u32(at + 4))
                    v = Double(bitPattern: lo | hi << 32)
                default: throw BadFile(description: "unsupported WAV format \(format), \(bits) bits")
                }
                sum += v
            }
            out[f] = Float(sum / Double(channels))
        }
        return Audio(samples: out, sampleRate: Double(rate))
    }
}

/// Band-limited resampling (windowed sinc), for testing the detector at another rate.
enum LFChirpResample {
    static func resample(_ x: [Float], from: Double, to: Double, halfTaps: Int = 32) -> [Float] {
        guard from != to, !x.isEmpty else { return x }
        let ratio = to / from
        let cutoff = 0.95 * min(1, ratio)   // of the input's Nyquist
        let count = Int((Double(x.count) * ratio).rounded(.down))
        var out = [Float](repeating: 0, count: count)
        for n in 0..<count {
            let t = Double(n) / ratio
            let centre = Int(t.rounded(.down))
            var acc = 0.0
            for k in (centre - halfTaps + 1)...(centre + halfTaps) where k >= 0 && k < x.count {
                let d = t - Double(k)
                let arg = Double.pi * d * cutoff
                let sinc = abs(arg) < 1e-9 ? 1 : sin(arg) / arg
                let w = 0.5 + 0.5 * cos(Double.pi * d / Double(halfTaps))
                acc += Double(x[k]) * cutoff * sinc * w
            }
            out[n] = Float(acc)
        }
        return out
    }
}
#endif
