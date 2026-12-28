import Foundation
import simd

/// Which way up the camera's picture is, told from the face in it. Vision finds a face just as well on its side or upside
/// down, so trying directions until one has a face kept the first direction tried, right or wrong, and the scene then
/// moved up and down when the viewer leaned sideways, or the wrong way (tested with one photo in all eight directions,
/// 26 Dec 2026). The face itself says it: its eyes are above its mouth.
public struct FaceTurn: Sendable {
    /// Quarter turns, counterclockwise, that stand the picture up. Nil until a face was seen.
    public private(set) var quarter: Int?
    private var other = 0, run = 0

    public init() {}

    /// `up`: from the mouth to the eyes, in picture axes (x right, y up). A turn that is already known only changes when
    /// about a third of a second of faces agree on another one, so a tilted head does not flip the scene.
    public mutating func see(up: SIMD2<Float>) -> Int? {
        guard up.x.isFinite, up.y.isFinite, simd_length(up) > 1e-3 else { return quarter }
        let turns = (.pi / 2 - atan2(up.y, up.x)) / (.pi / 2)
        let near = turns.rounded()
        guard abs(turns - near) < 0.4 else { return quarter }   // halfway between two: says nothing
        let q = ((Int(near) % 4) + 4) % 4
        guard let known = quarter else { quarter = q; return q }
        if q == known { run = 0; return known }
        run = q == other ? run + 1 : 1
        other = q
        if run >= 12 { quarter = q; run = 0 }
        return quarter
    }

    public static func turned(_ p: SIMD2<Float>, _ quarter: Int) -> SIMD2<Float> {
        switch ((quarter % 4) + 4) % 4 {
        case 1: return SIMD2(-p.y, p.x)
        case 2: return -p
        case 3: return SIMD2(p.y, -p.x)
        default: return p
        }
    }
}

/// A place in a picture and a distance to a point in front of the camera: +x the viewer's right (the screen's right), +y up,
/// +z toward the viewer, in metres.
public enum EyePoint {
    /// Metres: people look, and film, from across a table too.
    public static let furthest: Float = 2.5

    /// `middle`: in pixels from the picture's middle, y up; the picture is as the camera sees, not mirrored, and stood up by
    /// `quarter` turns. `far`: metres from the lens to there. `focal` in pixels.
    public static func point(_ middle: SIMD2<Float>, far: Float, focal: Float, quarter: Int = 0) -> SIMD3<Float>? {
        guard focal > 10, far > 0, far.isFinite else { return nil }
        let m = FaceTurn.turned(middle, quarter), p = simd_normalize(SIMD3(-m.x / focal, m.y / focal, 1)) * far
        return p.x.isFinite && p.y.isFinite ? p : nil
    }

    /// Focal length in pixels from the lens's angle across the picture's long side.
    public static func focal(longSide: Float, degrees: Float) -> Float {
        longSide * 0.5 / tan(min(max(degrees, 20), 150) * .pi / 360)
    }
}

/// The viewer in front of the screen: how far they lean sideways and up from where they were when the camera first saw
/// them, as angles. Where the lens sits and how the phone is held do not matter, since only the change counts; the
/// middle follows very slowly, and faster once the viewer stays far off to a side without moving (the phone was laid on
/// the table, say). Someone who comes back after a while starts from the middle again.
public struct FlatEye: Sendable {
    /// The flat view turns a little more than the head, so it is clearly seen; in the fold it turns as the head does.
    public static let flatGain: Float = 1.5, foldGain: Float = 1
    public var gain = flatGain
    static let limit: Float = 0.95, steadyLimit: Float = 1.2
    /// A camera is followed, not a person: the middle stays where it was taken, and the view waits where it is while the
    /// camera is out of sight.
    public var steady = false { didSet { path.body = steady ? .camera : .head } }
    static let settle = 0.3, drift: Float = 30, forget = 40.0
    static let far: Float = 0.35, still: Float = 0.06, moved: Float = 0.2, stillFor = 3.0, quickDrift: Float = 2.5

    /// The viewer, in the lens's own axes.
    public internal(set) var path = ViewerPath()
    private var middle: SIMD2<Float>?
    private var first = 0.0, seen = 0, settling = false, arriving = false
    private var calm = (angle: SIMD2<Float>.zero, since: 0.0)
    private var resting: (angle: SIMD2<Float>, since: Double)?
    private var last: Double?
    private var home = HomeWay()
    /// The middle as drawn: when it is taken anew the view turns there, it does not jump.
    private var middleX = Eased(), middleY = Eased()

    public init() {}

    /// Where the viewer is now becomes straight ahead.
    public mutating func recenter() { middle = nil }

    /// The screen turned by this many quarters, and right and up with it. Nobody moved: the viewer is kept, in the new
    /// directions, and where they are becomes straight ahead.
    public mutating func turned(by quarters: Int) {
        path.reframe { Sight.turned($0, by: quarters) }
        startAnew()
    }

    /// The middle is taken where the viewer is, and what is drawn is there at once.
    private mutating func startAnew() { middle = nil; middleX.reset(); middleY.reset() }

    /// The half with the lens turned by this much against the half on the table (radians, opening positive): nobody
    /// moved, so the middle goes along.
    public mutating func lensTurned(by change: Float) { middle?.y -= change }

    /// Sideways against the whole distance, so a lens that looks up or down at the viewer gives the same angle.
    private static func angle(_ p: SIMD3<Float>) -> SIMD2<Float> { SIMD2(atan2(p.x, hypot(p.y, p.z)), atan2(p.y, p.z)) }

    /// The lean in radians, right and up positive; none while nobody was seen yet. `sights`: the camera's pictures since the
    /// last time, each once.
    public mutating func update(sights: [Sight], time: Double) -> SIMD2<Float> {
        for s in sights where s.time <= time {   // one from the future would keep all others out until then
            if home.isThere { path = ViewerPath(); path.body = steady ? .camera : .head; startAnew() }
            guard path.see(s) != .refused else { continue }
            settleMiddle(Self.angle(path.at(s.time)), s.time)
        }
        let back = home.share(lost: last.map { time - $0 }, steady: steady, time: time)
        guard path.known, last != nil else { return .zero }
        let a = Self.angle(path.show(at: time)), m = middle ?? a
        let f = (a - SIMD2(middleX.toward(m.x, rate: 14, time: time), middleY.toward(m.y, rate: 14, time: time))) * gain
        let most = steady ? Self.steadyLimit : Self.limit
        return SIMD2(tanh(f.x / most), tanh(f.y / most)) * most * (1 - back)
    }

    private mutating func settleMiddle(_ angle: SIMD2<Float>, _ time: Double) {
        let gap = last.map { time - $0 } ?? 1
        if last != nil, gap > Self.forget, !steady { middle = nil }
        if middle == nil { middle = angle; first = time; seen = 1; arriving = !steady; calm = (angle, time) }
        if resting == nil || gap > 0.4 || simd_distance(angle, resting!.angle) > (settling ? Self.moved : Self.still) { resting = (angle, time) }
        let away = simd_distance(angle, middle!) > Self.far * 0.3
        if settling, !away { settling = false }
        if !settling, simd_distance(angle, middle!) > Self.far, time - resting!.since > Self.stillFor { settling = true }
        if settling, time - resting!.since < Self.stillFor { settling = false }
        if arriving {
            if simd_distance(angle, calm.angle) > 0.03 { calm = (angle, time) }
            if time - calm.since >= 0.5 || time - first > 2.5 { arriving = false }
        }
        if arriving, time - first >= Self.settle {
            middle! += (angle - middle!) * min(Float(min(gap, 0.1)) / 0.3, 1)
        } else if time - first < Self.settle {
            seen += 1
            middle! += (angle - middle!) / Float(seen)
        } else if !steady {
            middle! += (angle - middle!) * min(Float(min(gap, 0.1)) / (settling ? Self.quickDrift : Self.drift), 1)
        }
        last = time
    }
}

/// Nobody seen for a while: the view waits where it is, then goes back to the seat it starts from, and comes out of it again
/// when they are back. Without a jump in place or speed either way.
struct HomeWay: Sendable {
    static let hold = 20.0
    private var way = Eased()
    private(set) var share: Float = 0
    /// All the way back: who comes now is somebody new.
    var isThere: Bool { share > 0.995 }

    mutating func share(lost: Double?, steady: Bool, time: Double) -> Float {
        let goes = !steady && (lost ?? 0) > Self.hold
        share = way.toward(goes ? 1 : 0, rate: goes ? 2 : 6, time: time)
        if !goes, share < 1e-4 { share = 0 }
        return share
    }
}

/// Half folded: where the eye really is over the stage, from the lens's place on the glass and what the camera measures.
/// Things standing in the fold only look solid from the place they are drawn for, so a lean from an assumed place is not
/// enough. The path is kept in the stage's axes: when the wall with the lens turns, the viewer has not moved.
public struct StageEye: Sendable {
    /// A filming camera is followed: the view waits where it is while the camera is out of sight.
    public var steady = false { didSet { path.body = steady ? .camera : .head } }
    /// The viewer, in the stage's axes.
    public internal(set) var path = ViewerPath()
    private var last: Double?
    private var home = HomeWay()
    /// Where the lens was in the last half second: a picture is some hundredths old when it is told.
    private var lenses: [(time: Double, pose: LensPose)] = []

    public init() {}

    /// `lens`: its place on the wall panel. `wall`: the panel as the hinge has it now, when the one drawn is eased.
    public mutating func update(sights: [Sight], lens: SIMD3<Float>, wall: PanelQuad? = nil, stage: FoldStage, time: Double) -> SIMD3<Float> {
        let rest = stage.eye(lean: .zero)
        lenses.append((time, LensPose(at: lens, wall: wall ?? stage.wallPanel)))
        if lenses.count > 2, lenses[1].time < time - 0.5 { lenses.removeFirst() }
        for s in sights where s.time <= time {
            if home.isThere { path = ViewerPath(); path.body = steady ? .camera : .head }
            if !path.isShown { path.startShowing(at: rest, time: time) }
            if path.see(s, from: pose(at: s.time)) != .refused { last = s.time }
        }
        let back = home.share(lost: last.map { time - $0 }, steady: steady, time: time)
        guard path.known else { return rest }
        // The limits of the place first, softly; what is left of them after the smoothing is a little further out.
        let eye = path.show(at: time) { stage.clampedEye($0) }
        return stage.clampedEye(eye + (rest - eye) * back, slack: 0.04)
    }

    private func pose(at time: Double) -> LensPose {
        guard let i = lenses.firstIndex(where: { $0.time >= time }) else { return lenses.last?.pose ?? LensPose() }
        guard i > 0 else { return lenses[0].pose }
        let a = lenses[i - 1], b = lenses[i]
        return LensPose.between(a.pose, b.pose, Float((time - a.time) / max(b.time - a.time, 1e-6)))
    }

    /// The view was flat a moment ago: the same viewer, who has not moved.
    public mutating func take(over flat: FlatEye, lens: SIMD3<Float>, stage: FoldStage) {
        guard flat.path.known, !path.known else { return }
        let l = LensPose(at: lens, wall: stage.wallPanel)
        path = flat.path
        path.reframe { l.placed($0) }
        last = path.time
    }
}

extension FlatEye {
    /// The view was the fold a moment ago. Where the viewer is now is straight ahead: the flat view counts from there.
    public mutating func take(over fold: StageEye, lens: SIMD3<Float>, stage: FoldStage) {
        startAnew()   // not the middle of an earlier flat view: the scene would come from there
        guard fold.path.known else { return }
        let l = LensPose(at: lens, wall: stage.wallPanel)
        path = fold.path
        path.reframe { l.seen($0) }
        path.body = steady ? .camera : .head
    }
}

/// The flat 3D view as a window: the glass stands still at `target`, and the viewer looks through it from the side they
/// lean to. Without a lean this is the ordinary view from `pitch` above.
public enum WindowView {
    public static func look(target: SIMD3<Float>, pitch: Float, distance: Float, fovY: Float, aspect: Float, lean: SIMD2<Float>)
        -> (viewProjection: simd_float4x4, eye: SIMD3<Float>) {
        let out = SIMD3<Float>(0, sin(pitch), cos(pitch)), right = SIMD3<Float>(1, 0, 0), up = SIMD3<Float>(0, cos(pitch), -sin(pitch))
        let h = distance * tan(fovY / 2), w = h * max(aspect, 1e-3)
        // A lean alone does not take the viewer under the floor; a drag may.
        let rise = max(lean.y, pitch > 0.03 ? 0.03 - pitch : 3 * (pitch - 0.03))
        let eye = target + (out + right * tan(lean.x) + up * tan(rise)) * distance
        let corner = target - right * w - up * h
        let glass = PanelQuad(pa: corner, pb: corner + right * (2 * w), pc: corner + up * (2 * h), top: 0, height: 1)
        let p = PanelProjection.compute(panel: glass, eye: eye, near: 0.05, far: 40)
        return (p.projection * p.view, eye)
    }
}
