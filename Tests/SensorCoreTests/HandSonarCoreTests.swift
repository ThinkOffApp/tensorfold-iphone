import XCTest
@testable import SensorCore

/// Hand sonar on synthetic recordings: the speaker's chirp train, delayed by a fixed audio latency, arriving directly,
/// off a still reflector and off a hand, plus noise. Delays are exact (fractional), from the chirp's formula.
final class HandSonarCoreTests: XCTestCase {
    let config = HandSonarConfig()

    struct Echo { var pathCm: Double; var amplitude: Double }

    /// One frame of one channel: what the microphone hears in a period, frames cut latency samples after each chirp.
    func frame(_ echoes: [Echo], latency: Double, noise: Double, rng: inout Rng) -> [Float] {
        let p = config.periodSamples
        return (0..<p).map { n in
            var v = 0.0
            for e in echoes {
                var m = (Double(n) - latency - e.pathCm / 100 / config.speedOfSound * config.sampleRate)
                    .truncatingRemainder(dividingBy: Double(p))
                if m < 0 { m += Double(p) }
                v += e.amplitude * HandSonarChirp.value(at: m / config.sampleRate, config)
            }
            return Float(v + noise * rng.gaussian())
        }
    }

    /// The direct arrival and a still object 40 cm away, as heard during calibration.
    func room() -> [Echo] { [Echo(pathCm: config.directPathCm, amplitude: 1), Echo(pathCm: 80, amplitude: 0.05)] }

    func calibrate(_ sonar: HandSonarProcessor, latency: [Double], noise: Double, rng: inout Rng) {
        for _ in 0..<(config.warmupFrames + config.calibrationFrames) {
            let e = sonar.process(latency.map { frame(room(), latency: $0, noise: noise, rng: &rng) })
            XCTAssertFalse(e.detected)
        }
        XCTAssertTrue(sonar.isCalibrated)
    }

    func testChirpIsTaperedAndInBand() {
        let t = HandSonarChirp.template(config)
        XCTAssertEqual(t.count, 480)
        XCTAssertEqual(config.periodSamples, 960)
        XCTAssertLessThan(abs(t[0]), 1e-6)
        XCTAssertLessThan(abs(t[t.count - 1]), 0.01)
        XCTAssertLessThanOrEqual(t.map(abs).max()!, 1)
        // Zero crossings over the chirp give its mean frequency: (18 + 21.5) / 2 = 19.75 kHz.
        var crossings = 0
        for k in 1..<t.count where (t[k - 1] < 0) != (t[k] < 0) { crossings += 1 }
        let meanHz = Double(crossings) / 2 / config.chirpSeconds
        XCTAssertEqual(meanHz, 19_750, accuracy: 300)
        XCTAssertEqual(HandSonarChirp.period(config).count, 960)
    }

    func testRangeOfStillHandOnOneChannelDespiteStaticReflection() {
        var rng = Rng(seed: 1)
        // A latency near the end of the period: the hand's echo wraps around into the frame's start.
        let latency = 905.3
        let sonar = HandSonarProcessor(config: config, channels: 1)
        calibrate(sonar, latency: [latency], noise: 0.005, rng: &rng)
        var last = HandSonarEstimate()
        for _ in 0..<20 {
            last = sonar.process([frame(room() + [Echo(pathCm: 50, amplitude: 0.02)], latency: latency, noise: 0.005, rng: &rng)])
            XCTAssertTrue(last.detected)
            XCTAssertEqual(last.channelRangeCm[0] ?? 0, 25, accuracy: 1.5)
        }
        XCTAssertEqual(last.phase, .tracking)
        XCTAssertTrue(last.present)
        XCTAssertEqual(last.rangeCm ?? 0, 25, accuracy: 1.5)
        XCTAssertEqual(last.x, 0)
        XCTAssertNil(last.lateralCm)
        XCTAssertTrue(last.chirpHeard)
        XCTAssertFalse(last.independentChannels)
    }

    func testMovingHandIsFollowedAcrossTheStillReflector() {
        var rng = Rng(seed: 2)
        let sonar = HandSonarProcessor(config: config, channels: 1)
        calibrate(sonar, latency: [137], noise: 0.005, rng: &rng)
        // 15 cm to 50 cm and back over 4 s (moving 17.5 cm/s), passing the still object at 40 cm.
        var worst = 0.0, misses = 0
        for f in 0..<200 {
            let u = Double(f) / 100
            let r = 15 + 35 * (u <= 1 ? u : 2 - u)
            let e = sonar.process([frame(room() + [Echo(pathCm: 2 * r, amplitude: 0.02)], latency: 137, noise: 0.005, rng: &rng)])
            guard let got = e.channelRangeCm.first ?? nil else { misses += 1; continue }
            worst = max(worst, abs(got - r))
        }
        XCTAssertLessThanOrEqual(misses, 2)
        XCTAssertLessThan(worst, 2.5)
    }

    func testNoHandNoDetection() {
        var rng = Rng(seed: 3)
        let sonar = HandSonarProcessor(config: config, channels: 2)
        calibrate(sonar, latency: [300, 312], noise: 0.005, rng: &rng)
        var hits = 0
        for _ in 0..<150 {
            let e = sonar.process([300, 312].map { frame(room(), latency: $0, noise: 0.005, rng: &rng) })
            if e.detected { hits += 1 }
            XCTAssertEqual(e.phase, .tracking)
        }
        XCTAssertEqual(hits, 0)
    }

    func testTwoChannelsGiveLeftRight() {
        var rng = Rng(seed: 4)
        let latency = [480.0, 492.7]   // the two channels need not be in step with each other
        let sonar = HandSonarProcessor(config: config, channels: 2)
        calibrate(sonar, latency: latency, noise: 0.005, rng: &rng)
        // Hand 30 cm away, nearer to channel 0's microphone: its echo path is 6 cm shorter there.
        let paths = [57.0, 63.0]
        var last = HandSonarEstimate()
        for _ in 0..<20 {
            last = sonar.process((0..<2).map { ch in
                frame(room() + [Echo(pathCm: paths[ch], amplitude: ch == 0 ? 0.025 : 0.015)], latency: latency[ch], noise: 0.005, rng: &rng)
            })
            XCTAssertTrue(last.detected)
        }
        XCTAssertTrue(last.independentChannels)
        XCTAssertEqual(last.channelRangeCm[0] ?? 0, 28.5, accuracy: 1.5)
        XCTAssertEqual(last.channelRangeCm[1] ?? 0, 31.5, accuracy: 1.5)
        XCTAssertEqual(last.lateralCm ?? 0, -3, accuracy: 1)
        XCTAssertEqual(last.levelBalanceDB ?? 0, 20 * log10(0.025 / 0.015), accuracy: 1.5)
        XCTAssertLessThan(last.x, -0.3)
        XCTAssertEqual(last.rangeCm ?? 0, 30, accuracy: 1.5)

        // The same hand with left and right flipped by the setting.
        sonar.config.flipLateral = true
        for _ in 0..<30 {
            last = sonar.process((0..<2).map { ch in
                frame(room() + [Echo(pathCm: paths[ch], amplitude: 0.02)], latency: latency[ch], noise: 0.005, rng: &rng)
            })
        }
        XCTAssertGreaterThan(last.x, 0.3)
    }

    /// The direct arrival's level wobbling by 1% from frame to frame (its sidelobes reach the nearest ranges) must not
    /// look like a hand, and must not hide a weak one.
    func testDirectPathWobbleIsNotAHand() {
        var rng = Rng(seed: 8)
        let sonar = HandSonarProcessor(config: config, channels: 1)
        func heard(_ hand: Double?) -> [Float] {
            var e = [Echo(pathCm: config.directPathCm, amplitude: 1 + 0.01 * rng.gaussian()), Echo(pathCm: 80, amplitude: 0.05)]
            if let hand { e.append(Echo(pathCm: 2 * hand, amplitude: 0.01)) }
            return frame(e, latency: 333, noise: 0.005, rng: &rng)
        }
        for _ in 0..<(config.warmupFrames + config.calibrationFrames) { _ = sonar.process([heard(nil)]) }
        var falseAlarms = 0
        for _ in 0..<100 where sonar.process([heard(nil)]).detected { falseAlarms += 1 }
        XCTAssertEqual(falseAlarms, 0)
        for hand in stride(from: 10.0, through: 55, by: 5) {
            XCTAssertEqual(sonar.process([heard(hand)]).channelRangeCm.first.flatMap { $0 } ?? 0, hand, accuracy: 1)
        }
    }

    func testIdenticalChannelsAreOneMicrophone() {
        var rng = Rng(seed: 5)
        let sonar = HandSonarProcessor(config: config, channels: 2)
        for _ in 0..<(config.warmupFrames + config.calibrationFrames) {
            let f = frame(room(), latency: 200, noise: 0.005, rng: &rng)
            _ = sonar.process([f, f])
        }
        var last = HandSonarEstimate()
        for _ in 0..<10 {
            let f = frame(room() + [Echo(pathCm: 40, amplitude: 0.02)], latency: 200, noise: 0.005, rng: &rng)
            last = sonar.process([f, f])
        }
        XCTAssertFalse(last.independentChannels)
        XCTAssertTrue(last.detected)
        XCTAssertNil(last.lateralCm)
        XCTAssertEqual(last.x, 0)
        XCTAssertEqual(last.rangeCm ?? 0, 20, accuracy: 1.5)
    }

    func testSilentSpeakerIsReported() {
        var rng = Rng(seed: 6)
        let sonar = HandSonarProcessor(config: config, channels: 1)
        var last = HandSonarEstimate()
        for _ in 0..<(config.warmupFrames + config.calibrationFrames + 1) {
            last = sonar.process([frame([], latency: 0, noise: 0.005, rng: &rng)])
        }
        XCTAssertFalse(last.chirpHeard)
    }

    func testRecalibrateStartsOver() {
        var rng = Rng(seed: 7)
        let sonar = HandSonarProcessor(config: config, channels: 1)
        calibrate(sonar, latency: [10], noise: 0.005, rng: &rng)
        sonar.recalibrate()
        XCTAssertFalse(sonar.isCalibrated)
        XCTAssertEqual(sonar.process([frame(room(), latency: 10, noise: 0.005, rng: &rng)]).phase, .warmingUp)
    }
}

/// Deterministic noise.
struct Rng {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func uniform() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return (Double(state >> 11) + 0.5) / Double(1 << 53)
    }
    mutating func gaussian() -> Double {
        (-2 * log(uniform())).squareRoot() * cos(2 * Double.pi * uniform())
    }
}
