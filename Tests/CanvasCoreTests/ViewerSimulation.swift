import Foundation
import simd
#if canImport(XCTest)
@testable import CanvasCore
#endif

/// A viewer who moves in front of a half folded phone, the camera's pictures of them (24 a second, noisy, told late) and
/// what is drawn 60 times a second. Everything here is made up on the Mac: no picture, no phone.
struct Simulation {
    static let degree = Float.pi / 180
    static let open = FoldStage(hingeDegrees: 100)
    static let lensOnGlass = SIMD2<Float>(0.93, 0.05)

    /// Cut by the edge, the distance is not known.
    enum Find { case eyes, box, eyesCut, boxCut }

    var name: String
    var seconds = 8.0, from = 2.0, rate = 24.0
    /// From the picture to its point being told, and how much that varies.
    var late = 0.06, varies = 0.012
    /// Noise of the direction in radians, and of the distance as a share.
    var way: Float = 0.0035, far: Float = 0.05
    var eye: (Double) -> SIMD3<Float>
    var find: (Double) -> Find? = { _ in .eyes }
    /// How far the box sees the eyes from where they are, in radians.
    var boxOff = SIMD2<Float>(0.02, -0.015)
    /// The lens finds this one instead.
    var other: (Double) -> SIMD3<Float>? = { _ in nil }
    var hinge: (Double) -> Float = { _ in 100 }
    /// The hinge as it is told, when that is not how it is.
    var told: ((Double) -> Float)? = nil
    /// The lens's place as it is told.
    var lens: (Double) -> SIMD2<Float> = { _ in lensOnGlass }
    var light = false

    init(_ name: String, _ change: (inout Simulation) -> Void = { _ in }, eye: @escaping (Double) -> SIMD3<Float>) {
        self.name = name; self.eye = eye; change(&self)
    }

    /// A place by its angles from the scene (degrees) and its distance.
    static func place(_ side: Float, _ up: Float = 38, _ far: Float = 0.5) -> SIMD3<Float> {
        open.sceneOrigin + SIMD3(sin(side * degree) * cos(up * degree), sin(up * degree), cos(side * degree) * cos(up * degree)) * far
    }
    static func sway(_ by: Float, _ hz: Double, up: Float = 38, far: Float = 0.5) -> (Double) -> SIMD3<Float> {
        { place(by * Float(sin(2 * .pi * hz * $0)), up, far) }
    }
    static func ease(_ t: Double, _ start: Double, _ takes: Double) -> Float { let u = Float(min(max((t - start) / takes, 0), 1)); return u * u * (3 - 2 * u) }

    /// Where the top of a 65 mm figure is drawn on the wall for an eye, in millimetres.
    static func glass(_ stage: FoldStage, _ eye: SIMD3<Float>) -> SIMD2<Float> {
        let top = stage.sceneOrigin + SIMD3(0, 0.065, 0), n = stage.wallNormal
        let d = top - eye, p = eye + d * (-simd_dot(n, eye) / min(simd_dot(n, d), -1e-4))
        return SIMD2(p.x, simd_dot(p, stage.wallUp)) * 1000
    }

    struct Result {
        /// The biggest step of the drawn eye in one screen picture, and how far that is beyond the viewer's own, in mm.
        var step: Float = 0, beyond: Float = 0
        /// The biggest change of the drawn eye's speed from one screen picture to the next, in mm per picture.
        var jerk: Float = 0
        /// On the glass, in mm: the biggest step, the biggest error, the usual (rms) error, and for one who sits still how
        /// much the picture trembles (rms step) and wanders (from end to end).
        var glassStep: Float = 0, error: Float = 0, usual: Float = 0, tremble: Float = 0, wander: Float = 0
        var lag = 0.0
        /// Seconds the drawing stood while the viewer moved.
        var stood = 0.0
        var drawn: [SIMD3<Float>] = []
        var line: String {
            String(format: "step %5.1f (beyond own %5.1f) jerk %5.1f mm | glass step %5.2f error %5.1f usual %4.1f tremble %.3f wander %.2f mm | lag %3.0f ms, stood %.2f s",
                   step, beyond, jerk, glassStep, error, usual, tremble, wander, lag * 1000, stood)
        }
    }

    struct Picture { var time: Double, told: Double, point: SIMD3<Float>, find: Find, byBox: SIMD3<Float>, side: Float }

    func pictures() -> [Picture] {
        var rng = Dice(17), all: [Picture] = [], free = 0.0
        for k in 0..<Int(seconds * rate) {
            let t = Double(k) / rate + 0.003, work = late + varies * Double(rng.flat() * 2 - 1)
            let nx = rng.bell(), ny = rng.bell(), nf = rng.bell(), bx = rng.bell(), by = rng.bell()
            guard let f = find(t), t + 0.02 > free else { continue }
            let stage = FoldStage(hingeDegrees: hinge(t)), wall = stage.wallPanel
            let d = (other(t) ?? eye(t)) - stage.onWall(x: Self.lensOnGlass.x, y: Self.lensOnGlass.y)
            let p = SIMD3(simd_dot(d, wall.right), simd_dot(d, wall.up), simd_dot(d, wall.normal)), l = simd_length(p)
            func turned(_ x: Float, _ y: Float, _ far: Float) -> SIMD3<Float> { simd_normalize(SIMD3(p.x / p.z + x, p.y / p.z + y, 1)) * far }
            let box = turned(boxOff.x + bx * 0.008, boxOff.y + by * 0.008, l)
            let point: SIMD3<Float>
            switch f {
            case .eyes: point = turned(nx * way, ny * way, l * (1 + nf * far))
            case .eyesCut: point = turned(nx * way * 4, ny * way * 4, l * 1.4)
            case .box, .boxCut: point = turned(boxOff.x + bx * 0.008, boxOff.y + by * 0.008, l * 1.2)
            }
            all.append(Picture(time: t, told: t + work, point: light ? simd_normalize(point) * 0.5 : point, find: f, byBox: box, side: f == .eyesCut || f == .boxCut ? 0.02 : 0.3))
            free = t + work - 0.02
        }
        return all
    }

    /// `viewer` is asked once for each screen picture, with the camera's pictures told since the last one. It says the eye and
    /// the fold it draws for.
    func run(_ viewer: (_ new: [Picture], _ lens: SIMD2<Float>, _ hinge: Float, _ time: Double) -> (eye: SIMD3<Float>, stage: FoldStage)) -> Result {
        let all = pictures(), n = Int(seconds * 60)
        var r = Result(), i = 0, truth: [SIMD3<Float>] = [], tips: [SIMD2<Float>] = [], errors: [Float] = []
        for f in 0..<n {
            let t = Double(f) / 60, first = i
            while i < all.count, all[i].told <= t { i += 1 }
            let (e, shown) = viewer(Array(all[first..<i]), lens(t), (told ?? hinge)(t), t), real = eye(t), stage = FoldStage(hingeDegrees: hinge(t))
            let tip = Self.glass(shown, e)
            if let old = r.drawn.last, t > from {
                let step = simd_distance(e, old) * 1000, own = simd_distance(real, truth[f - 1]) * 1000
                r.step = max(r.step, step); r.beyond = max(r.beyond, step - own)
                if f > 1 { r.jerk = max(r.jerk, simd_distance(e - old, old - r.drawn[f - 2]) * 1000) }
                r.glassStep = max(r.glassStep, simd_distance(tip, tips[f - 1]))
                errors.append(simd_distance(tip, Self.glass(stage, real)))
                if own > 1, step < own * 0.15 { r.stood += 1.0 / 60 }
            }
            r.drawn.append(e); truth.append(real); tips.append(tip)
        }
        r.error = errors.max() ?? 0
        r.usual = (errors.reduce(0) { $0 + $1 * $1 } / Float(max(errors.count, 1))).squareRoot()
        let still = tips[min(Int(from * 60) + 1, n - 1)...]
        r.tremble = (zip(still, still.dropFirst()).reduce(0) { $0 + simd_distance_squared($1.0, $1.1) } / Float(max(still.count - 1, 1))).squareRoot()
        r.wander = simd_distance(still.reduce(SIMD2(repeating: .infinity)) { simd_min($0, $1) }, still.reduce(SIMD2(repeating: -.infinity)) { simd_max($0, $1) })
        var best = Float.infinity
        for shift in 0...100 {
            let q = Double(shift) / 5; var sum: Float = 0   // in screen pictures
            for f in Int(from * 60)..<n {
                let a = Double(f) - q, k = Int(a), b = Float(a - Double(k))
                sum += simd_distance_squared(truth[k] * (1 - b) + truth[min(k + 1, n - 1)] * b, r.drawn[f])
            }
            if sum < best { best = sum; r.lag = q / 60 }
        }
        return r
    }

    struct Dice: RandomNumberGenerator {
        var s: UInt64
        init(_ seed: UInt64) { s = seed }
        mutating func next() -> UInt64 {
            s &+= 0x9E3779B97F4A7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func flat() -> Float { Float(next() >> 40) / Float(1 << 24) }
        mutating func bell() -> Float { (-2 * log(max(flat(), 1e-7))).squareRoot() * cos(2 * .pi * flat()) }
    }

    /// Starts and stops as people do: rests, then goes to another place at a peak speed out of `quick` (metres a second).
    static func starts(_ seed: UInt64, _ quick: ClosedRange<Float>, seconds: Double = 8) -> Simulation {
        var dice = Dice(seed), t = 1.0, at = SIMD2<Float>(0, 38), moves: [(from: Double, takes: Double, a: SIMD2<Float>, b: SIMD2<Float>)] = []
        while t < seconds {
            let to = SIMD2(dice.flat() * 56 - 28, 26 + dice.flat() * 26), long = simd_distance(place(at.x, at.y), place(to.x, to.y))
            let peak = quick.lowerBound + (quick.upperBound - quick.lowerBound) * dice.flat(), takes = Double(1.875 * long / peak)
            moves.append((t, takes, at, to))
            t += takes + Double(dice.flat()) * 0.8; at = to
        }
        return Simulation("starts and stops \(seed), \(quick) m/s", { $0.seconds = seconds }) { now in
            guard let m = moves.last(where: { $0.from <= now }) else { return place(0) }
            let u = Float(min((now - m.from) / m.takes, 1)), s = u * u * u * (10 + u * (6 * u - 15)), p = m.a + (m.b - m.a) * s
            return place(p.x, p.y)
        }
    }

    // MARK: What people do in front of it

    static let still = Simulation("sits still", eye: { _ in place(12) })
    static let stillDark = Simulation("sits still, dark room (noise 9 mrad, 15 %)", { $0.way = 0.009; $0.far = 0.15 }, eye: { _ in place(12) })
    static let stillFar = Simulation("sits still at 1.3 m", { $0.far = 0.08 }, eye: { _ in place(5, 20, 1.3) })
    static let slow = Simulation("walks slowly round it (16 degrees a second)", eye: sway(25, 0.1))
    static let ordinary = Simulation("an ordinary head: 25 degrees to each side in 3.3 s", eye: sway(25, 0.3))
    static let quick = Simulation("quick: 25 degrees to each side in 1.7 s", eye: sway(25, 0.6))
    static let farOff = Simulation("ordinary, from 1.3 m", eye: sway(20, 0.3, up: 20, far: 1.3))
    static let leanIn = Simulation("quick lean of 25 degrees in 0.4 s, then stops", { $0.seconds = 5 }, eye: { place(-5 + 25 * ease($0, 2.5, 0.4)) })
    static let shake = Simulation("shakes: 4 degrees, 2 times a second", eye: sway(4, 2))
    static func gap(_ s: Double) -> Simulation { Simulation("ordinary head, lost for \(s) s in the middle of it", { $0.find = { $0 > 3.2 && $0 < 3.2 + s ? nil : .eyes } }, eye: sway(25, 0.3)) }
    static let third = Simulation("ordinary head, every third picture without a face", { $0.find = { Int($0 * 24) % 3 == 0 ? nil : .eyes } }, eye: sway(25, 0.3))
    static let edge = Simulation("out over the edge at 30 degrees and back, 40 to each side", { s in
        s.seconds = 16
        s.find = { t in let a = abs(40 * sin(2 * Double.pi * 0.15 * t)); return a > 30 ? nil : a > 27 ? .eyesCut : .eyes }
    }, eye: sway(40, 0.15))
    static let wrong = Simulation("a wrong find for 0.2 s, 20 cm away", { $0.other = { $0 > 3.5 && $0 < 3.7 ? place(35, 25) : nil } }, eye: { _ in place(12) })
    static let wrongMoving = Simulation("a wrong find for 0.2 s while moving", { $0.other = { $0 > 3.2 && $0 < 3.4 ? place(-30, 25) : nil } }, eye: sway(25, 0.3))
    static let behind = Simulation("somebody behind is found for 0.6 s while the viewer turns away", { $0.other = { $0 > 3.5 && $0 < 4.1 ? place(-12, 25, 1.4) : nil } }, eye: { _ in place(12) })
    static let boxes = Simulation("eyes and box by turns, half a second each", { $0.find = { Int($0 * 2) % 2 == 0 ? .eyes : .box } }, eye: { _ in place(12) })
    static let boxesMoving = Simulation("eyes and box by turns, ordinary head", { $0.find = { Int($0 * 2) % 2 == 0 ? .eyes : .box } }, eye: sway(25, 0.3))
    static let tremblingHinge = Simulation("hinge told 1 degree up and down", { $0.told = { 100 + (Int($0 * 30) % 2 == 0 ? 0.5 : -0.5) } }, eye: { _ in place(12) })
    static let steppingHinge = Simulation("hinge told in steps of 3 degrees", { $0.told = { 100 + (Int($0) % 2 == 0 ? 1.5 : -1.5) } }, eye: { _ in place(12) })
    static let wobble = Simulation("the wall really wobbles 3 degrees, 1.5 times a second", { $0.hinge = { 98 + 3 * Float(sin(2 * .pi * 1.5 * $0)) } }, eye: { _ in place(12) })
    static let turning = Simulation("the wall is really turned from 100 to 85 and back, 30 degrees a second", { $0.hinge = { t in
        let u = Float((t / 0.5).truncatingRemainder(dividingBy: 4)); return 100 - 15 * (u < 1 ? u : u < 2 ? 1 : u < 3 ? 3 - u : 0) } }, eye: { _ in place(12) })
    static let relayout = Simulation("the lens's place told anew each second (93, 84 %)", { $0.lens = { Int($0) % 2 == 0 ? SIMD2(0.93, 0.05) : SIMD2(0.84, 0.04) } }, eye: { _ in place(12) })
    static let filmed = Simulation("a filming camera's light, quick: 30 degrees to each side in 2 s", { $0.light = true; $0.rate = 30; $0.late = 0.02; $0.varies = 0.004; $0.way = 0.001; $0.far = 0 },
                                   eye: { let e = sway(30, 0.5)($0), l = open.onWall(x: lensOnGlass.x, y: lensOnGlass.y); return l + simd_normalize(e - l) * 0.5 })

    static let filmedFast = Simulation("a filming camera's light, very quick: 35 degrees to each side in 1.2 s", { $0.light = true; $0.rate = 30; $0.late = 0.02; $0.varies = 0.004; $0.way = 0.001; $0.far = 0 },
                                       eye: { let e = sway(35, 0.8)($0), l = open.onWall(x: lensOnGlass.x, y: lensOnGlass.y); return l + simd_normalize(e - l) * 0.5 })
    static let filmedLost = Simulation("a filming camera's light, hidden for 0.4 s on its way", { $0.light = true; $0.rate = 30; $0.late = 0.02; $0.varies = 0.004; $0.way = 0.001; $0.far = 0; $0.find = { $0 > 3.2 && $0 < 3.6 ? nil : .eyes } },
                                       eye: { let e = sway(30, 0.3)($0), l = open.onWall(x: lensOnGlass.x, y: lensOnGlass.y); return l + simd_normalize(e - l) * 0.5 })

    static let all = [still, stillDark, stillFar, slow, ordinary, quick, farOff, leanIn, shake, gap(0.1), gap(0.2), gap(0.3), gap(0.5), gap(1), third, edge, wrong, wrongMoving,
                      behind, boxes, boxesMoving, tremblingHinge, steppingHinge, wobble, turning, relayout, filmed, filmedFast, filmedLost]
}
