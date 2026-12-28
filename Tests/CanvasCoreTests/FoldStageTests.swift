import XCTest
import simd
@testable import CanvasCore

final class FoldStageTests: XCTestCase {
    func testPanelCornersProjectToTheViewportCorners() {
        let stage = FoldStage(hingeDegrees: 119, splitFraction: 0.5)
        for panel in [stage.wallPanel, stage.floorPanel] {
            let p = PanelProjection.compute(panel: panel, eye: FoldStage.defaultEye)
            func ndc(_ x: SIMD3<Float>) -> SIMD2<Float> {
                let c = p.projection * p.view * SIMD4(x, 1)
                return SIMD2(c.x / c.w, c.y / c.w)
            }
            let pd = panel.pb + (panel.pc - panel.pa)
            XCTAssertEqual(ndc(panel.pa).x, -1, accuracy: 1e-3); XCTAssertEqual(ndc(panel.pa).y, -1, accuracy: 1e-3)
            XCTAssertEqual(ndc(panel.pb).x, 1, accuracy: 1e-3); XCTAssertEqual(ndc(panel.pb).y, -1, accuracy: 1e-3)
            XCTAssertEqual(ndc(panel.pc).x, -1, accuracy: 1e-3); XCTAssertEqual(ndc(panel.pc).y, 1, accuracy: 1e-3)
            XCTAssertEqual(ndc(pd).x, 1, accuracy: 1e-3); XCTAssertEqual(ndc(pd).y, 1, accuracy: 1e-3)
        }
        // The two panels meet at the hinge: the wall's bottom edge is the floor's top edge.
        XCTAssertEqual(stage.wallPanel.pa, stage.floorPanel.pc)
    }

    func testStageAngles() {
        XCTAssertFalse(FoldStage.isStageAngle(40))
        XCTAssertTrue(FoldStage.isStageAngle(119))
        XCTAssertFalse(FoldStage.isStageAngle(178))
        XCTAssertEqual(FoldStage(hingeDegrees: 50).renderDegrees, 75)
        XCTAssertEqual(FoldStage(splitFraction: 0.95).splitFraction, 0.75)
        let up = FoldStage(hingeDegrees: 90).wallUp
        XCTAssertEqual(up.y, 1, accuracy: 1e-5)
    }

    func testEyeClamp() {
        let stage = FoldStage()
        let behind = stage.clampedEye(SIMD3(0, -1, -2))
        XCTAssertGreaterThanOrEqual(behind.y, 0.09)
        XCTAssertGreaterThanOrEqual(simd_dot(stage.wallNormal, behind), 0.14 - 1e-4)
        XCTAssertEqual(stage.clampedEye(SIMD3(.nan, 0, 0)), stage.clampedEye(FoldStage.defaultEye))
    }

    func testPanelCameraPointWithUprightCamera() {
        // Camera upright with world up along its +y: a face 40 cm in front (camera -z) is +z in panel space.
        let p = FoldStage.panelCameraPoint(SIMD3(0.05, 0.02, -0.4), inverseCamera: matrix_identity_float4x4,
                                           leftToRight: SIMD3(1, 0, 0))
        XCTAssertEqual(p.x, 0.05, accuracy: 1e-5)
        XCTAssertEqual(p.y, 0.02, accuracy: 1e-5)
        XCTAssertEqual(p.z, 0.4, accuracy: 1e-5)
        let mirrored = FoldStage.panelCameraPoint(SIMD3(0.05, 0.02, -0.4), inverseCamera: matrix_identity_float4x4,
                                                  leftToRight: SIMD3(-1, 0, 0))
        XCTAssertEqual(mirrored.x, -0.05, accuracy: 1e-5)
    }

    /// Half folded: a lean to the right or up moves the eye that way, and it stays in front of both panels.
    func testLeanMovesTheEyeRoundTheScene() {
        for angle: Float in [75, 97, 119, 150, 170] {
            let stage = FoldStage(hingeDegrees: angle), rest = stage.eye(lean: .zero)
            XCTAssertEqual(rest.x, 0, accuracy: 1e-5)
            let right = stage.eye(lean: SIMD2(0.25, 0)), up = stage.eye(lean: SIMD2(0, 0.25))
            XCTAssertGreaterThan(right.x, 0.08)
            XCTAssertEqual(right.y, rest.y, accuracy: 0.02)
            XCTAssertGreaterThan(up.y, rest.y + 0.05)
            for x in stride(from: Float(-0.75), through: 0.75, by: 0.25) { for y in stride(from: Float(-0.75), through: 0.75, by: 0.25) {
                let e = stage.eye(lean: SIMD2(x, y))
                XCTAssertGreaterThanOrEqual(simd_dot(stage.wallNormal, e), 0.14 - 1e-3)
                XCTAssertGreaterThanOrEqual(e.y, 0.09 - 1e-4)
            } }
        }
    }
}

final class FoldProjectionTests: XCTestCase {
    func testSameSightlineProjectsToBothEdges() {
        let eye = SIMD3<Float>(0.05, 0.24, 0.38)
        for degrees: Float in [75, 111, 119, 170] {
            let stage = FoldStage(hingeDegrees: degrees, splitFraction: 0.47)
            for x: Float in [-0.05, 0, 0.05] {
                for scale: Float in [0.9, 1, 1.1] {
                    let ray = eye + (SIMD3(x, 0, 0) - eye) * scale
                    let points = [stage.wallPanel, stage.floorPanel].map { panel -> SIMD2<Float> in
                        let p = PanelProjection.compute(panel: panel, eye: eye)
                        let q = p.projection * p.view * SIMD4(ray, 1)
                        return SIMD2(q.x / q.w, q.y / q.w)
                    }
                    XCTAssertEqual(points[0].x, points[1].x, accuracy: 1e-5)
                    XCTAssertEqual(points[0].y, -1, accuracy: 1e-5)
                    XCTAssertEqual(points[1].y, 1, accuracy: 1e-5)
                }
            }
        }
    }

    func testSharedPixelBoundary() {
        XCTAssertEqual(FoldStage().pixelSplit(height: 2671), 1336)
        for h in [2, 1001, 2670, 2671] {
            for split: Float in [0.25, 0.471, 0.50, 0.75] {
                let edge = FoldStage(splitFraction: split).pixelSplit(height: h)
                XCTAssertLessThanOrEqual(abs(Float(edge) - Float(h) * split), 0.5)
                XCTAssertTrue((1..<h).contains(edge))
            }
        }
    }
}

extension FoldProjectionTests {
    /// Follow a visible grid line through the physical hinge for every degree of scene rotation.
    /// Reconstruct the points on the two screens, then look at them from the simulated viewer.
    func testRotatingGridSeenFromTheViewer() {
        typealias V = SIMD3<Float>
        let stage = FoldStage(hingeDegrees: 111)
        let observer = V(0.05, 0.24, 0.38)
        let eye = observer
        let forward = simd_normalize(-observer)
        let right = simd_normalize(simd_cross(forward, V(0, 1, 0)))
        let up = simd_cross(right, forward)
        func apparent(_ q: V, _ panel: PanelQuad) -> SIMD2<Float> {
            let p = PanelProjection.compute(panel: panel, eye: eye)
            let c = p.projection * p.view * SIMD4(q, 1)
            let u = (1 + c.x / c.w) / 2, v = (1 + c.y / c.w) / 2
            XCTAssertTrue((-0.0001...1.0001).contains(u) && (-0.0001...1.0001).contains(v))
            let hit = panel.pa + u * (panel.pb - panel.pa) + v * (panel.pc - panel.pa)
            let ray = hit - observer
            return SIMD2(simd_dot(ray, right), simd_dot(ray, up)) / simd_dot(ray, forward)
        }
        let y = stage.unitMeters * 0.001
        let hingeRay = V(eye.x * y / eye.y, y, eye.z * y / eye.y)
        var maxBend: Float = 0
        for degree in 0..<360 {
            let a = Float(degree) * .pi / 180
            // Choose the grid axis that crosses the hinge more directly, then the nearest grid line.
            var axis = V(sin(a), 0, cos(a))
            if abs(axis.x) > abs(axis.z) { axis = V(-axis.z, 0, axis.x) }
            if axis.z < 0 { axis = -axis }
            let normal = V(axis.z, 0, -axis.x)
            let origin = stage.sceneOrigin
            let cell = 2.6 * stage.unitMeters / 13
            let coord = simd_dot(hingeRay - origin, normal) / cell
            let offset = (floor(coord) + 0.5 - coord) * cell / normal.x
            let joint = hingeRay + V(offset, 0, 0)
            let step = axis * 0.005
            let l = apparent(joint, stage.wallPanel) - apparent(joint - step, stage.wallPanel)
            let r = apparent(joint + step, stage.floorPanel) - apparent(joint, stage.floorPanel)
            let bend = abs(atan2(l.x*r.y - l.y*r.x, simd_dot(l,r))) * 180 / .pi
            maxBend = max(bend, maxBend)
        }
        print("360-degree grid sweep, maximum bend in degrees:", maxBend)
        XCTAssertLessThan(maxBend, 0.01)
    }
}

/// What the viewer sees: a point drawn on the glass must lie on the straight line from their eye to where the point stands.
final class StageEyeTests: XCTestCase {
    /// Where a panel draws a stage point, back in stage metres.
    private func drawn(_ point: SIMD3<Float>, on panel: PanelQuad, eye: SIMD3<Float>) -> SIMD3<Float> {
        let p = PanelProjection.compute(panel: panel, eye: eye), c = p.projection * p.view * SIMD4(point, 1)
        let x = (c.x / c.w + 1) / 2, y = (c.y / c.w + 1) / 2
        return panel.pa + (panel.pb - panel.pa) * x + (panel.pc - panel.pa) * y
    }

    func testTheTopOfATreeIsDrawnOnTheLineFromTheEye() {
        for angle: Float in [80, 90, 110, 130, 160] { for x: Float in [-0.2, 0, 0.2] {
            let stage = FoldStage(hingeDegrees: angle), eye = SIMD3<Float>(x, 0.3, 0.35)
            let top = stage.sceneOrigin + SIMD3(0, 0.05, 0)
            for panel in [stage.wallPanel, stage.floorPanel] {
                let d = drawn(top, on: panel, eye: eye)
                XCTAssertLessThan(simd_length(simd_cross(simd_normalize(d - eye), simd_normalize(top - eye))), 1e-3)
                if x != 0 { XCTAssertLessThan(d.x * x, 0, "the top is drawn away from the side the viewer leans to") }
            }
        } }
    }

    /// The lens sees the eye from the wall; the stage gets its real place back, at any fold.
    func testTheEyeIsWhereTheCameraSeesIt() {
        for angle: Float in [80, 90, 110, 130, 160] {
            let stage = FoldStage(hingeDegrees: angle), lens = stage.onWall(x: 0.9, y: 0.05), wall = stage.wallPanel
            var viewer = StageEye(), t = 0.0
            for eye in [SIMD3<Float>(0, 0.27, 0.36), SIMD3(0.12, 0.27, 0.36), SIMD3(-0.1, 0.35, 0.3)] {
                let v = eye - lens, seen = SIMD3(simd_dot(v, wall.right), simd_dot(v, wall.up), simd_dot(v, wall.normal))
                var got = SIMD3<Float>.zero
                for _ in 0..<240 { t += 1.0 / 60; got = viewer.update(cameraPoint: seen, lens: lens, stage: stage, time: t) }
                XCTAssertLessThan(simd_distance(got, eye), 0.004, "\(angle)")
            }
        }
    }

    /// The pattern of a tester's iPhone, 26 Dec 2026: the face seen for a moment, gone for seconds, back somewhere else, with
    /// wrong finds in between. The eye never moves faster than a head does.
    func testOpeningTheFoldWhileTheViewerIsLostKeepsTheirPlace() {
        let viewer = SIMD3<Float>(0.06, 0.26, 0.38)
        var v = StageEye(), eye = SIMD3<Float>.zero
        for i in 0..<240 {
            let t = Double(i) / 60, stage = FoldStage(hingeDegrees: 95 + 30 * Float(min(max(t - 2, 0), 1)))
            let lens = stage.onWall(x: 0.9, y: 0.05), wall = stage.wallPanel, d = viewer - lens
            let p = t < 2 ? SIMD3(simd_dot(d, wall.right), simd_dot(d, wall.up), simd_dot(d, wall.normal) + Float(i % 2) * 1e-4) : nil
            eye = v.update(cameraPoint: p, lens: lens, stage: stage, time: t)
        }
        XCTAssertLessThan(simd_distance(eye, viewer), 0.01)
    }

    func testAFaceThatComesAndGoesNeverMakesTheViewJump() {
        let stage = FoldStage(hingeDegrees: 92), lens = stage.onWall(x: 0.9, y: 0.05)
        var rng = SplitMix(7)
        for _ in 0..<40 {
            var viewer = StageEye(), flat = FlatEye(), t = 0.0, old: SIMD3<Float>?, oldLean: SIMD2<Float>?
            var worst: Float = 0, worstLean: Float = 0
            for _ in 0..<12 {
                let there = Int.random(in: 1...60, using: &rng), away = Int.random(in: 10...400, using: &rng)
                let p = SIMD3<Float>(.random(in: -0.15...0.05, using: &rng), .random(in: 0.05...0.25, using: &rng), .random(in: 0.3...0.45, using: &rng))
                for i in 0..<(there + away) {
                    t += 1.0 / 60
                    var c: SIMD3<Float>? = i < there + 24 ? p : nil
                    if i < there, i % 17 == 9 { c = SIMD3(0.2, -0.2, 0.3) }   // a wrong find
                    let e = viewer.update(cameraPoint: c, lens: lens, stage: stage, time: t), l = flat.update(cameraPoint: c, time: t)
                    if let old { worst = max(worst, simd_distance(e, old) * 60) }
                    if let oldLean { worstLean = max(worstLean, simd_distance(l, oldLean) * 60) }
                    old = e; oldLean = l
                }
            }
            XCTAssertLessThan(worst, 1.02)       // metres a second
            XCTAssertLessThan(worstLean, 3.6)    // radians a second: 0.7 m/s at 30 cm
        }
    }

    private struct SplitMix: RandomNumberGenerator {
        var s: UInt64
        init(_ seed: UInt64) { s = seed }
        mutating func next() -> UInt64 {
            s &+= 0x9E3779B97F4A7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }
}
