import Foundation
import simd

/// What one camera picture says about the viewer. Each picture is told once, with the time it was taken, not the time the
/// work on it was done.
public struct Sight: Sendable, Equatable {
    /// `eyes`: both eyes measured. `box`: only the face was found, the eyes are where they usually are in it. `native`:
    /// ARKit's own face. `light`: the torch of a filming camera, whose direction is exact and whose distance is not known.
    public enum Kind: String, Sendable, CaseIterable { case eyes, box, native, light }
    /// From the lens: the viewer's right, up, and out of the glass toward them, in metres.
    public var point: SIMD3<Float>
    public var time: Double
    public var kind: Kind
    /// The shortest way to the picture's edge, as a share of its shorter side.
    public var side: Float
    /// False when the distance in `point` is only the last one known: an eye or the box is cut by the picture's edge.
    public var farKnown: Bool
    /// Where the face's box alone would have put the eyes, when both were measured: so a change to the box is not seen.
    public var byBox: SIMD3<Float>?
    /// The quarter turns that stood the picture up; nil when the point does not depend on them (ARKit's own face).
    public var quarter: Int?

    public init(point: SIMD3<Float>, time: Double, kind: Kind = .eyes, side: Float = 0.5, farKnown: Bool = true, byBox: SIMD3<Float>? = nil, quarter: Int? = nil) {
        self.point = point; self.time = time; self.kind = kind; self.side = side; self.farKnown = farKnown; self.byBox = byBox; self.quarter = quarter
    }

    /// As if the picture had been stood up by `q` quarter turns: one taken just before the screen turned.
    public func stood(by q: Int?) -> Sight {
        guard let q, let quarter, q != quarter else { return self }
        var s = self
        s.point = Self.turned(point, by: q - quarter); s.byBox = byBox.map { Self.turned($0, by: q - quarter) }; s.quarter = q
        return s
    }

    /// The same place from the lens when the picture is stood up by `quarters` more.
    static func turned(_ p: SIMD3<Float>, by quarters: Int) -> SIMD3<Float> {
        let t = FaceTurn.turned(SIMD2(p.x, p.y), -quarters)   // the picture is mirrored against the viewer's right
        return SIMD3(t.x, t.y, p.z)
    }
    var isUsable: Bool { point.x.isFinite && point.y.isFinite && point.z.isFinite && point.z > 0.05 && time.isFinite }
}

/// Where the lens is and which way it looks, in the axes the path is kept in.
public struct LensPose: Sendable, Equatable {
    public var at = SIMD3<Float>.zero, right = SIMD3<Float>(1, 0, 0), up = SIMD3<Float>(0, 1, 0), out = SIMD3<Float>(0, 0, 1)
    public init() {}
    public init(at: SIMD3<Float>, wall: PanelQuad) { self.at = at; right = wall.right; up = wall.up; out = wall.normal }
    var turn: simd_float3x3 { simd_float3x3(right, up, out) }
    func placed(_ p: SIMD3<Float>) -> SIMD3<Float> { at + turn * p }
    func seen(_ p: SIMD3<Float>) -> SIMD3<Float> { turn.transpose * (p - at) }
    static func between(_ a: LensPose, _ b: LensPose, _ share: Float) -> LensPose {
        var r = LensPose()
        r.at = a.at + (b.at - a.at) * share
        r.right = simd_normalize(a.right + (b.right - a.right) * share)
        let up = a.up + (b.up - a.up) * share
        r.up = simd_normalize(up - r.right * simd_dot(up, r.right))
        r.out = simd_cross(r.right, r.up)
        return r
    }
}

/// The viewer as a thing that has a place and a speed. A head, or a camera in a hand, cannot be somewhere else from one
/// moment to the next: it goes on as it went, and only as much force as a neck or an arm has changes that. Every picture
/// corrects this path by as much as the picture can be trusted (a Kalman filter: direction measured well, distance badly);
/// what is drawn is the path at the moment of drawing. Both the flat view and the fold use this one.
///
/// A picture that does not fit is left out. Several that agree with each other, for longer the less they fit, are the
/// viewer at another place, and then the view glides there.
public struct ViewerPath: Sendable {
    public enum Verdict: Sendable { case taken, refused, moved }

    /// How much one kind of find is trusted: direction in radians, distance as a share of itself.
    static func noise(_ s: Sight) -> (way: Double, far: Double) {
        var n: (way: Double, far: Double)
        switch s.kind {
        case .eyes: n = (0.0035, 0.10)
        case .native: n = (0.002, 0.05)
        case .box: n = (0.012, 0.35)
        case .light: n = (0.001, 0.03)
        }
        // Where the picture cuts the face the finder guesses.
        if s.kind != .light, s.side < 0.06 { n.way *= 1 + 5 * Double(min(max((0.06 - s.side) / 0.06, 0), 1)) }
        return n
    }

    /// What a body can do: the change of speed in m/s², and the speed it may have got meanwhile. An arm with a camera is quicker.
    /// `push`, `catching`: the change of speed and the speed with which the drawing works off a correction. `jolt`: how much
    /// the speed of what is drawn may change at all.
    struct Body {
        var force: Double, speed: Double, push: Double, catching: Double, jolt: Double
        static let head = Body(force: 20, speed: 2, push: 8, catching: 0.8, jolt: 21), camera = Body(force: 40, speed: 4, push: 12, catching: 1.2, jolt: 36)
    }
    var body = Body.head
    /// Without a picture it goes on at full speed this long, then slows down.
    static let sure = 0.12, slowing = 0.16
    /// ... and gets no further than this share of its distance.
    static let furthest = 0.16

    // Place and speed at the time of the last picture that counted, and how sure they are.
    private(set) var place = SIMD3<Double>.zero, speed = SIMD3<Double>.zero
    private var pp = simd_double3x3(), pv = simd_double3x3(), vv = simd_double3x3()
    private(set) var time = 0.0
    public private(set) var known = false
    /// 0 for one who sits still, 1 for one who moves: a still viewer is averaged over more pictures.
    private var stir = 0.0, lean = SIMD2<Double>.zero
    /// Where another kind of find sees the same viewer, against the eyes: right and up as seen from the lens, in radians.
    private var offset = (way: SIMD2<Double>.zero, unsure: ViewerPath.offsetUnsure)
    private static let offsetUnsure = 0.0012
    private var lastEyes = -1.0
    /// How much further away the box makes the viewer than the eyes did (a logarithm; in the dark it is drawn narrower), told
    /// from the first boxes after them.
    private var boxFar = (off: 0.0, count: 0)
    /// What has been left out lately and agrees with itself. `far`: its distances added up, and how many were measured.
    private struct Rival { var first: SIMD3<Double>, place: SIMD3<Double>, since: Double, time: Double, count = 1, honest: Bool, far = 0.0, measured = 0 }
    private var rival: Rival?
    /// How noisy the pictures' directions really are, against what `noise` says: a dark room is worse than a bright one.
    /// Told from how three places in a row leave a straight line.
    private var rough = 1.0, trail: [SIMD3<Double>] = []
    /// Pictures left out since the last one that counted, and where the lens was then.
    public private(set) var refused = 0
    private var from = SIMD3<Double>.zero

    // What is drawn.
    private var shownPlace = SIMD3<Double>.zero, shownSpeed = SIMD3<Double>.zero, shownAt: Double?

    public init() {}

    // MARK: A picture

    @discardableResult
    public mutating func see(_ sight: Sight, from lens: LensPose = LensPose()) -> Verdict {
        guard sight.isUsable else { return .refused }
        var trust = Self.noise(sight)
        trust.way *= rough
        let ahead = SIMD3<Double>(sight.point), far = simd_length(ahead)
        var way = ahead / far
        // The camera's own right and up across its line of sight to the viewer.
        let side = simd_normalize(simd_cross(SIMD3(0, 1, 0), way)), over = simd_cross(way, side)
        if sight.kind == .box { way = simd_normalize(way + side * offset.way.x + over * offset.way.y) }
        let turn = simd_double3x3(SIMD3<Double>(lens.right), SIMD3<Double>(lens.up), SIMD3<Double>(lens.out)), at = SIMD3<Double>(lens.at)
        let d = turn * way
        guard known else { begin(at + d * far, d, far, trust, sight.time); from = at; if sight.kind == .eyes { lastEyes = sight.time }; return .moved }
        let dt = sight.time - time
        guard dt > 1e-4 else { return .refused }

        let guess = coasted(dt).place, reachNow = max(simd_dot(guess - at, d), 0.1)
        var distance = sight.farKnown ? far : reachNow
        if sight.kind == .box, sight.farKnown {
            let off = log(far / reachNow)
            if sight.time - lastEyes < 0.6 { boxFar.count += 1; boxFar.off += (off - boxFar.off) / Double(boxFar.count) }
            distance = far / exp(boxFar.off)
        }
        let across = matrix_identity_double3x3 - outer(d, d), along = outer(d, d)
        let sWay = trust.way * reachNow, sFar = (sight.farKnown ? trust.far : 1) * reachNow
        let R = across * (sWay * sWay) + along * (sFar * sFar)
        var y = at + d * distance - guess
        let yAcross = across * y

        // First as if the viewer sat still. A difference that keeps its side is movement, not noise.
        stir *= exp(-dt / 0.12)
        var P = grown(dt, across, along, stir)
        let calm = (trace(across * P.pp * across) / 2 + sWay * sWay).squareRoot()
        let e = SIMD2(simd_dot(yAcross, turn * side), simd_dot(yAcross, turn * over)), far1 = simd_length(e) / calm
        // One picture alone, however far off, does not make them move at full.
        let felt = lean + (e / calm * min(1, 5 / max(far1, 1e-6)) - lean) * 0.5
        let moves = Self.ramp((simd_length(felt) - 1.7) / 1.5)
        if moves > stir { P = grown(dt, across, along, moves) }
        // Found again after a gap: it says where the viewer is, not how fast. The next pictures do.
        if dt > 0.2 { P.pv = simd_double3x3(); P.vv = across * 0.16 + along * 0.02 }
        let spread = (trace(across * P.pp * across) / 2 + sWay * sWay).squareRoot()

        let miss = simd_length(yAcross), fits = 3 * calm + max(reach(min(dt, 0.07)), 0.05 * reachNow)
        // One that agrees with the picture just left out is judged with that one: waiting alone does not make it fit.
        let other = rival.map { r in sight.time - r.time < 0.5 && simd_length(across * (at + d * reachNow - r.place)) < miss * 0.5 } ?? false
        guard miss <= fits, !other else { return another(at + d * distance, miss, fits, dt, sight, d, at, far, trust, calm) }
        // The nearer to the limit, the less it counts: it may be a wrong find.
        let doubt = max(miss / (fits * 0.45), 1), Rw = R + across * (sWay * sWay * (doubt * doubt - 1) * 4)

        // A box that has not been compared with the eyes yet, just after them: the difference is the box's.
        if sight.kind == .box, sight.time - lastEyes < 0.6 {
            let take = offset.unsure / (offset.unsure + spread * spread / (reachNow * reachNow))
            offset.way -= e / reachNow * take
            offset.unsure *= 1 - take
            y -= yAcross * take
        }
        // Distance: a step far beyond what its noise explains is let in as if it were at the limit of it.
        let yAlong = simd_dot(y, d), most = 2 * (simd_dot(d, P.pp * d) + sFar * sFar).squareRoot()
        if abs(yAlong) > most { y -= d * (yAlong - (yAlong < 0 ? -most : most)) }

        let S = (P.pp + Rw).inverse, K = P.pp * S, L = P.pv.transpose * S
        let moved = coasted(dt)
        var step = K * y, kick = L * y
        // A picture that does not say how far moves the viewer across the line of sight only.
        if !sight.farKnown { step -= d * simd_dot(step, d); kick -= d * simd_dot(kick, d) }
        place = moved.place + step
        speed = moved.speed + kick
        // ... and what they went toward the lens or away from it ends soon: nothing would correct it.
        if !sight.farKnown || sight.kind == .box { speed -= d * simd_dot(speed, d) * (1 - exp(-dt / (sight.farKnown ? 0.3 : 0.15))) }
        let fastest = simd_length(speed)
        if fastest > body.speed { speed *= body.speed / fastest }
        pp = symmetric(P.pp - K * P.pp); pv = P.pv - K * P.pv; vv = symmetric(P.vv - L * P.pv)
        lean = felt
        stir = max(moves, stir)
        time = sight.time; from = at; rival = nil; refused = 0
        if sight.kind != .box, dt < 0.15 {
            trail.append(d)
            if trail.count > 3 { trail.removeFirst() }
            if trail.count == 3 {
                let bend = trail[0] + trail[2] - trail[1] * 2, own = trust.way / rough
                let now = min(simd_length_squared(bend) / 12 / (own * own), 16)
                rough = min(max((rough * rough + (now - rough * rough) * min(dt / 0.6, 0.2)).squareRoot(), 0.6), 3)
            }
        } else { trail = [] }
        switch sight.kind {
        case .eyes:
            lastEyes = sight.time; boxFar.count = 0
            if let b = sight.byBox { compare(way, SIMD3<Double>(b), side, over) }
        case .native, .light: offset.unsure = Self.offsetUnsure
        case .box: break
        }
        return .taken
    }

    private mutating func compare(_ way: SIMD3<Double>, _ box: SIMD3<Double>, _ side: SIMD3<Double>, _ over: SIMD3<Double>) {
        guard simd_length(box) > 0.05 else { return }
        let off = way - simd_normalize(box), o = SIMD2(simd_dot(off, side), simd_dot(off, over))
        guard simd_length(o) < 0.15 else { return }
        offset.unsure += 2e-6
        let take = offset.unsure / (offset.unsure + 0.012 * 0.012)
        offset.way += (o - offset.way) * take
        offset.unsure *= 1 - take
    }

    /// It does not fit. Is it the viewer who moved while they were not seen, somebody else, or nothing?
    private mutating func another(_ z: SIMD3<Double>, _ miss: Double, _ fits: Double, _ dt: Double, _ s: Sight, _ d: SIMD3<Double>, _ at: SIMD3<Double>,
                                  _ far: Double, _ trust: (way: Double, far: Double), _ calm: Double) -> Verdict {
        refused += 1
        if var r = rival, s.time - r.time < 0.5, s.time > r.time,
           simd_length((z - r.place) - d * simd_dot(z - r.place, d)) <= body.speed * 0.75 * (s.time - r.time) + 6 * trust.way * far {
            r.place = z; r.time = s.time; r.count += 1
            rival = r
        } else {
            // As far as a body gets while it was not seen, or a very sudden start.
            rival = Rival(first: z, place: z, since: s.time, time: s.time, honest: miss <= max(3 * calm + reach(dt), 2.5 * fits))
        }
        if s.farKnown, s.kind != .box { rival!.far += far; rival!.measured += 1 }
        let r = rival!, n = Double(r.measured), mean = n > 0 ? r.far / n : simd_length(z - at)
        // At a distance they cannot have reached is somebody behind them. One measure says little: all of them so far do.
        let behind = body.speed < 3 && n > 0 && mean > simd_length(place - from) * (1.35 + 2 * trust.far / n.squareRoot()) + body.speed * (r.since - time)
        // Where they can have got to, two pictures that agree are enough. Further is another place, seen steadily.
        let needs: (count: Int, seconds: Double) = behind ? (5, 1.2) : r.honest ? (2, 0) : (5, 0.3)
        guard r.count >= needs.count, s.time - r.since >= needs.seconds else { return .refused }
        let went = z - r.first
        begin(at + d * mean, d, mean, trust, s.time)
        // Somebody on the move is not at a standstill where they are found.
        if r.honest { speed = (went - d * simd_dot(went, d)) / (s.time - r.since) }
        from = at
        return .moved
    }

    private mutating func begin(_ z: SIMD3<Double>, _ d: SIMD3<Double>, _ far: Double, _ trust: (way: Double, far: Double), _ t: Double) {
        let along = outer(d, d), across = matrix_identity_double3x3 - along
        place = z; speed = .zero; time = t; known = true; trail = []; rival = nil; refused = 0; lean = .zero; stir = 1
        pp = across * pow(trust.way * far, 2) + along * pow(trust.far * far, 2)
        pv = simd_double3x3(); vv = across * 0.16 + along * 0.02
    }

    // MARK: The path

    /// Seconds of its speed a body has gone after `dt`, and how much of the speed is left.
    private func coast(_ dt: Double) -> (seconds: Double, left: Double) {
        guard dt > Self.sure else { return (max(dt, 0), 1) }
        let v = simd_length(speed), slow = min(Self.slowing, Self.furthest * max(simd_length(place - from), 0.2) / max(v, 1e-6))
        let e = exp(-(dt - Self.sure) / slow)
        return (Self.sure + slow * (1 - e), e)
    }

    private func coasted(_ dt: Double) -> (place: SIMD3<Double>, speed: SIMD3<Double>) {
        let c = coast(dt), off = place - from, r = simd_length(off), d = off / max(r, 1e-6)
        // Round the lens, not straight past it: who only goes sideways stays as far away as they are.
        let along = simd_dot(speed, d), side = speed - d * along, v = simd_length(side)
        guard r > 0.05, v > 1e-6 else { return (place + speed * c.seconds, speed * c.left) }
        let turn = min(v * c.seconds / r, 1), to = side / v, ahead = d * cos(turn) + to * sin(turn)
        return (from + ahead * max(r + along * c.seconds, 0.1), (ahead * along + (to * cos(turn) - d * sin(turn)) * v) * c.left)
    }

    /// Where the drawing goes: ahead along the path to now, but by a little less than its speed says. Who moves fast is about
    /// to stop or to turn: without this a quick lean was drawn past the place where it ended (simulated, 27 Dec 2026).
    private func goal(_ t: Double, _ within: (SIMD3<Double>) -> SIMD3<Double>) -> SIMD3<Double> {
        let dt = max(t - time, 0), h = min(dt, 0.15)
        return within(coasted(dt - h + Self.fades * (1 - exp(-h / Self.fades))).place)
    }
    private static let fades = 0.25

    /// How much less sure place and speed are after `dt`. After a gap a new place says little about the speed now.
    private func grown(_ dt: Double, _ across: simd_double3x3, _ along: simd_double3x3, _ stir: Double) -> (pp: simd_double3x3, pv: simd_double3x3, vv: simd_double3x3) {
        let c = coast(dt), f = c.seconds, g = c.left, t = min(dt, 0.4)
        let v = simd_length(across * speed), r = max(simd_length(place - from), 0.2), going = Self.ramp((v / r - 0.06) / 0.3)
        let side = 0.04 + body.force * (0.08 * going + 0.33 * stir), far = 0.24 + body.force * 0.05 * stir + 0.3 * v * v / r
        let q = across * (side * side) + along * (far * far)
        return (pp + (pv + pv.transpose) * f + vv * (f * f) + q * (t * t * t * t / 4),
                (pv + vv * f + q * (t * t * t / 2)) * g, vv * (g * g) + q * (t * t))
    }

    /// How far a body can get from its path in `dt`.
    private func reach(_ dt: Double) -> Double {
        let up = body.speed / body.force
        return dt < up ? body.force * dt * dt / 2 : body.speed * (dt - up / 2)
    }

    /// The viewer at a time, by the path alone.
    public func at(_ t: Double) -> SIMD3<Float> { SIMD3<Float>(coasted(t - time).place) }

    // MARK: Drawing

    /// Where the drawing starts from, before anybody was seen.
    mutating func startShowing(at p: SIMD3<Float>, time: Double) { shownPlace = SIMD3<Double>(p); shownSpeed = .zero; shownAt = time }
    var isShown: Bool { shownAt != nil }

    /// What is drawn runs on the path. A correction is worked off smoothly: neither the place nor the speed of what is drawn
    /// ever jumps, and it never goes further from one picture of the screen to the next than a body would.
    /// `within`: keeps a place inside what can be drawn; it is asked before the smoothing, so a limit is no jolt either.
    public mutating func show(at now: Double, within: (SIMD3<Float>) -> SIMD3<Float> = { $0 }) -> SIMD3<Float> {
        guard known else { return SIMD3<Float>(shownPlace) }
        func inside(_ p: SIMD3<Double>) -> SIMD3<Double> { SIMD3<Double>(within(SIMD3<Float>(p))) }
        guard let before = shownAt else {
            let e = 0.004
            shownPlace = goal(now, inside); shownSpeed = (goal(now + e, inside) - shownPlace) / e; shownAt = now
            return SIMD3<Float>(shownPlace)
        }
        guard now > before else { return SIMD3<Float>(shownPlace) }
        let from = max(before, now - 0.1), n = max(Int(((now - from) / 0.0021).rounded(.up)), 1), h = (now - from) / Double(n)
        var last = goal(from, inside)
        for i in 1...n {
            let to = goal(from + h * Double(i), inside), speed = (to - last) / h
            last = to
            let off = shownPlace - to, l = simd_length(off)
            // The way back to the path: quick for millimetres, at a calm pace for centimetres, slowing down in time.
            let pace = min(l * Self.quick / 2, body.catching, (body.push * l).squareRoot())
            let wanted = l > 1e-9 ? off * (-pace / l) : .zero
            var change = (wanted - (shownSpeed - speed)) * (1 - exp(-2 * Self.quick * h))
            let most = body.jolt * h, c = simd_length(change)
            if c > most { change *= most / c }
            shownSpeed += change
            shownPlace += shownSpeed * h
        }
        shownAt = now
        return SIMD3<Float>(shownPlace)
    }
    private static let quick = 42.0

    // MARK: Other axes

    /// The same viewer in other axes: the view changes between flat and fold, nobody moved.
    mutating func reframe(_ map: (SIMD3<Float>) -> SIMD3<Float>) {
        let zero = SIMD3<Double>(map(.zero))
        func go(_ v: SIMD3<Double>) -> SIMD3<Double> { SIMD3<Double>(map(SIMD3<Float>(v))) }
        let turn = simd_double3x3(go(SIMD3(1, 0, 0)) - zero, go(SIMD3(0, 1, 0)) - zero, go(SIMD3(0, 0, 1)) - zero)
        func point(_ p: SIMD3<Double>) -> SIMD3<Double> { turn * p + zero }
        func spun(_ m: simd_double3x3) -> simd_double3x3 { turn * m * turn.transpose }
        place = point(place); speed = turn * speed; from = point(from)
        pp = spun(pp); pv = spun(pv); vv = spun(vv); trail = []
        shownPlace = point(shownPlace); shownSpeed = turn * shownSpeed
        if let r = rival { rival!.first = point(r.first); rival!.place = point(r.place) }
    }

    private func outer(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> simd_double3x3 { simd_double3x3(a * b.x, a * b.y, a * b.z) }
    private func trace(_ m: simd_double3x3) -> Double { m[0][0] + m[1][1] + m[2][2] }
    private func symmetric(_ m: simd_double3x3) -> simd_double3x3 { (m + m.transpose) * 0.5 }
    static func ramp(_ x: Double) -> Double { let u = min(max(x, 0), 1); return u * u * (3 - 2 * u) }
}

/// One number that follows another without a jump in its place or its speed.
public struct Eased: Sendable {
    public private(set) var value: Float = 0
    private var speed: Float = 0, at: Double?
    public init() {}
    /// `rate`: about 2 / rate seconds behind a steady change.
    public mutating func toward(_ goal: Float, rate: Float, time: Double) -> Float {
        guard goal.isFinite else { return value }
        guard let before = at else { at = time; value = goal; return goal }
        let dt = Float(min(max(time - before, 0), 0.1)), e = exp(-rate * dt), off = value - goal, c = speed + rate * off
        value = goal + (off + c * dt) * e
        speed = (speed - rate * c * dt) * e
        at = time
        return value
    }
    public mutating func reset() { at = nil; speed = 0 }
}
