#if canImport(MLX)
import Foundation
import MLX

public struct CaramelStats: Sendable {
    public var firstSound = 0.0, total = 0.0, audio = 0.0, prefix = 0.0, model = 0.0, vocoder = 0.0
    /// How long playback must wait after the start so that it never runs dry.
    public var neededStart = 0.0
    public var peakMB = 0, finished = false
    public var speed: Double { total > 0 ? audio / total : 0 }
}

/// The load was stopped: see CaramelEngine.halted.
public struct CaramelHalted: Error {}

/// Not thread safe: use it from one queue.
public final class CaramelEngine {
    public static let voices = ["caramel-2-female", "caramel-2-male"]
    public static let tones: [(String, String)] = [
        ("normal", ""), ("thinking", "thoughtful and warm, speaking clearly with little pauses"),
        ("happy", "warm, smiling, cheerful tone"), ("excited", "joyful, warm and animated, speaking clearly at an easy pace"),
        ("serious", "serious, lower pitched, slow and restrained"),
        ("shout", "shouting loudly, projecting the voice over a long distance"),
    ]
    let tokenizer: CaramelTokenizer
    private let w: CaramelWeights, base: CaramelStack, residual: CaramelStack, encoder: CaramelStack, decoder: CaramelStack, vocoder: CaramelVocoder
    private let voices: [String: MLXArray]
    private let embed: CaramelLin
    private let encToLM, lmToDit, resToDit, fusion, stopProj, stopHead, fsqIn, fsqOut, fIn, eIn, eCond, eOut: CaramelLin
    private var schedules: [Int: (MLXArray, MLXArray, MLXArray, Int)] = [:]
    private var arSteps: [Int: ([MLXArray]) -> [MLXArray]] = [:]
    private var flowStep: (([MLXArray]) -> [MLXArray])!
    /// Asked before each piece of work for the graphics chip and before its result is read. True: the chip is refused to
    /// this app now, or has reported an error, and nothing more may be given to it or read from it.
    private let halted: () -> Bool

    static let ropeFactor: [Float] = {
        let u = Bundle.main.url(forResource: "caramel-rope", withExtension: "json")
            ?? URL(fileURLWithPath: ProcessInfo.processInfo.environment["CARAMEL_ROPE"] ?? "rope.json")
        return (try! JSONSerialization.jsonObject(with: Data(contentsOf: u)) as! [NSNumber]).map { $0.floatValue }
    }()

    /// One silent patch per voice, from a pause that voice made.
    private let quiet: [String: MLXArray] = {
        guard let u = Bundle.main.url(forResource: "caramel-quiet", withExtension: "json"), let d = try? Data(contentsOf: u),
              let q = try? JSONSerialization.jsonObject(with: d) as? [String: [NSNumber]] else { return [:] }
        return q.filter { $0.value.count == 256 }.mapValues { MLXArray($0.map(\.floatValue)).reshaped([1, 4, 64]).asType(.bfloat16) }
    }()

    public init(_ dir: URL, vocoderType: DType = .float32, halted: @escaping () -> Bool = { false }) throws {
        self.halted = halted
        func go() throws { if halted() { throw CaramelHalted() } }
        try go()
        Memory.cacheLimit = 64 << 20
        tokenizer = try CaramelTokenizer(dir.appendingPathComponent("tokenizer.json"))
        voices = try loadArrays(url: dir.appendingPathComponent("voices.safetensors"))
        w = try CaramelWeights(dir.appendingPathComponent("model.safetensors"))
        try go()
        let long = CaramelRope(headDim: 128, theta: 10000, factor: Self.ropeFactor, length: 2048)
        let local = CaramelRope(headDim: 128, theta: 10000, factor: Self.ropeFactor, length: 64)
        base = CaramelStack(w, "base_lm", layers: 14, eps: 1e-5, rope: long)
        residual = CaramelStack(w, "residual_lm", layers: 4, eps: 1e-5, rope: nil)
        encoder = CaramelStack(w, "feat_encoder.encoder", layers: 12, eps: 1e-5, rope: local)
        decoder = CaramelStack(w, "estimator.decoder", layers: 12, eps: 1e-5, rope: local)
        embed = w.lin("base_lm.embed_tokens")
        encToLM = w.lin("enc_to_lm_proj"); lmToDit = w.lin("lm_to_dit_proj"); resToDit = w.lin("res_to_dit_proj")
        fusion = w.lin("fusion_concat_proj"); stopProj = w.lin("stop_proj"); stopHead = w.lin("stop_head")
        fsqIn = w.lin("fsq_layer.in_proj"); fsqOut = w.lin("fsq_layer.out_proj"); fIn = w.lin("feat_encoder.in_proj")
        eIn = w.lin("estimator.in_proj"); eCond = w.lin("estimator.cond_proj"); eOut = w.lin("estimator.out_proj")
        try go()
        vocoder = try CaramelVocoder(dir.appendingPathComponent("vocoder.safetensors"), type: vocoderType)
        try go()
        flowStep = compile(inputs: [], outputs: [], shapeless: false) { [unowned self] (a: [MLXArray]) -> [MLXArray] in
            [self.flow(a[0], a[1], a[2], a[3], a[4], a[5])]
        }
    }

    private func silu(_ x: MLXArray) -> MLXArray { x * sigmoid(x) }

    private func fsq(_ x: MLXArray) -> MLXArray { fsqOut(MLX.round(tanh(fsqIn(x)) * 9) / 9) }

    /// One guided step from noise towards the next 160 ms of latents.
    private func flow(_ x: MLXArray, _ mu: MLXArray, _ t: MLXArray, _ cond: MLXArray, _ ws: MLXArray, _ dt: MLXArray) -> MLXArray {
        let xp = eIn(x)
        let seq = concatenated([mu, broadcast(t, to: [2, 1, 1024]), cond, concatenated([xp, xp], axis: 0)], axis: 1)
        let vel = eOut(decoder.run(seq, causal: false).0[0..., (cond.dim(1) + mu.dim(1) + 1)...])
        let pos = vel[0..<1], neg = vel[1..<2]
        let pf = pos.asType(.float32).reshaped([-1]), nf = neg.asType(.float32).reshaped([-1])
        let st = (pf * nf).sum() / ((nf * nf).sum() + 1e-8)
        let b = neg * st.asType(pos.dtype)
        let guided = b + (ws * (pos - b).asType(.float32)).asType(pos.dtype)
        return x - dt.asType(x.dtype) * guided
    }

    private func schedule(_ n: Int) -> (MLXArray, MLXArray, MLXArray, Int) {
        if let s = schedules[n] { return s }
        let t = (0...n).map { i -> Float in
            let v = 1 - Float(i) / Float(n)
            return v + (cosf(Float.pi / 2 * v) - 1 + v)
        }
        let zero = max(1, Int(Double(n + 1) * 0.04))
        var ws = [Float](repeating: 0, count: zero)
        for i in 0..<(n - zero) {
            let u = (1 - cos(Double.pi * Double(i) / Double(max(1, n - zero - 1)))) / 2
            ws.append(Float(1.25 + (1.80 - 1.25) * u))
        }
        func sinEmb(_ v: Float) -> MLXArray {
            let f = (0..<512).map { expf(Float($0) * -Float(log(10000.0) / 511)) * 1000 * v }
            return MLXArray(f.map { sinf($0) } + f.map { cosf($0) }, [1, 1024]).asType(.bfloat16)
        }
        func mlp(_ p: String, _ x: MLXArray) -> MLXArray { w.lin("estimator.\(p).linear_2")(silu(w.lin("estimator.\(p).linear_1")(x))) }
        let dt0 = mlp("delta_time_mlp", sinEmb(0))
        let table = stacked(t.dropLast().map { mlp("time_mlp", sinEmb($0)) + dt0 }, axis: 0).expandedDimensions(axis: 2)
        let dts = MLXArray(zip(t, t.dropFirst()).map { $0 - $1 }), wa = MLXArray(ws)
        eval(table, dts, wa)
        schedules[n] = (dts, wa, table, zero)
        return schedules[n]!
    }

    private func arStep(_ cacheLen: Int) -> ([MLXArray]) -> [MLXArray] {
        if let f = arSteps[cacheLen] { return f }
        let f = compile(inputs: [], outputs: [], shapeless: false) { [unowned self] (a: [MLXArray]) -> [MLXArray] in
            let lm = a[0], pred = a[1], pos = a[2], c = a[3...], s = c.startIndex
            let stop = argMax(self.stopHead(self.silu(self.stopProj(lm))), axis: -1)
            let h = self.fIn(pred)
            let cls = broadcast(self.w("feat_encoder.special_token").reshaped([1, 1, 1024]), to: [1, 1, 1024]).asType(h.dtype)
            let emb = self.encToLM(self.encoder.run(concatenated([cls, h], axis: 1), causal: false).0[0..., ..<1])
            let idx = MLXArray(0..<Int32(cacheLen))
            let mask = which(idx .<= pos, MLXArray(Float(0)), MLXArray(Float(-1e9))).asType(.bfloat16).reshaped([1, 1, 1, -1])
            let here = (idx .== pos).reshaped([1, 1, -1, 1])
            let (n, bk, bv) = self.base.step(emb, c[s..<(s + 14)], c[(s + 14)..<(s + 28)], pos: pos, here: here, mask: mask)
            let q = self.fsq(n)
            let (r, rk, rv) = self.residual.step(self.fusion(concatenated([q, emb], axis: -1)),
                                                 c[(s + 28)..<(s + 32)], c[(s + 32)..<(s + 36)], pos: pos, here: here, mask: mask)
            return [stop, q[0..., 0], r[0..., 0]] + bk + bv + rk + rv
        }
        arSteps[cacheLen] = f
        return f
    }

    /// Speaks `text`, handing over pieces of 48 kHz mono sound as they are made. Return false to stop.
    @discardableResult
    public func speak(_ text: String, voice: String = voices[0], tone: String = "normal", steps: Int = 7, seed: UInt64 = 12,
                      chunk: Int = 2, firstChunk: Int = 1, patch: ((MLXArray) -> Void)? = nil, _ sound: ([Float]) -> Bool) -> CaramelStats {
        if halted() { return CaramelStats() }
        let t0 = DispatchTime.now().uptimeNanoseconds
        func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9 }
        var st = CaramelStats()
        Memory.peakMemory = 0
        let style = Self.tones.first { $0.0 == tone }?.1 ?? ""
        // The model has 2048 places for the voice sample, the words and the sound together, and past them the app ended.
        // The sentences come cut to size (SentenceChunker); this is only the last guard.
        let ids = Array(tokenizer.encode(style.isEmpty ? text : "(\(style))\(text)").prefix(600)) + [101]
        let bk = voices[voice + ".bk"]!, bv = voices[voice + ".bv"]!, rk = voices[voice + ".rk"]!, rv = voices[voice + ".rv"]!
        let ref = bk.dim(3), prefix = ref + ids.count
        var cap = min(4096, 6 * (ids.count - 1) + 10), len = 512
        while len < prefix + cap + 4 && len < 2048 { len *= 2 }
        cap = min(cap, max(1, len - prefix - 1))

        let tok = MLXArray(ids)
        var e = take(embed.w, tok, axis: 0)
        if let s = embed.scales {
            e = dequantized(e, scales: take(s, tok, axis: 0), biases: take(embed.biases!, tok, axis: 0), groupSize: 64, bits: 8)
        }
        let (enc, bks, bvs) = base.run(e.asType(.bfloat16).expandedDimensions(axis: 0), causal: true, past: (bk, bv), offset: ref)
        let (res, rks, rvs) = residual.run(fusion(concatenated([enc, MLXArray.zeros(like: enc)], axis: -1)), causal: true, past: (rk, rv))
        var lm = enc[0..., enc.dim(1) - 1], rs = res[0..., res.dim(1) - 1]
        var caches = (bks + bvs + rks + rvs).map { padded($0, widths: [0, 0, [0, len - prefix], 0]) }
        var cond = MLXArray.zeros([1, 4, 64], dtype: .bfloat16)
        MLXRandom.seed(seed)
        let noise = MLXRandom.normal([cap, 1, 4, 64], dtype: .bfloat16)
        let (dts, ws, ts, zero) = schedule(steps), ar = arStep(len)
        eval([lm, rs, cond, noise] + caches)
        st.prefix = now()
        vocoder.reset()

        var pending = [MLXArray]()
        func flush() -> Bool {
            if pending.isEmpty { return true }
            if halted() { return false }
            let v0 = now(), made = vocoder.decode(concatenated(pending, axis: 1))
            if halted() { return false }
            let wav = made.asArray(Float.self)
            pending = []
            let t = now()
            st.vocoder += t - v0
            if st.audio == 0 { st.firstSound = t }
            st.neededStart = max(st.neededStart, t - st.firstSound - st.audio)
            st.audio += Double(wav.count) / 48000
            return sound(wav)
        }
        for i in 0..<cap {
            if halted() { break }
            let m0 = now()
            let mu = concatenated([lmToDit(lm), resToDit(rs)], axis: -1).reshaped([1, 2, -1])
            let both = concatenated([mu, MLXArray.zeros(like: mu)], axis: 0), cp = eCond(cond), bc = concatenated([cp, cp], axis: 0)
            // The first 0.16 s is silence that is not played: without it the model more often runs on from its voice sample
            // and starts the line with a stray syllable (45 of 328 test lines against 66).
            let silent = i == 0 ? quiet[voice] : nil
            var x = silent ?? noise[i]
            if silent == nil { for j in zero..<steps { x = flowStep([x, both, ts[j], bc, ws[j], dts[j]])[0] } }
            let out = ar([lm, x, MLXArray(Int32(prefix + i))] + caches)
            lm = out[1]; rs = out[2]; caches = Array(out[3...]); cond = x
            eval([x] + out)
            if halted() { break }
            st.model += now() - m0
            patch?(x)
            if silent != nil { continue }
            pending.append(x)
            let stop = i > 2 && out[0].item(Int.self) == 1
            if pending.count == (st.audio == 0 ? firstChunk : chunk) || stop, !flush() { break }
            if stop { st.finished = true; break }
        }
        _ = flush()
        st.total = now()
        st.peakMB = Memory.peakMemory >> 20
        return st
    }
}

extension CaramelEngine {
    public func tokens(_ s: String) -> [Int32] { tokenizer.encode(s) }
}
#endif
