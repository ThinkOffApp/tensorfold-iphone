#if os(iOS) && VOICE_REMOTE
import AVFoundation

/// A short tick when Voice Remote hears a command, a lower double one when it could not be done: behind another app
/// nothing on the screen says that it still listens (a tester, Duo, 22 Dec 2026).
@MainActor
final class VoiceTick {
    private lazy var heardSound = Self.player([(1_400, 0.05)])
    private lazy var failedSound = Self.player([(420, 0.09), (0, 0.05), (330, 0.12)])

    func heard() { play(heardSound) }
    func failed() { play(failedSound) }

    private func play(_ p: AVAudioPlayer?) {
        p?.currentTime = 0
        p?.play()
    }

    /// Tones of (hertz, seconds) that fade out, as a 16-bit WAV in memory.
    private static func player(_ tones: [(hz: Double, seconds: Double)]) -> AVAudioPlayer? {
        let rate = 44_100.0
        var pcm = Data()
        for tone in tones {
            let n = Int(tone.seconds * rate)
            for i in 0..<n {
                let t = Double(i) / rate, fade = min(1, Double(i) / 90) * exp(-4 * Double(i) / Double(n))
                let v = Int16(sin(2 * .pi * tone.hz * t) * fade * 14_000)
                withUnsafeBytes(of: v.littleEndian) { pcm.append(contentsOf: $0) }
            }
        }
        var wav = Data()
        func word(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        func half(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(contentsOf: "RIFF".utf8); word(UInt32(36 + pcm.count)); wav.append(contentsOf: "WAVEfmt ".utf8)
        word(16); half(1); half(1); word(UInt32(rate)); word(UInt32(rate) * 2); half(2); half(16)
        wav.append(contentsOf: "data".utf8); word(UInt32(pcm.count)); wav.append(pcm)
        let p = try? AVAudioPlayer(data: wav)
        p?.prepareToPlay()
        return p
    }
}
#endif
