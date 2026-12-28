// Adapted from Ghostlight (MIT, Nyllon LLC): FoldedStageGeometry, PanelProjection and the eye transform of ARKitFaceEyeProvider. Licence: Resources/Acknowledgements/Ghostlight-LICENSE.txt.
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
    /// Looking down at the fold from about a third of the way up, at reading distance.
    static let restElevation: Float = 0.56, restDistance: Float = 0.47

    /// Interior hinge angle: 0 closed, 90 an L, about 120 a laptop, 180 flat.
    public var hingeDegrees: Float
    /// The fold line's place from the top of the view, 0 to 1 (the division region's middle).
    public var splitFraction: Float

    public init(hingeDegrees: Float = 119, splitFraction: Float = 0.5) {
        self.hingeDegrees = hingeDegrees
        self.splitFraction = min(max(splitFraction, 0.25), 0.75)
    }

    /// True for the angles drawn as a fold stage; flatter or more closed is drawn as an ordinary 3D view.
    /// `was`: it is one already, and stays one a little past the limits, so a hinge resting there does not flicker.
    public static func isStageAngle(_ degrees: Float, was: Bool = false) -> Bool {
        was ? degrees >= 71 && degrees <= 174 : degrees >= 75 && degrees <= 170
    }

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

    /// The viewer's eye when they sit as the camera first saw them (`lean` zero), and moved round the scene as they lean:
    /// sideways about the upright, up and down about the hinge's direction. Only the change counts, so it does not
    /// matter which half the lens is in or how it is tilted.
    public func eye(lean: SIMD2<Float>) -> SIMD3<Float> {
        let up = min(max(Self.restElevation + lean.y, 0.2), 1.35)
        return clampedEye(sceneOrigin + SIMD3(sin(lean.x) * cos(up), sin(up), cos(lean.x) * cos(up)) * Self.restDistance)
    }

    /// A place in the view (0 to 1 from the left and from the top) that lies on the wall, in stage metres.
    public func onWall(x: Float, y: Float) -> SIMD3<Float> {
        let up = (splitFraction - min(max(y, 0), splitFraction)) * Self.totalHeightMeters
        return SIMD3((min(max(x, 0), 1) - 0.5) * Self.widthMeters, 0, 0) + wallUp * up
    }

    /// How far an eye is from where one is taken to sit: to the right and up, seen from the scene, in radians.
    public func lean(of eye: SIMD3<Float>) -> SIMD2<Float> {
        let v = eye - sceneOrigin
        return SIMD2(atan2(v.x, hypot(v.y, v.z)), atan2(v.y, max(v.z, 1e-3)) - Self.restElevation)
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

    /// Keeps the eye in front of both panels, above the floor and within 2.5 m of the scene. `slack`: metres it may be beyond that.
    public func clampedEye(_ eye: SIMD3<Float>, slack: Float = 0) -> SIMD3<Float> {
        var p = eye.x.isFinite && eye.y.isFinite && eye.z.isFinite ? eye : Self.defaultEye
        let pivot = sceneOrigin, maxDist = 2.5 + slack, floorMin = 0.09 - slack, wallMin = 0.14 - slack
        let d = simd_length(p - pivot)
        if d > maxDist { p = pivot + (p - pivot) * (maxDist / d) }
        let lateral = min(maxDist * 0.85, max(0.35, hypot(max(p.z - pivot.z, 0.15), max(p.y, floorMin)) * 1.75)) + slack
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
}

extension FoldStage {
    /// Round the shared edge once. Independent truncation can lose a row on either panel.
    func pixelSplit(height: Int) -> Int {
        min(max(Int((Float(height) * splitFraction).rounded()), 1), max(1, height - 1))
    }
}
