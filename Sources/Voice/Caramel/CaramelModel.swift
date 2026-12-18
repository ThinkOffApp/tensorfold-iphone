#if canImport(MLX)
import Foundation
import MLX

// Caramel 2 (Cloudy, Apache 2.0) in Swift with MLX: the same arithmetic as caramel.py, weights 16-bit or 8-bit.

struct CaramelLin {
    let w: MLXArray, scales: MLXArray?, biases: MLXArray?, bias: MLXArray?

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        var y: MLXArray
        if let scales {
            y = quantizedMM(x, w, scales: scales, biases: biases, transpose: true, groupSize: 64, bits: 8)
        } else {
            y = matmul(x, w.T)
        }
        if let bias { y = y + bias }
        return y
    }
}

final class CaramelWeights {
    private let d: [String: MLXArray]
    init(_ url: URL) throws {
        d = try loadArrays(url: url)
        eval(Array(d.values))
    }
    func callAsFunction(_ k: String) -> MLXArray {
        guard let v = d[k] else { fatalError("missing weight \(k)") }
        return v
    }
    func lin(_ p: String) -> CaramelLin {
        CaramelLin(w: self(p + ".weight"), scales: d[p + ".scales"], biases: d[p + ".biases"], bias: d[p + ".bias"])
    }
}

struct CaramelRope {
    let cos: MLXArray, sin: MLXArray

    init(headDim: Int, theta: Float, factor: [Float], length: Int) {
        let half = headDim / 2
        var c = [Float](repeating: 0, count: length * headDim), s = c
        for i in 0..<half {
            let inv = 1 / powf(theta, Float(2 * i) / Float(headDim))
            for t in 0..<length {
                let a = Float(t) * (1 / factor[i]) * inv
                let cv = cosf(a), sv = sinf(a)
                c[t * headDim + i] = cv; c[t * headDim + i + half] = cv
                s[t * headDim + i] = sv; s[t * headDim + i + half] = sv
            }
        }
        cos = MLXArray(c, [length, headDim]); sin = MLXArray(s, [length, headDim])
        eval(cos, sin)
    }
    func slice(_ length: Int, _ offset: Int) -> (MLXArray, MLXArray) {
        (cos[offset..<(offset + length)], sin[offset..<(offset + length)])
    }
    func at(_ pos: MLXArray) -> (MLXArray, MLXArray) {
        (take(cos, pos, axis: 0).reshaped([1, 1, 1, -1]), take(sin, pos, axis: 0).reshaped([1, 1, 1, -1]))
    }
}

private func rotate(_ x: MLXArray, _ r: (MLXArray, MLXArray)) -> MLXArray {
    let f = x.asType(.float32), half = x.dim(-1) / 2
    let turned = concatenated([-f[.ellipsis, half...], f[.ellipsis, ..<half]], axis: -1)
    return (f * r.0 + turned * r.1).asType(x.dtype)
}

struct CaramelBlock {
    let qkv: CaramelLin, o: CaramelLin, gateUp: CaramelLin, down: CaramelLin, n1: MLXArray, n2: MLXArray
    let heads: Int, kvHeads: Int, hd: Int, eps: Float

    init(_ w: CaramelWeights, _ p: String, heads: Int, kvHeads: Int, headDim: Int, eps: Float) {
        qkv = w.lin(p + ".self_attn.qkv_proj"); o = w.lin(p + ".self_attn.o_proj")
        gateUp = w.lin(p + ".mlp.gate_up_proj"); down = w.lin(p + ".mlp.down_proj")
        n1 = w(p + ".input_layernorm.weight"); n2 = w(p + ".post_attention_layernorm.weight")
        self.heads = heads; self.kvHeads = kvHeads; hd = headDim; self.eps = eps
    }

    private func split(_ x: MLXArray) -> (MLXArray, MLXArray, MLXArray) {
        let b = x.dim(0), l = x.dim(1), a = qkv(x), q = heads * hd, k = kvHeads * hd
        func shape(_ v: MLXArray, _ h: Int) -> MLXArray { v.reshaped([b, l, h, hd]).transposed(0, 2, 1, 3) }
        return (shape(a[.ellipsis, ..<q], heads), shape(a[.ellipsis, q..<(q + k)], kvHeads),
                shape(a[.ellipsis, (q + k)...], kvHeads))
    }
    private func finish(_ x: MLXArray, _ att: MLXArray) -> MLXArray {
        let h = x + o(att.transposed(0, 2, 1, 3).reshaped([x.dim(0), x.dim(1), heads * hd]))
        let g = gateUp(MLXFast.rmsNorm(h, weight: n2, eps: eps)), m = g.dim(-1) / 2
        let gate = g[.ellipsis, ..<m]
        return h + down(gate * sigmoid(gate) * g[.ellipsis, m...])
    }

    /// Whole sequence at once. `past` is a saved voice's keys and values.
    func run(_ x: MLXArray, _ rope: (MLXArray, MLXArray)?, causal: Bool, past: (MLXArray, MLXArray)? = nil)
        -> (MLXArray, MLXArray, MLXArray) {
        var (q, k, v) = split(MLXFast.rmsNorm(x, weight: n1, eps: eps))
        if let rope { q = rotate(q, rope); k = rotate(k, rope) }
        if let past { k = concatenated([past.0, k], axis: 2); v = concatenated([past.1, v], axis: 2) }
        let att = MLXFast.scaledDotProductAttention(
            queries: q, keys: k, values: v, scale: 1 / Float(hd).squareRoot(), mask: causal ? .causal : .none)
        return (finish(x, att), k, v)
    }

    /// One token, with fixed-size caches.
    func step(_ x: MLXArray, _ rope: (MLXArray, MLXArray)?, _ kc: MLXArray, _ vc: MLXArray, here: MLXArray, mask: MLXArray)
        -> (MLXArray, MLXArray, MLXArray) {
        var (q, k, v) = split(MLXFast.rmsNorm(x, weight: n1, eps: eps))
        if let rope { q = rotate(q, rope); k = rotate(k, rope) }
        let nk = which(here, k, kc), nv = which(here, v, vc)
        let att = MLXFast.scaledDotProductAttention(
            queries: q, keys: nk, values: nv, scale: 1 / Float(hd).squareRoot(), mask: .array(mask))
        return (finish(x, att), nk, nv)
    }
}

struct CaramelStack {
    let blocks: [CaramelBlock], norm: MLXArray, rope: CaramelRope?, eps: Float

    init(_ w: CaramelWeights, _ p: String, layers: Int, heads: Int = 16, kvHeads: Int = 2, headDim: Int = 128, eps: Float, rope: CaramelRope?) {
        blocks = (0..<layers).map { CaramelBlock(w, "\(p).layers.\($0)", heads: heads, kvHeads: kvHeads, headDim: headDim, eps: eps) }
        norm = w(p + ".norm.weight"); self.rope = rope; self.eps = eps
    }
    func run(_ input: MLXArray, causal: Bool, past: (MLXArray, MLXArray)? = nil, offset: Int = 0) -> (MLXArray, [MLXArray], [MLXArray]) {
        let r = rope?.slice(input.dim(1), offset)
        var x = input, ks = [MLXArray](), vs = [MLXArray]()
        for (i, b) in blocks.enumerated() {
            let (y, k, v) = b.run(x, r, causal: causal, past: past.map { ($0.0[i], $0.1[i]) })
            x = y; ks.append(k); vs.append(v)
        }
        return (MLXFast.rmsNorm(x, weight: norm, eps: eps), ks, vs)
    }
    func step(_ input: MLXArray, _ kc: ArraySlice<MLXArray>, _ vc: ArraySlice<MLXArray>, pos: MLXArray, here: MLXArray, mask: MLXArray)
        -> (MLXArray, [MLXArray], [MLXArray]) {
        let r = rope?.at(pos)
        var x = input, ks = [MLXArray](), vs = [MLXArray]()
        for (i, b) in blocks.enumerated() {
            let (y, k, v) = b.step(x, r, kc[kc.startIndex + i], vc[vc.startIndex + i], here: here, mask: mask)
            x = y; ks.append(k); vs.append(v)
        }
        return (MLXFast.rmsNorm(x, weight: norm, eps: eps), ks, vs)
    }
}

/// Turns latents into 48 kHz sound, a piece at a time.
final class CaramelVocoder {
    private struct Unit { let a0, w1, b1, a2, w3, b3: MLXArray; let dil: Int }
    private struct Up { let s, b, a, w, ub: MLXArray; let stride: Int, trim: Int; let units: [Unit] }
    private let in0w, in0b, in1w, in1b, outA, outW, outB: MLXArray
    private let ups: [Up]
    private let type: DType
    private var state: [String: MLXArray] = [:]

    init(_ url: URL, type: DType) throws {
        let d = try loadArrays(url: url).mapValues { $0.asType(type) }
        eval(Array(d.values))
        self.type = type
        func g(_ k: String) -> MLXArray { d[k]! }
        in0w = g("in0.w"); in0b = g("in0.b"); in1w = g("in1.w"); in1b = g("in1.b")
        outA = g("out.a"); outW = g("out.w"); outB = g("out.b")
        ups = [8, 6, 5, 2, 2, 2].enumerated().map { i, stride in
            let p = "b\(i)", pad = (stride + 1) / 2
            return Up(s: g(p + ".sr_scale"), b: g(p + ".sr_bias"), a: g(p + ".up_a"), w: g(p + ".up_w"), ub: g(p + ".up_b"),
                      stride: stride, trim: pad * 2 - stride % 2,
                      units: [1, 3, 9].enumerated().map { j, dil in
                          let r = "\(p).r\(j)"
                          return Unit(a0: g(r + ".a0"), w1: g(r + ".w1"), b1: g(r + ".b1"), a2: g(r + ".a2"),
                                      w3: g(r + ".w3"), b3: g(r + ".b3"), dil: dil)
                      })
        }
    }
    func reset() { state = [:] }

    private func snake(_ x: MLXArray, _ a: MLXArray) -> MLXArray {
        let s = sin(a * x)
        return x + s * s / (a + (type == .float32 ? 1e-9 : 1e-6))
    }
    private func causal(_ key: String, _ x: MLXArray, _ w: MLXArray, _ b: MLXArray, pad: Int, groups: Int = 1, dil: Int = 1) -> MLXArray {
        let before = state[key] ?? MLXArray.zeros([1, pad, x.dim(2)], dtype: type)
        let y = concatenated([before, x], axis: 1)
        state[key] = y[0..., (y.dim(1) - pad)...]
        return conv1d(y, w, dilation: dil, groups: groups) + b
    }
    func decode(_ latents: MLXArray) -> [Float] {
        var x = causal("in", latents.asType(type), in0w, in0b, pad: 6, groups: in0w.dim(0))
        x = conv1d(x, in1w) + in1b
        for (i, u) in ups.enumerated() {
            x = convTransposed1d(snake(x * u.s + u.b, u.a), u.w, stride: u.stride)
            if u.trim > 0 {
                let n = x.dim(1) - u.trim, tail = x[0..., n...]
                x = x[0..., ..<n]
                if let t = state["t\(i)"] { x = concatenated([x[0..., ..<u.trim] + t, x[0..., u.trim...]], axis: 1) }
                state["t\(i)"] = tail
            }
            x = x + u.ub
            for (j, r) in u.units.enumerated() {
                let y = causal("\(i).\(j)", snake(x, r.a0), r.w1, r.b1, pad: 6 * r.dil, groups: r.w1.dim(0), dil: r.dil)
                x = x + conv1d(snake(y, r.a2), r.w3) + r.b3
            }
        }
        x = tanh(causal("out", snake(x, outA), outW, outB, pad: 6)).asType(.float32).reshaped([-1])
        eval([x] + Array(state.values))
        return x.asArray(Float.self)
    }
}
#endif
