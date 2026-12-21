// Adapted from Ghostlight (MIT, Nyllon LLC): FoldedStageGeometry, PanelProjection, OneEuroFilter and the eye transforms of ARKitFaceEyeProvider. Licence: Resources/Acknowledgements/Ghostlight-LICENSE.txt.
import Foundation
import simd

/// One flat screen panel in stage metres, with Kooima's corners: `pa` bottom-left, `pb` bottom-right, `pc` top-left of
/// the panel's viewport. `top` and `height` are the viewport's share of the view, from the top.
public struct PanelQuad: Equatable, Sendable {
    public let pa: SIMD3<Float>
    public let pb: SIMD3<Float>
    public let pc: SIMD3<Float>
    public let top: Float
    public let height: Float

    public var right: SIMD3<Float> { Self.unit(pb - pa, or: SIMD3(1, 0, 0)) }
    public var up: SIMD3<Float> { Self.unit(pc - pa, or: SIMD3(0, 1, 0)) }
    public var normal: SIMD3<Float> { Self.unit(simd_cross(right, up), or: SIMD3(0, 0, 1)) }
    public var widthMeters: Float { simd_length(pb - pa) }
    public var heightMeters: Float { simd_length(pc - pa) }

    static func unit(_ v: SIMD3<Float>, or fallback: SIMD3<Float>) -> SIMD3<Float> {
        let l = simd_length(v)
        return l > 1e-6 ? v / l : fallback
    }
}

/// The iPhone Duo half folded like a laptop, as a small stage. Stage metres, right-handed: the origin is the middle of
/// the hinge, +X runs to the viewer's right along it, +Y straight up from the bottom (floor) panel, +Z along the floor
/// toward the viewer. The top (wall) panel stands up from the hinge at the hinge angle.
public struct FoldStage: Equatable, Sendable {
    /// The unfolded screen: 1878 x 2670 px at 430 ppi (Ghostlight's figures for the Duo).
    public static let widthMeters: Float = 0.11093
    public static let totalHeightMeters: Float = 0.15772
    /// Where the eye is taken to be when the camera does not see it: about 45 cm in front, 23 cm up.
    public static let defaultEye = SIMD3<Float>(0, 0.23, 0.42)
    /// The inner camera's pitch against the wall panel, Ghostlight's calibrated default.
    public static let cameraPitchDegrees: Float = 22.9

    /// Interior hinge angle: 0 closed, 90 an L, about 120 a laptop, 180 flat.
    public var hingeDegrees: Float
    /// The fold line's place from the top of the view, 0 to 1 (the division region's middle).
    public var splitFraction: Float
    /// Middle of the camera's occlusion region in the view, 0 to 1 from the top left, when known.
    public var cameraPatch: SIMD2<Float>?

    public init(hingeDegrees: Float = 119, splitFraction: Float = 0.5, cameraPatch: SIMD2<Float>? = nil) {
        self.hingeDegrees = hingeDegrees
        self.splitFraction = min(max(splitFraction, 0.25), 0.75)
        self.cameraPatch = cameraPatch
    }

    /// True for the angles drawn as a fold stage; flatter or more closed is drawn as an ordinary 3D view.
    public static func isStageAngle(_ degrees: Float) -> Bool { degrees >= 75 && degrees <= 170 }

    /// The angle drawn: a steep fold is held at 75 degrees so the wall never leans into the scene.
    public var renderDegrees: Float { hingeDegrees < 15 ? 119 : min(max(hingeDegrees, 75), 180) }
    var theta: Float { renderDegrees * .pi / 180 }
    public var wallHeightMeters: Float { Self.totalHeightMeters * splitFraction }
    public var floorDepthMeters: Float { Self.totalHeightMeters * (1 - splitFraction) }
    /// Up along the wall panel, from the hinge.
    public var wallUp: SIMD3<Float> { SIMD3(0, sin(theta), cos(theta)) }
    /// The wall panel's face, toward the viewer.
    public var wallNormal: SIMD3<Float> { SIMD3(0, -cos(theta), sin(theta)) }

    public var wallPanel: PanelQuad {
        let h = Self.widthMeters / 2
        return PanelQuad(pa: SIMD3(-h, 0, 0), pb: SIMD3(h, 0, 0), pc: SIMD3(-h, 0, 0) + wallUp * wallHeightMeters,
                         top: 0, height: splitFraction)
    }

    /// The floor panel; its viewport's top edge is at the hinge.
    public var floorPanel: PanelQuad {
        let h = Self.widthMeters / 2, front = floorDepthMeters
        return PanelQuad(pa: SIMD3(-h, 0, front), pb: SIMD3(h, 0, front), pc: SIMD3(-h, 0, 0),
                         top: splitFraction, height: 1 - splitFraction)
    }

    /// The scene's own units in stage metres: x -1...1 spans most of the width, 1 unit up is the same length.
    public var unitMeters: Float { min(0.042, Self.widthMeters / 2 - 0.008) }
    /// Where the scene's origin (its floor centre) stands: on the floor panel, a little in front of the hinge.
    public var sceneOrigin: SIMD3<Float> { SIMD3(0, 0, floorDepthMeters * 0.42) }

    /// From the camera's panel-aligned space (+X screen right, +Y up the wall, +Z out of the wall toward the viewer)
    /// to stage metres. The lens sits on the wall panel, at the camera's occlusion patch or near the top middle.
    public var cameraToStage: simd_float4x4 {
        let panel = wallPanel
        let u: Float, v: Float
        if let patch = cameraPatch {
            u = min(max(patch.x, 0), 1)
            v = min(max(1 - patch.y / max(splitFraction, 1e-4), 0), 1)
        } else {
            u = 0.5
            v = 0.92
        }
        let lens = panel.pa + panel.right * (u * panel.widthMeters) + panel.up * (v * panel.heightMeters)
        let p = Self.cameraPitchDegrees * .pi / 180
        let pitch = simd_float3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, cos(p), sin(p)), SIMD3(0, -sin(p), cos(p))))
        let r = simd_float3x3(columns: (panel.right, panel.up, panel.normal)) * pitch
        return simd_float4x4(columns: (SIMD4(r.columns.0, 0), SIMD4(r.columns.1, 0), SIMD4(r.columns.2, 0), SIMD4(lens, 1)))
    }

    /// An eye found by the camera, in its panel-aligned space, as a stage point.
    public func stagePoint(cameraPoint: SIMD3<Float>) -> SIMD3<Float> {
        let s = cameraToStage * SIMD4(cameraPoint, 1)
        return SIMD3(s.x, s.y, s.z)
    }

    /// A raw ARKit camera-space point (`inverse(camera.transform) * face.transform * local`) in the wall's
    /// panel-aligned camera space. With world alignment by gravity, world up seen from the camera, laid into the image
    /// plane, is up the wall; `leftToRight` (user's left eye to right eye) settles mirrored frames.
    public static func panelCameraPoint(_ raw: SIMD3<Float>, inverseCamera: simd_float4x4,
                                        leftToRight: SIMD3<Float>?) -> SIMD3<Float> {
        let fwd = SIMD3<Float>(0, 0, -1)
        let worldUp = SIMD3(inverseCamera.columns.1.x, inverseCamera.columns.1.y, inverseCamera.columns.1.z)
        let laid = worldUp - simd_dot(worldUp, fwd) * fwd
        let up = simd_length(laid) > 0.15 ? simd_normalize(laid) : SIMD3<Float>(0, -1, 0)
        var right = PanelQuad.unit(simd_cross(up, fwd), or: SIMD3(1, 0, 0))
        if let lr = leftToRight, simd_dot(lr, right) < -1e-4 { right = -right }
        return SIMD3(simd_dot(raw, right), simd_dot(raw, up), simd_dot(raw, fwd))
    }

    /// Keeps the eye in front of both panels, above the floor and within 1.2 m of the scene.
    public func clampedEye(_ eye: SIMD3<Float>) -> SIMD3<Float> {
        var p = eye.x.isFinite && eye.y.isFinite && eye.z.isFinite ? eye : Self.defaultEye
        let pivot = sceneOrigin, maxDist: Float = 1.2, floorMin: Float = 0.09, wallMin: Float = 0.14
        let d = simd_length(p - pivot)
        if d > maxDist { p = pivot + (p - pivot) * (maxDist / d) }
        let lateral = min(maxDist * 0.85, max(0.35, hypot(max(p.z - pivot.z, 0.15), max(p.y, floorMin)) * 1.75))
        p.x = min(max(p.x, -lateral), lateral)
        p.y = max(p.y, floorMin)
        let wallDistance = simd_dot(wallNormal, p)
        if wallDistance < wallMin { p += wallNormal * (wallMin - wallDistance) }
        p.y = max(p.y, floorMin)
        return p
    }
}

/// Kooima's off-axis projection for one physical panel seen from `eye`: Metal clip space, z 0...1.
public enum PanelProjection {
    public static func compute(panel: PanelQuad, eye: SIMD3<Float>, near: Float = 0.01, far: Float = 4)
        -> (view: simd_float4x4, projection: simd_float4x4) {
        let vr = panel.right, vu = panel.up, vn = panel.normal
        let va = panel.pa - eye, vb = panel.pb - eye, vc = panel.pc - eye
        let d = max(-simd_dot(va, vn), 1e-4)
        let n = max(near, 1e-4), f = max(far, n + 1e-3)
        let l = simd_dot(vr, va) * n / d, r = simd_dot(vr, vb) * n / d
        let b = simd_dot(vu, va) * n / d, t = simd_dot(vu, vc) * n / d
        let rl = max(r - l, 1e-6), tb = max(t - b, 1e-6)
        let view = simd_float4x4(columns: (
            SIMD4(vr.x, vu.x, vn.x, 0), SIMD4(vr.y, vu.y, vn.y, 0), SIMD4(vr.z, vu.z, vn.z, 0),
            SIMD4(-simd_dot(vr, eye), -simd_dot(vu, eye), -simd_dot(vn, eye), 1)))
        let projection = simd_float4x4(columns: (
            SIMD4(2 * n / rl, 0, 0, 0), SIMD4(0, 2 * n / tb, 0, 0),
            SIMD4((r + l) / rl, (t + b) / tb, -f / (f - n), -1), SIMD4(0, 0, -(f * n) / (f - n), 0)))
        return (view, projection)
    }

    /// An ordinary perspective projection (Metal clip space), for the flat view.
    public static func perspective(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let y = 1 / tan(fovY / 2), x = y / max(aspect, 1e-4)
        return simd_float4x4(columns: (SIMD4(x, 0, 0, 0), SIMD4(0, y, 0, 0),
                                       SIMD4(0, 0, far / (near - far), -1), SIMD4(0, 0, far * near / (near - far), 0)))
    }

    public static func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float> = SIMD3(0, 1, 0)) -> simd_float4x4 {
        let z = PanelQuad.unit(eye - target, or: SIMD3(0, 0, 1))
        let x = PanelQuad.unit(simd_cross(up, z), or: SIMD3(1, 0, 0))
        let y = simd_cross(z, x)
        return simd_float4x4(columns: (SIMD4(x.x, y.x, z.x, 0), SIMD4(x.y, y.y, z.y, 0), SIMD4(x.z, y.z, z.z, 0),
                                       SIMD4(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)))
    }
}

/// Casiez's One Euro filter for one value: smooth when still, quick when moving.
public struct OneEuroFilter: Sendable {
    public var minCutoff: Float, beta: Float, dCutoff: Float
    public private(set) var value: Float = 0
    private var derivative: Float = 0
    private var last: Double?

    public init(minCutoff: Float = 1.2, beta: Float = 0.02, dCutoff: Float = 1) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    public mutating func reset() { last = nil }

    public mutating func filter(_ x: Float, at time: Double) -> Float {
        guard x.isFinite else { return value }
        guard let last else { self.last = time; value = x; derivative = 0; return x }
        let dt = max(Float(time - last), 1e-3)
        self.last = time
        derivative = Self.mix(Self.alpha(dt, dCutoff), (x - value) / dt, derivative)
        value = Self.mix(Self.alpha(dt, max(minCutoff + beta * abs(derivative), 1e-4)), x, value)
        return value
    }

    static func alpha(_ dt: Float, _ cutoff: Float) -> Float { 1 / (1 + 1 / (2 * .pi * max(cutoff, 1e-4)) / dt) }
    static func mix(_ a: Float, _ x: Float, _ previous: Float) -> Float { a * x + (1 - a) * previous }
}

/// Three One Euro filters for an eye position, in millimetres as Ghostlight tunes them (steadier in depth).
public struct OneEuroFilter3: Sendable {
    var x = OneEuroFilter(minCutoff: 0.65, beta: 0.006), y = OneEuroFilter(minCutoff: 0.65, beta: 0.006)
    var z = OneEuroFilter(minCutoff: 0.40, beta: 0.003)
    public init() {}
    public mutating func reset() { x.reset(); y.reset(); z.reset() }
    public mutating func filter(_ meters: SIMD3<Float>, at time: Double) -> SIMD3<Float> {
        let mm = meters * 1000
        return SIMD3(x.filter(mm.x, at: time), y.filter(mm.y, at: time), z.filter(mm.z, at: time)) * 0.001
    }
}

/// Ghostlight's default seated viewpoint (CalibrationSettings.autoCenterSeated = true, PosePredictor): the camera's
/// first calm half second of the face is taken as "sitting straight in front", and from then on only head movement
/// away from that anchor, turned into stage axes by the camera's rotation, moves the eye from a fixed resting eye.
/// Movement across and up is scaled by the parallax gain (0.8). Then One Euro smoothing, Ghostlight's tanh cushion,
/// the clamp in front of both panels, and a critically damped spring. When the face is lost the eye holds for 0.35 s,
/// then eases back to rest over 0.9 s.
public struct SeatedEye: Sendable {
    public static let neutralEye = SIMD3<Float>(0, 0.168, 0.44)
    public static let parallaxGain: Float = 0.8
    static let lockSeconds = 0.45, lockFrames = 15, calmMeters: Float = 0.045
    static let holdSeconds = 0.35, easeSeconds = 0.9, springOmega: Float = 20

    private var anchor: SIMD3<Float>?
    private var anchorCount = 0
    private var anchorStart = 0.0
    private var locked = false
    private var filter = OneEuroFilter3()
    private var lastTracked: (eye: SIMD3<Float>, time: Double)?
    private var spring: (position: SIMD3<Float>, velocity: SIMD3<Float>, time: Double)?

    public init() {}

    /// Still taking the centre: a face has been seen and its calm half second is not over.
    public var centring: Bool { anchor != nil && !locked }
    /// Waiting for a face to centre on.
    public var uncentred: Bool { anchor == nil }

    /// The next calm moment becomes the new centre (Reset view).
    public mutating func recenter() { anchor = nil; anchorCount = 0; locked = false }

    public mutating func reset() {
        recenter()
        filter.reset()
        lastTracked = nil
        spring = nil
    }

    /// Ghostlight's seatedRestingEye: the neutral eye about the scene's pivot, turned by the pitch's difference from 24°.
    public static func restingEye(_ stage: FoldStage) -> SIMD3<Float> {
        let pivot = stage.sceneOrigin, rel = neutralEye - pivot
        let d = min(max(FoldStage.cameraPitchDegrees - 24, -20), 22) * .pi / 180
        return SIMD3(pivot.x + rel.x, pivot.y + cos(d) * rel.y - sin(d) * rel.z, pivot.z + sin(d) * rel.y + cos(d) * rel.z)
    }

    /// Ghostlight's applyErgonomicViewpointCushion: soft limits so a big lean never slams into a clamp.
    public static func cushion(_ eye: SIMD3<Float>, resting: SIMD3<Float>) -> SIMD3<Float> {
        func soft(_ v: Float, _ ref: Float, _ lo: Float, _ hi: Float) -> Float {
            let d = v - ref, span = d >= 0 ? max(hi - ref, 0.01) : max(ref - lo, 0.01)
            return ref + span * tanh(d / span)
        }
        let x = resting.x + 0.175 * tanh((eye.x - resting.x) / 0.175)
        let refY = min(max(resting.y, 0.135), 0.37), refZ = min(max(resting.z, 0.30), 0.63)
        return SIMD3(x, soft(eye.y, refY, 0.125, 0.38), soft(eye.z, refZ, 0.28, 0.65))
    }

    private mutating func resolveAnchor(_ cam: SIMD3<Float>, time: Double) -> SIMD3<Float> {
        guard let a = anchor else { anchor = cam; anchorCount = 1; anchorStart = time; return cam }
        if locked { return a }
        if anchorCount >= Self.lockFrames || time - anchorStart >= Self.lockSeconds || simd_distance(cam, a) > Self.calmMeters {
            locked = true
            return a
        }
        anchorCount += 1
        anchor = a + (cam - a) / Float(anchorCount)
        return anchor!
    }

    /// The eye for this frame, from a camera point (the wall's panel-aligned camera space) or none.
    public mutating func update(cameraPoint: SIMD3<Float>?, stage: FoldStage, time: Double) -> SIMD3<Float> {
        let resting = Self.restingEye(stage)
        let target: SIMD3<Float>
        if let cam = cameraPoint, cam.x.isFinite, cam.y.isFinite, cam.z.isFinite {
            if let last = lastTracked, time - last.time > 0.4 { filter.reset() }   // reacquired: no glide from old data
            let a = resolveAnchor(cam, time: time)
            let m = stage.cameraToStage
            let r = simd_float3x3(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z),
                                  SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                                  SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z))
            let d = r * (cam - a)
            let p = filter.filter(resting + SIMD3(d.x * Self.parallaxGain, d.y * Self.parallaxGain, d.z), at: time)
            lastTracked = (p, time)
            target = Self.cushion(p, resting: resting)
        } else if let last = lastTracked {
            let held = Self.cushion(last.eye, resting: resting)
            let u = Float(min(max((time - last.time - Self.holdSeconds) / Self.easeSeconds, 0), 1))
            target = simd_mix(held, Self.cushion(resting, resting: resting), SIMD3(repeating: u * u * (3 - 2 * u)))
        } else {
            target = resting
        }
        let goal = stage.clampedEye(target)
        guard var s = spring else { spring = (goal, .zero, time); return goal }
        let dt = Float(min(max(time - s.time, 0), 1)), w = Self.springOmega
        let e = exp(-w * dt), x0 = s.position - goal, c = s.velocity + w * x0
        s.position = goal + (x0 + c * dt) * e
        s.velocity = (s.velocity - w * c * dt) * e
        s.time = time
        spring = s
        return s.position
    }
}

/// Only the inner lens has a known pose on the wall. Its first valid point already contains the
/// absolute viewing height and distance. Keep that viewpoint through dropouts until reset or exit.
struct PanelEye {
    private var filter = OneEuroFilter3()
    private var last: (point: SIMD3<Float>, time: Double)?

    mutating func update(cameraPoint: SIMD3<Float>?, stage: FoldStage, time: Double) -> SIMD3<Float>? {
        if let p = cameraPoint, p.x.isFinite, p.y.isFinite, p.z.isFinite, p.z > 0.08, p.z < 1.5 {
            let measured = stage.stagePoint(cameraPoint: p)
            // Reject physically implausible detections instead of moving the camera below a panel.
            if measured.y >= 0.09, simd_dot(stage.wallNormal, measured) >= 0.14,
               simd_distance(measured, stage.sceneOrigin) <= 1.2 {
                if let last, time - last.time > 0.4 { filter.reset() }
                last = (filter.filter(measured, at: time), time)
            }
        }
        return last.map { stage.clampedEye($0.point) }
    }
}

extension FoldStage {
    /// Round the shared edge once. Independent truncation can lose a row on either panel.
    func pixelSplit(height: Int) -> Int {
        min(max(Int((Float(height) * splitFraction).rounded()), 1), max(1, height - 1))
    }
}
