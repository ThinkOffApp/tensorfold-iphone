// Hand sonar, the part that needs no phone: the chirp, the matched filter, the background and the hand estimate.
// The app compiles this file only with SENSORS_ENABLED=YES (project.yml); `swift test` on a Mac always builds it.
#if SWIFT_PACKAGE || SENSORS_ENABLED
import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

/// The sonar's numbers. One chirp per period: an echo from up to (period x speed of sound / 2) away arrives before the
/// next chirp, and a farther one (a wall) folds into the next period, where the background removes it like any other
/// still reflection.
public struct HandSonarConfig: Equatable {
    public var sampleRate: Double
    public var startHz = 18_000.0
    public var endHz = 21_500.0
    public var chirpSeconds = 0.010
    /// 20 ms: 50 estimates a second; 3.4 m before an echo folds into the next period.
    public var periodSeconds = 0.020
    /// Tukey taper over the chirp: 0 is a hard-edged burst (audible clicks), 1 is a full Hann window.
    public var taper = 0.5
    public var speedOfSound = 343.0
    /// Echoes nearer than this sit under the direct speaker-to-mic arrival and are not searched.
    public var minRangeCm = 8.0
    public var maxRangeCm = 60.0
    /// Path length of the direct speaker-to-mic arrival, which every range is measured from.
    public var directPathCm = 2.0
    /// Frames thrown away while the speaker starts; then frames averaged into the background while the hand stays away.
    public var warmupFrames = 15
    public var calibrationFrames = 125
    /// After calibration the background keeps learning slowly (about 7 s at 50 frames a second), never at the hand.
    public var backgroundAlpha = 0.003
    /// An echo counts when its residual is this many times the profile's median residual.
    public var detectionRatio = 6.0
    /// How left/right is read from two channels: by the difference in echo delay, or in echo level.
    public var lateralFrom = Lateral.delay
    /// The range difference (cm) or level difference (dB) that puts the shape at the edge of the screen.
    public var lateralScaleCm = 6.0
    public var lateralScaleDB = 6.0
    /// Swaps left and right, for a phone whose channel order is the other way round.
    public var flipLateral = false
    /// Seconds without an echo before the hand counts as gone.
    public var holdSeconds = 0.4

    public enum Lateral: String, CaseIterable { case delay, level }

    public init(sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
        // Keep the chirp under the microphone's anti-alias edge at lower rates (44.1 kHz: 20.3 kHz).
        endHz = min(endHz, 0.46 * sampleRate)
        startHz = min(startHz, endHz - 2_000)
    }

    public var periodSamples: Int { Int((periodSeconds * sampleRate).rounded()) }
    public var chirpSamples: Int { Int((chirpSeconds * sampleRate).rounded()) }
    /// Centimetres of range per sample of extra delay (the echo travels there and back).
    public var cmPerSample: Double { speedOfSound / sampleRate * 100 / 2 }
}

public enum HandSonarChirp {
    /// The chirp at time t (seconds from its start), 0 outside it. quadrature gives the 90-degree copy, whose
    /// correlation together with the in-phase one gives the echo's envelope without a Hilbert transform.
    public static func value(at t: Double, _ c: HandSonarConfig, quadrature: Bool = false) -> Double {
        let length = c.chirpSeconds
        guard t >= 0, t < length else { return 0 }
        let rate = (c.endHz - c.startHz) / length
        let phase = 2 * Double.pi * (c.startHz * t + 0.5 * rate * t * t)
        return taper(t / length, c.taper) * (quadrature ? sin(phase) : cos(phase))
    }

    static func taper(_ u: Double, _ alpha: Double) -> Double {
        guard alpha > 0 else { return 1 }
        let edge = alpha / 2
        if u < edge { return 0.5 * (1 - cos(Double.pi * u / edge)) }
        if u > 1 - edge { return 0.5 * (1 - cos(Double.pi * (1 - u) / edge)) }
        return 1
    }

    public static func template(_ c: HandSonarConfig, quadrature: Bool = false) -> [Float] {
        (0..<c.chirpSamples).map { Float(value(at: Double($0) / c.sampleRate, c, quadrature: quadrature)) }
    }

    /// One period of what the speaker plays: the chirp, then silence. Played back to back.
    public static func period(_ c: HandSonarConfig, amplitude: Float = 1) -> [Float] {
        var out = [Float](repeating: 0, count: c.periodSamples)
        for (i, v) in template(c).enumerated() where i < out.count { out[i] = v * amplitude }
        return out
    }
}

public struct HandSonarEstimate: Equatable {
    public enum Phase: Equatable { case warmingUp, calibrating(Double), tracking }
    public var phase: Phase = .warmingUp
    /// An echo was found in this frame.
    public var detected = false
    /// The tracker holds a hand (an echo within the last holdSeconds).
    public var present = false
    /// Smoothed range to the hand, cm.
    public var rangeCm: Double?
    /// This frame's range per channel, cm (nil where that channel found no echo).
    public var channelRangeCm: [Double?] = []
    /// Range on channel 0 minus channel 1 (cm), and level on channel 0 over channel 1 (dB). Nil with one channel.
    public var lateralCm: Double?
    public var levelBalanceDB: Double?
    /// Where to draw the hand: x from -1 (left) to 1 (right), y from 0 (nearest) to 1 (farthest). x stays 0 when
    /// there is no left/right information (one channel, or two identical ones).
    public var x = 0.0
    public var y = 0.0
    /// The echo over the profile's median residual, dB.
    public var strengthDB = 0.0
    /// The direct speaker-to-mic arrival over the background's median, dB per channel. Low means the chirp is not heard.
    public var directPathDB: [Double] = []
    public var channels = 1
    /// Two channels that carry different signals. False with one channel, or two copies of the same signal.
    public var independentChannels = false
    /// Holes in the recording so far (filled to keep the chirp schedule); set by the audio side.
    public var audioGaps = 0
    public var chirpHeard: Bool { directPathDB.contains { $0 >= 12 } }
    public init() {}
}

/// Turns frames of recorded audio, each exactly one chirp period long and cut at the same point of the chirp schedule,
/// into hand estimates. Frames may start anywhere in the period: the speaker repeats the same period, so the matched
/// filter is circular and the frame start only shifts every delay by the same amount, which the direct arrival
/// (found during calibration) takes out.
public final class HandSonarProcessor {
    public var config: HandSonarConfig
    public let channels: Int
    private let templateI: [Float], templateQ: [Float]
    private var bgI: [[Float]], bgQ: [[Float]]
    private var frames = 0
    private var directLag: [Int]
    private var directDB: [Double]
    private var dot: (Double, Double, Double) = (0, 0, 0)
    private var independent = false
    private var trackRange = AlphaBeta(), trackX = AlphaBeta()
    private var sinceEcho = Double.infinity
    private var lastLag: [Int?]

    public init(config: HandSonarConfig = HandSonarConfig(), channels: Int) {
        precondition(channels >= 1)
        self.config = config
        self.channels = channels
        templateI = HandSonarChirp.template(config)
        templateQ = HandSonarChirp.template(config, quadrature: true)
        let p = config.periodSamples
        bgI = Array(repeating: [Float](repeating: 0, count: p), count: channels)
        bgQ = bgI
        directLag = Array(repeating: 0, count: channels)
        directDB = Array(repeating: 0, count: channels)
        lastLag = Array(repeating: nil, count: channels)
    }

    /// Starts over: warm-up, then a fresh background.
    public func recalibrate() {
        frames = 0
        dot = (0, 0, 0)
        trackRange = AlphaBeta(); trackX = AlphaBeta()
        sinceEcho = .infinity
        for ch in 0..<channels {
            for k in bgI[ch].indices { bgI[ch][k] = 0; bgQ[ch][k] = 0 }
            lastLag[ch] = nil
        }
    }

    public var isCalibrated: Bool { frames >= config.warmupFrames + config.calibrationFrames }

    /// One frame: frame[channel] holds periodSamples samples.
    public func process(_ frame: [[Float]]) -> HandSonarEstimate {
        let p = config.periodSamples
        precondition(frame.count == channels && frame.allSatisfy { $0.count == p })
        var out = HandSonarEstimate()
        out.channels = channels
        frames += 1
        let warm = config.warmupFrames, cal = config.calibrationFrames
        if frames <= warm { out.phase = .warmingUp; return out }
        let profiles = frame.map(profile)
        if frames <= warm + cal {
            // Equal-weight mean of the calibration frames.
            let n = Float(frames - warm)
            for ch in 0..<channels {
                for k in 0..<p {
                    bgI[ch][k] += (profiles[ch].i[k] - bgI[ch][k]) / n
                    bgQ[ch][k] += (profiles[ch].q[k] - bgQ[ch][k]) / n
                }
            }
            if channels >= 2 {
                for k in 0..<p {
                    let a = Double(frame[0][k]), b = Double(frame[1][k])
                    dot.0 += a * b; dot.1 += a * a; dot.2 += b * b
                }
            }
            if frames == warm + cal { finishCalibration() }
            out.phase = .calibrating(Double(frames - warm) / Double(cal))
            out.directPathDB = directDB
            out.independentChannels = independent
            return out
        }
        out.phase = .tracking
        out.directPathDB = directDB
        out.independentChannels = independent
        return track(profiles, into: out)
    }

    private func finishCalibration() {
        for ch in 0..<channels {
            let mags = (0..<config.periodSamples).map { hypotf(bgI[ch][$0], bgQ[ch][$0]) }
            let best = mags.indices.max { mags[$0] < mags[$1] } ?? 0
            directLag[ch] = best
            directDB[ch] = 20 * log10(Double(mags[best]) / max(Double(median(mags)), 1e-12))
        }
        // Two channels that are copies of one microphone correlate almost perfectly sample by sample; two real
        // microphones a few centimetres apart do not, at 18-21 kHz.
        if channels >= 2 {
            let rho = dot.0 / max((dot.1 * dot.2).squareRoot(), 1e-20)
            independent = rho.isFinite && abs(rho) < 0.995
        }
    }

    private func track(_ profiles: [(i: [Float], q: [Float])], into estimate: HandSonarEstimate) -> HandSonarEstimate {
        var out = estimate
        let c = config, p = c.periodSamples
        let dt = c.periodSeconds
        // Residual against the background, normalized by its own median so channels of different gain add fairly.
        // The background is first scaled by the complex gain that fits this frame's direct arrival best, so a small
        // wobble in speaker or microphone level (whose sidelobes reach into the search window) cancels too.
        var residual = [[Float]](), norm = [[Float]]()
        for ch in 0..<channels {
            var num = (re: 0.0, im: 0.0), den = 0.0
            for d in -16...16 {
                let k = (directLag[ch] + d + p) % p
                let bi = Double(bgI[ch][k]), bq = Double(bgQ[ch][k])
                let xi = Double(profiles[ch].i[k]), xq = Double(profiles[ch].q[k])
                num.re += bi * xi + bq * xq; num.im += bi * xq - bq * xi; den += bi * bi + bq * bq
            }
            let gr = Float(den > 0 ? num.re / den : 1), gi = Float(den > 0 ? num.im / den : 0)
            var r = [Float](repeating: 0, count: p)
            for k in 0..<p {
                let bi = bgI[ch][k], bq = bgQ[ch][k]
                r[k] = hypotf(profiles[ch].i[k] - (gr * bi - gi * bq), profiles[ch].q[k] - (gr * bq + gi * bi))
            }
            let m = max(median(r), 1e-12)
            residual.append(r)
            norm.append(r.map { $0 / m })
        }
        // Search window, in samples after the direct arrival.
        let lo = max(1, Int(((2 * c.minRangeCm - c.directPathCm) / 100 / c.speedOfSound * c.sampleRate).rounded(.down)))
        let hi = min(p - 1, Int(((2 * c.maxRangeCm - c.directPathCm) / 100 / c.speedOfSound * c.sampleRate).rounded(.up)))
        var bestJ = lo, bestV: Float = -1
        if lo <= hi {
            for j in lo...hi {
                var v: Float = 0
                for ch in 0..<channels { v += norm[ch][(directLag[ch] + j) % p] }
                v /= Float(channels)
                if v > bestV { bestV = v; bestJ = j }
            }
        }
        out.strengthDB = bestV > 0 ? 20 * log10(Double(bestV)) : 0
        out.detected = Double(bestV) >= c.detectionRatio

        var lags = [Int?](repeating: nil, count: channels)
        var ranges = [Double?](repeating: nil, count: channels)
        var peaks = [Double](repeating: 0, count: channels)
        if out.detected {
            // Each channel's own peak near the joint one (a few cm either way), refined between samples.
            let w = 12
            for ch in 0..<channels {
                var bj = bestJ, bv: Float = -1
                for j in max(lo, bestJ - w)...min(hi, bestJ + w) {
                    let v = residual[ch][(directLag[ch] + j) % p]
                    if v > bv { bv = v; bj = j }
                }
                guard Double(norm[ch][(directLag[ch] + bj) % p]) >= c.detectionRatio * 0.5 else { continue }
                let y0 = Double(residual[ch][(directLag[ch] + bj - 1 + p) % p])
                let y1 = Double(bv)
                let y2 = Double(residual[ch][(directLag[ch] + bj + 1) % p])
                let den = y0 - 2 * y1 + y2
                let frac = den < 0 ? max(-0.5, min(0.5, 0.5 * (y0 - y2) / den)) : 0
                let delay = Double(bj) + frac
                lags[ch] = (directLag[ch] + bj) % p
                ranges[ch] = (delay * c.speedOfSound / c.sampleRate * 100 + c.directPathCm) / 2
                peaks[ch] = y1
            }
        }
        out.channelRangeCm = ranges

        // Background: learn slowly, everywhere but at the hand, so a hand held still stays found.
        let a = Float(c.backgroundAlpha), guardBins = 24
        for ch in 0..<channels {
            let hand = lags[ch] ?? lastLag[ch]
            for k in 0..<p {
                if let hand {
                    let d = abs(k - hand), dist = min(d, p - d)
                    if dist <= guardBins { continue }
                }
                bgI[ch][k] += a * (profiles[ch].i[k] - bgI[ch][k])
                bgQ[ch][k] += a * (profiles[ch].q[k] - bgQ[ch][k])
            }
            if out.detected { lastLag[ch] = lags[ch] ?? lastLag[ch] }
        }

        let found = ranges.compactMap { $0 }
        if out.detected, !found.isEmpty {
            sinceEcho = 0
            let r = found.reduce(0, +) / Double(found.count)
            out.rangeCm = trackRange.update(r, dt: dt)
            var lateral: Double?
            if channels >= 2, independent, let r0 = ranges[0], let r1 = ranges[1] {
                out.lateralCm = r0 - r1
                out.levelBalanceDB = 20 * log10(max(peaks[0], 1e-12) / max(peaks[1], 1e-12))
                lateral = c.lateralFrom == .delay ? out.lateralCm! / c.lateralScaleCm : out.levelBalanceDB! / c.lateralScaleDB
            }
            if let lateral {
                out.x = trackX.update(max(-1, min(1, c.flipLateral ? -lateral : lateral)), dt: dt)
            } else {
                out.x = trackX.value ?? 0
            }
        } else {
            sinceEcho += dt
            out.rangeCm = trackRange.coast(dt: dt)
            out.x = trackX.coast(dt: dt) ?? 0
        }
        out.present = sinceEcho <= c.holdSeconds && out.rangeCm != nil
        if !out.present {
            for ch in 0..<channels { lastLag[ch] = nil }
            if sinceEcho > 2 { trackRange = AlphaBeta(); trackX = AlphaBeta() }
        }
        if let r = out.rangeCm {
            out.y = max(0, min(1, (r - c.minRangeCm) / (c.maxRangeCm - c.minRangeCm)))
        }
        return out
    }

    /// Circular matched filter of one period against the in-phase and quadrature chirp: lag k holds the echo that
    /// arrived k samples after the frame's start of the chirp.
    func profile(_ x: [Float]) -> (i: [Float], q: [Float]) {
        let p = x.count, l = templateI.count
        var ext = x
        ext.reserveCapacity(p + l - 1)
        for k in 0..<(l - 1) { ext.append(x[k % p]) }
        var i = [Float](repeating: 0, count: p), q = i
        #if canImport(Accelerate)
        vDSP_conv(ext, 1, templateI, 1, &i, 1, vDSP_Length(p), vDSP_Length(l))
        vDSP_conv(ext, 1, templateQ, 1, &q, 1, vDSP_Length(p), vDSP_Length(l))
        #else
        for k in 0..<p {
            var si: Float = 0, sq: Float = 0
            for n in 0..<l { si += ext[k + n] * templateI[n]; sq += ext[k + n] * templateQ[n] }
            i[k] = si; q[k] = sq
        }
        #endif
        return (i, q)
    }
}

/// A two-state (position, velocity) smoother: a steady-state 1D Kalman filter with fixed gains.
struct AlphaBeta {
    var value: Double?
    var velocity = 0.0
    var alpha = 0.35, beta = 0.05

    mutating func update(_ z: Double, dt: Double) -> Double {
        guard let x = value else { value = z; velocity = 0; return z }
        let predicted = x + velocity * dt
        let r = z - predicted
        value = predicted + alpha * r
        velocity += beta * r / dt
        return value!
    }

    /// No measurement: hold the position and let the velocity die away.
    mutating func coast(dt: Double) -> Double? {
        velocity *= 0.8
        return value
    }
}

func median(_ v: [Float]) -> Float {
    guard !v.isEmpty else { return 0 }
    let s = v.sorted()
    return s[s.count / 2]
}
#endif
