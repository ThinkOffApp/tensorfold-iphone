import Foundation
import simd

/// A shape made of several coloured parts, with small lights: the Christmas tree. It fits the same box as the plain
/// shapes (-0.5...0.5 on every axis), so an object's size scales it straight.
public struct HologramFigure: Sendable {
    public struct Part: Sendable {
        public let start: Int, count: Int
        public let color: HologramColor
        public var glow = false
        /// 0 matt (needles) to 1 polished (baubles).
        public var gloss: Float = 0.2
        /// The mesh's v says how much light gets there: less inside the branches than at their tips.
        public var shaded = false
    }
    /// A glow round a point; a star has rays. `phase` 0 to 1 sets when it twinkles.
    public struct Light: Sendable {
        public let position: SIMD3<Float>
        public let size: Float
        public let color: HologramColor
        public let phase: Float
        public var star = false
    }
    public var mesh = HologramMesh()
    public var parts: [Part] = []
    public var lights: [Light] = []

    mutating func part(_ color: HologramColor, glow: Bool = false, gloss: Float = 0.2, shaded: Bool = false, _ build: (inout HologramMesh) -> Void) {
        let start = mesh.indices.count
        build(&mesh)
        parts.append(Part(start: start, count: mesh.indices.count - start, color: color, glow: glow, gloss: gloss, shaded: shaded))
    }

    /// The Christmas tree: drooping rings of branches in two greens, polished baubles and warm lights winding round it,
    /// a star on top, a red and white cloth at the foot.
    public static let tree: HologramFigure = {
        var f = HologramFigure()
        let bottom: Float = -0.40, top: Float = 0.40, layers = 9
        func radius(_ t: Float) -> Float { 0.46 * pow(1 - t, 0.86) + 0.035 }
        func chance(_ i: Int) -> Float { let v = sin(Float(i) * 12.9898) * 43758.547; return v - v.rounded(.down) }

        f.part(HologramColor(0.42, 0.26, 0.15)) { $0.addCylinder(from: -0.5, to: -0.3, radius: 0.045, segments: 14) }
        for pass in 0..<2 {
            f.part(pass == 0 ? HologramColor(0.02, 0.34, 0.13) : HologramColor(0.07, 0.50, 0.16), gloss: 0.06, shaded: true) { m in
                for i in stride(from: pass, to: layers, by: 2) {
                    let t = Float(i) / Float(layers)
                    let y = bottom + (top - bottom) * t, r = radius(t), rise = (top - bottom) / Float(layers) * 2.1
                    m.addBranches(y: y, radius: r, rise: rise, points: 15 - i, turn: Float(i) * 0.61, seed: i * 31)
                }
            }
        }
        // Baubles on a spiral, one part a colour.
        let colors = [HologramColor(1, 0.26, 0.82), HologramColor(0.93, 0.11, 0.17), HologramColor(1, 0.80, 0.20),
                      HologramColor(0.97, 0.95, 1), HologramColor(0.62, 0.36, 0.95)]
        let count = 46
        func onTree(_ i: Int, _ n: Int, turns: Float, out: Float) -> SIMD3<Float> {
            let t = pow((Float(i) + 0.5) / Float(n), 1.25) * 0.93
            let a = t * turns * 2 * .pi + chance(i * 7) * 0.5
            let r = radius(t) * out
            return SIMD3(cos(a) * r, bottom + (top - bottom) * t + 0.012, sin(a) * r)
        }
        for (c, color) in colors.enumerated() {
            f.part(color, gloss: 1) { m in
                for i in stride(from: c, to: count, by: colors.count) {
                    m.addBall(onTree(i, count, turns: 6.2, out: 0.93), radius: 0.021 + 0.012 * chance(i + 3))
                }
            }
        }
        // Small lights between them.
        let bulbs = 60, warm = HologramColor(1, 0.88, 0.62)
        f.part(warm, glow: true) { m in
            for i in 0..<bulbs { m.addBall(onTree(i, bulbs, turns: -8.3, out: 0.97), radius: 0.0065, rings: 5, segments: 8) }
        }
        for i in 0..<bulbs { f.lights.append(Light(position: onTree(i, bulbs, turns: -8.3, out: 0.99), size: 0.085, color: warm, phase: chance(i * 3 + 1))) }
        // The star.
        let crown = SIMD3<Float>(0, 0.445, 0)
        f.part(HologramColor(1, 0.95, 0.72), glow: true) { $0.addStar(crown, radius: 0.055, thickness: 0.018) }
        f.lights.append(Light(position: crown, size: 0.62, color: HologramColor(1, 0.95, 0.86), phase: 0, star: true))
        // The cloth.
        f.part(HologramColor(0.86, 0.09, 0.15), gloss: 0.3) { $0.addDisc(y: -0.497, inner: 0, outer: 0.38) }
        f.part(HologramColor(0.98, 0.94, 0.96), gloss: 0.3) { $0.addDisc(y: -0.496, inner: 0.33, outer: 0.38) }
        return f
    }()
}

extension HologramMesh {
    mutating func addCylinder(from y0: Float, to y1: Float, radius r: Float, segments: Int) {
        let first = UInt32(vertexCount)
        for j in 0...segments {
            let a = Float(j) / Float(segments) * 2 * .pi, d = SIMD3<Float>(cos(a), 0, sin(a))
            _ = add(d * r + SIMD3(0, y0, 0), d)
            _ = add(d * r + SIMD3(0, y1, 0), d)
        }
        for j in 0..<UInt32(segments) { quad(first + j * 2, first + j * 2 + 2, first + j * 2 + 3, first + j * 2 + 1) }
    }

    /// One ring of drooping branches: a folded cone whose edge goes out to a tip and back between two branches.
    mutating func addBranches(y: Float, radius: Float, rise: Float, points: Int, turn: Float, seed: Int) {
        let n = points * 2
        let apex = SIMD3<Float>(0, y + rise, 0)
        func edge(_ j: Int) -> SIMD3<Float> {
            let k = (j % n + n) % n, a = Float(k) / Float(n) * 2 * .pi + turn
            let v = sin(Float(k + seed) * 78.233) * 43758.547, jitter = (v - v.rounded(.down)) * 0.12
            let tip = k % 2 == 0
            let r = radius * (tip ? 1 - jitter : 0.70)
            return SIMD3(cos(a) * r, y - (tip ? radius * 0.16 : -radius * 0.05), sin(a) * r)
        }
        func waist(_ j: Int) -> SIMD3<Float> {   // half way in, a little raised: the branch bends
            let e = edge(j)
            return SIMD3(e.x * 0.5, y + rise * 0.44 + (j % 2 == 0 ? 0.012 : -0.006), e.z * 0.5)
        }
        for j in 0..<n {
            let a = edge(j), b = edge(j + 1), c = waist(j), d = waist(j + 1)
            let tipA: Float = j % 2 == 0 ? 1 : 0.62, tipB: Float = j % 2 == 0 ? 0.62 : 1
            for (p, q, s, lp, lq, ls) in [(a, b, d, tipA, tipB, Float(0.42)), (a, d, c, tipA, 0.42, 0.42), (c, d, apex, 0.42, 0.42, 0.2)] {
                var nn = simd_cross(q - p, s - p)
                if nn.y < 0 { nn = -nn }
                indices += [add(p, nn, 0, lp), add(q, nn, 0, lq), add(s, nn, 0, ls)]
            }
        }
    }

    mutating func addBall(_ c: SIMD3<Float>, radius: Float, rings: Int = 9, segments: Int = 14) {
        let first = UInt32(vertexCount), row = UInt32(segments + 1)
        for i in 0...rings {
            let t = Float(i) / Float(rings) * .pi
            for j in 0...segments {
                let p = Float(j) / Float(segments) * 2 * .pi
                let n = SIMD3<Float>(sin(t) * cos(p), cos(t), sin(t) * sin(p))
                _ = add(c + n * radius, n)
            }
        }
        for i in 0..<UInt32(rings) {
            for j in 0..<UInt32(segments) {
                quad(first + i * row + j, first + (i + 1) * row + j, first + (i + 1) * row + j + 1, first + i * row + j + 1)
            }
        }
    }

    /// A five-pointed star standing upright, thickest in the middle.
    mutating func addStar(_ c: SIMD3<Float>, radius: Float, thickness: Float) {
        func edge(_ k: Int) -> SIMD3<Float> {
            let a = Float(k) / 10 * 2 * .pi + .pi / 2, r = k % 2 == 0 ? radius : radius * 0.42
            return c + SIMD3(cos(a) * r, sin(a) * r, 0)
        }
        for side in [Float(1), -1] {
            let mid = c + SIMD3(0, 0, thickness * side)
            for k in 0..<10 {
                let p = edge(k), q = edge(k + 1)
                let n = simd_cross(q - p, mid - p) * side
                indices += [add(p, n), add(q, n), add(mid, n)]
            }
        }
    }

    mutating func addDisc(y: Float, inner: Float, outer: Float, segments: Int = 48) {
        let up = SIMD3<Float>(0, 1, 0), first = UInt32(vertexCount)
        for j in 0...segments {
            let a = Float(j) / Float(segments) * 2 * .pi, d = SIMD3<Float>(cos(a), 0, sin(a))
            _ = add(d * inner + SIMD3(0, y, 0), up)
            _ = add(d * outer + SIMD3(0, y, 0), up)
        }
        for j in 0..<UInt32(segments) { quad(first + j * 2, first + j * 2 + 1, first + j * 2 + 3, first + j * 2 + 2) }
    }
}

/// How a scene is made to fill the stage: scaled and moved so that it stands in the middle of the floor, up to one
/// "show unit" tall and `radius` wide from the middle line. The model writes scenes of any size; a cat a third of the
/// stage high was 15 mm tall in the fold.
public struct HologramFit: Equatable, Sendable {
    public static let height: Float = 1, radius: Float = 0.52
    public var scale: Float
    public var offset: SIMD3<Float>
    /// The content's reach round the middle line after scaling: the ring of light goes round it.
    public var footprint: Float

    public init(lo: SIMD3<Float>, hi: SIMD3<Float>, reach: Float? = nil) {
        let size = simd_max(hi - lo, SIMD3(repeating: 0.01))
        let r = max(reach ?? 0.5 * max(size.x, size.z), 0.01)
        scale = min(Self.height / size.y, Self.radius / r, 8)
        offset = SIMD3(-(lo.x + hi.x) / 2, -lo.y, -(lo.z + hi.z) / 2) * scale
        footprint = r * scale
    }

    public init(_ scene: HologramScene) {
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for o in scene.objects {
            var m = HologramMesh.modelMatrix(o, time: 0)
            if o.kind == .text { m = m * HologramMesh.scale(SIMD3(max(1, Float(o.text.count) * 0.55), 1, 0.02)) }
            for i in 0..<8 {
                let c = m * SIMD4(i & 1 == 0 ? -0.5 : 0.5, i & 2 == 0 ? -0.5 : 0.5, i & 4 == 0 ? -0.5 : 0.5, 1)
                var p = SIMD3(c.x, c.y, c.z)
                lo = simd_min(lo, p); hi = simd_max(hi, p)
                if o.bob > 0 { p.y += o.bob; hi = simd_max(hi, p) }
                if o.orbit != 0 {   // it goes all the way round
                    let r = hypot(p.x, p.z)
                    lo = simd_min(lo, SIMD3(-r, p.y, -r)); hi = simd_max(hi, SIMD3(r, p.y, r))
                }
            }
        }
        if scene.objects.isEmpty { lo = .zero; hi = SIMD3(repeating: 1) }
        // Turning scenes sweep their corner: take the furthest reach of any shape's middle plus its own half width.
        self.init(lo: lo, hi: hi)
    }

    public var matrix: simd_float4x4 { HologramMesh.translation(offset) * HologramMesh.scale(SIMD3(repeating: scale)) }
}
