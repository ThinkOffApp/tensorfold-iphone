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

    func testEyeClampAndCameraPlacement() {
        let stage = FoldStage()
        let behind = stage.clampedEye(SIMD3(0, -1, -2))
        XCTAssertGreaterThanOrEqual(behind.y, 0.09)
        XCTAssertGreaterThanOrEqual(simd_dot(stage.wallNormal, behind), 0.14 - 1e-4)
        XCTAssertEqual(stage.clampedEye(SIMD3(.nan, 0, 0)), stage.clampedEye(FoldStage.defaultEye))
        // A point at the lens is on the wall panel near its top middle.
        let lens = stage.stagePoint(cameraPoint: .zero)
        XCTAssertEqual(lens.x, 0, accuracy: 1e-5)
        XCTAssertEqual(simd_dot(lens - stage.wallPanel.pa, stage.wallNormal), 0, accuracy: 1e-5)
        // An eye straight out from the camera is in front of the wall.
        let eye = stage.stagePoint(cameraPoint: SIMD3(0, 0, 0.4))
        XCTAssertGreaterThan(simd_dot(eye, stage.wallNormal), 0.3)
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

    func testOneEuroSmoothsNoiseAndFollowsMoves() {
        var f = OneEuroFilter3()
        var out = SIMD3<Float>.zero
        for i in 0..<120 {
            let jitter: Float = i % 2 == 0 ? 0.002 : -0.002
            out = f.filter(SIMD3(jitter, 0.23, 0.42), at: Double(i) / 60)
        }
        XCTAssertLessThan(abs(out.x), 0.0015)
        for i in 120..<240 { out = f.filter(SIMD3(0.1, 0.23, 0.42), at: Double(i) / 60) }
        XCTAssertEqual(out.x, 0.1, accuracy: 0.005)
    }
}

final class SeatedEyeTests: XCTestCase {
    func testRestsUntilTheHeadMovesThenFollowsAsGhostlightDoes() {
        let stage = FoldStage(hingeDegrees: 119)
        var eye = SeatedEye()
        let resting = SeatedEye.restingEye(stage)
        XCTAssertEqual(resting.x, 0, accuracy: 1e-5)
        XCTAssertEqual(resting.y, 0.168, accuracy: 0.01)
        XCTAssertEqual(resting.z, 0.44, accuracy: 0.01)
        // Wherever the camera thinks the head is, the first calm half second is "straight in front".
        let start = SIMD3<Float>(0.03, -0.05, 0.5)
        var out = SIMD3<Float>.zero
        for i in 0..<60 { out = eye.update(cameraPoint: start, stage: stage, time: Double(i) / 60) }
        XCTAssertEqual(simd_distance(out, stage.clampedEye(SeatedEye.cushion(resting, resting: resting))), 0, accuracy: 0.002)
        // The head 5 cm to the screen's right: the eye goes about 4 cm to the stage's right (gain 0.8), not up or down.
        for i in 60..<240 { out = eye.update(cameraPoint: start + SIMD3(0.05, 0, 0), stage: stage, time: Double(i) / 60) }
        XCTAssertEqual(out.x - resting.x, 0.04, accuracy: 0.004)
        XCTAssertEqual(out.y, resting.y, accuracy: 0.004)
        // Up along the wall: the eye rises.
        for i in 240..<420 { out = eye.update(cameraPoint: start + SIMD3(0, 0.05, 0), stage: stage, time: Double(i) / 60) }
        XCTAssertGreaterThan(out.y - resting.y, 0.02)
        // Face lost: back to rest after the hold and ease.
        for i in 420..<600 { out = eye.update(cameraPoint: nil, stage: stage, time: Double(i) / 60) }
        XCTAssertEqual(out.y, resting.y, accuracy: 0.004)
    }
}

final class FoldProjectionTests: XCTestCase {
    func testAbsoluteViewpointAndDropout() throws {
        for angle: Float in [90, 111, 119, 140] {
            let stage = FoldStage(hingeDegrees: angle, cameraPatch: SIMD2(0.61, 0.05))
            var tracker = PanelEye()
            XCTAssertNil(tracker.update(cameraPoint: nil, stage: stage, time: 0))
            let eye = SIMD3<Float>(0.05, 0.24, 0.38)
            let local = stage.cameraToStage.inverse * SIMD4(eye, 1)
            let cam = SIMD3(local.x, local.y, local.z)
            let first = try XCTUnwrap(tracker.update(cameraPoint: cam, stage: stage, time: 0.1))
            XCTAssertLessThan(simd_distance(first, eye), 0.00001)
            XCTAssertEqual(tracker.update(cameraPoint: nil, stage: stage, time: 2), first)
            XCTAssertEqual(tracker.update(cameraPoint: SIMD3(.nan, 0, 0.4), stage: stage, time: 3), first)
            let dx = SIMD3<Float>(0.04, 0, 0)
            let next = try XCTUnwrap(tracker.update(cameraPoint: cam + dx, stage: stage, time: 4))
            XCTAssertLessThan(simd_distance(next, eye + dx), 0.00001)
        }
    }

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
    func testRotatingGridFromMeasuredEye() throws {
        typealias V = SIMD3<Float>
        let stage = FoldStage(hingeDegrees: 111)
        let observer = V(0.05, 0.24, 0.38)
        let camera = stage.cameraToStage.inverse * SIMD4(observer, 1)
        var tracker = PanelEye()
        let eye = try XCTUnwrap(tracker.update(cameraPoint: V(camera.x, camera.y, camera.z), stage: stage, time: 0))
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
