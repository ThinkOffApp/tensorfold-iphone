import XCTest
import simd
@testable import CanvasCore

final class EyeSightTests: XCTestCase {
    /// A viewer at `head` (metres, their right and up positive) as an unmirrored camera picture that lies `lying` quarter
    /// turns counterclockwise: between the eyes, and up from the mouth.
    private func picture(_ head: SIMD3<Float>, lying: Int, focal: Float = 900) -> (middle: SIMD2<Float>, up: SIMD2<Float>) {
        func px(_ p: SIMD3<Float>) -> SIMD2<Float> { FaceTurn.turned(SIMD2(-p.x, p.y) / p.z * focal, lying) }
        return (px(head), px(head) - px(head + SIMD3(0, -0.07, 0)))
    }

    func testTheSamePointWhicheverWayTheCameraPictureLies() throws {
        let head = SIMD3<Float>(0.09, -0.04, 0.42)
        for lying in 0..<4 {
            var turn = FaceTurn()
            let f = picture(head, lying: lying)
            let q = try XCTUnwrap(turn.see(up: f.up))
            let p = try XCTUnwrap(EyePoint.point(f.middle, far: simd_length(head), focal: 900, quarter: q))
            XCTAssertLessThan(simd_distance(p, head), 0.001, "lying \(lying)")
        }
    }

    func testATiltedHeadDoesNotTurnThePictureButATurnedPhoneDoes() {
        var turn = FaceTurn()
        XCTAssertEqual(turn.see(up: SIMD2(0, 1)), 0)
        for _ in 0..<60 { XCTAssertEqual(turn.see(up: SIMD2(0.8, 0.6)), 0) }        // about 53 degrees: undecided
        for _ in 0..<5 { XCTAssertEqual(turn.see(up: SIMD2(1, 0)), 0) }
        XCTAssertEqual(turn.see(up: SIMD2(0, 1)), 0)
        for _ in 0..<12 { _ = turn.see(up: SIMD2(1, 0)) }
        XCTAssertEqual(turn.quarter, 1)
        XCTAssertEqual(turn.see(up: SIMD2(.nan, 1)), 1)
    }

    /// The lens in the lower half looks up at the viewer: a step to the side turns the view as much as with the upper lens.
    func testTheLensMayBeInEitherHalf() {
        func lean(pitch: Float) -> SIMD2<Float> {
            var eye = FlatEye(), t = 0.0, l = SIMD2<Float>.zero
            for i in 0..<120 {
                t += 1.0 / 60
                let head = SIMD3<Float>(i < 60 ? 0 : 0.1, 0, 0.42)   // seen along the line to the viewer
                l = eye.update(cameraPoint: SIMD3(head.x, head.y * cos(pitch) - head.z * sin(pitch), head.y * sin(pitch) + head.z * cos(pitch)), time: t)
            }
            return l
        }
        let straight = lean(pitch: 0)
        for p: Float in [-0.8, -0.4, 0.4, 0.8] { XCTAssertLessThan(simd_distance(lean(pitch: p), straight), 0.01) }
    }

    func testAPhoneLaidDownAndAViewerWhoComesBackStartFromTheMiddle() {
        var eye = FlatEye(), t = 0.0, lean = SIMD2<Float>.zero
        func run(_ p: SIMD3<Float>?, _ seconds: Double) { for _ in 0..<Int(seconds * 60) { t += 1.0 / 60; lean = eye.update(cameraPoint: p, time: t) } }
        run(SIMD3(0, -0.07, 0.4), 2)
        run(SIMD3(0, -0.45, 0.4), 2)
        XCTAssertLessThan(lean.y, -0.4)
        run(SIMD3(0, -0.45, 0.4), 9)
        XCTAssertLessThan(simd_length(lean), 0.17)
        run(nil, 45)
        for _ in 0..<60 { run(SIMD3(0.2, 0.1, 0.4), 1.0 / 60); XCTAssertLessThan(simd_length(lean), 0.02) }
    }

    func testASmallMoveDoesNotStopTheNewMiddle() {
        var eye = FlatEye(), t = 0.0, lean = SIMD2<Float>.zero
        for i in 0..<(17 * 60) {
            t += 1.0 / 60
            let s = Float(i / 300 % 2) * 0.03
            lean = eye.update(cameraPoint: i < 120 ? SIMD3(0, 0, 0.4) : SIMD3(s, -0.4 * tan(0.8), 0.4), time: t)
        }
        XCTAssertLessThan(simd_length(lean), 0.2)
    }

    func testLookingAroundTheSideIsNotTakenAwayAtOnce() {
        var eye = FlatEye(), t = 0.0, lean = SIMD2<Float>.zero
        for i in 0..<Int(3.5 * 60) { t += 1.0 / 60; lean = eye.update(cameraPoint: SIMD3(i < 60 ? 0 : 0.17, 0, 0.4), time: t) }
        XCTAssertGreaterThan(lean.x, 0.35)
    }

    func testALeanDoesNotGoUnderTheFloorButADragMay() {
        func height(_ pitch: Float, _ lean: Float) -> Float {
            WindowView.look(target: SIMD3(0, 0.42, 0), pitch: pitch, distance: 3, fovY: 0.62, aspect: 0.7, lean: SIMD2(0, lean)).eye.y
        }
        XCTAssertGreaterThan(height(0.38, -0.62), 0.42)
        XCTAssertLessThan(height(-0.5, 0), 0)
        for i in 0..<100 {   // a drag through level, step by step: no jump
            let p = 0.1 - Float(i) * 0.005
            XCTAssertLessThan(abs(height(p, -0.4) - height(p - 0.005, -0.4)), 0.1, "\(p)")
        }
    }

    func testAHingeRestingAtTheLimitDoesNotFlicker() {
        XCTAssertFalse(FoldStage.isStageAngle(172))
        XCTAssertTrue(FoldStage.isStageAngle(172, was: true))
        XCTAssertFalse(FoldStage.isStageAngle(176, was: true))
    }

    func testLeaningRightAndUpTurnsTheViewThatWayWithinATenthOfASecond() {
        var eye = FlatEye(), t = 0.0, lean = SIMD2<Float>.zero
        // No two pictures measure exactly the same.
        func run(_ p: SIMD3<Float>?, _ seconds: Double) {
            for i in 0..<Int(seconds * 60) { t += 1.0 / 60; lean = eye.update(cameraPoint: p.map { $0 + SIMD3(0, 0, Float(i % 2) * 1e-4) }, time: t) }
        }
        run(SIMD3(0.01, 0.12, 0.4), 1)                     // off to the lens's side: still the middle
        XCTAssertLessThan(simd_length(lean), 0.005)
        for i in 1...9 { run(SIMD3(0.01 + 0.1 * Float(i) / 9, 0.12, 0.4), 1.0 / 60) }   // in 0.15 s
        run(SIMD3(0.11, 0.12, 0.4), 0.03)
        XCTAssertGreaterThan(lean.x, 0.2)                  // 10 cm to the right at 40 cm
        XCTAssertLessThan(abs(lean.y), 0.02)
        // Not in one picture: a head cannot, and what jumps like that is taken for a wrong find at first.
        for i in 1...12 { run(SIMD3(0.11 - 0.1 * Float(i) / 12, 0.12 + 0.08 * Float(i) / 12, 0.4), 1.0 / 60) }
        run(SIMD3(0.01, 0.20, 0.4), 0.1)
        XCTAssertGreaterThan(lean.y, 0.12)
        run(nil, 15)
        XCTAssertGreaterThan(lean.y, 0.12)                 // a blink of the camera does nothing
        run(nil, 12)
        XCTAssertLessThan(simd_length(lean), 0.005)        // gone: back to the middle
    }

    func testComingInFromTheSideDoesNotMakeTheSideTheMiddle() {
        var eye = FlatEye(), lean = SIMD2<Float>.zero
        for i in 0..<180 {
            let t = Double(i) / 60, a = 0.6 * Float(max(1 - t / 1.5, 0))
            lean = eye.update(cameraPoint: SIMD3(tan(a), 0, 1) * (0.4 + Float(i % 2) * 1e-4), time: t)
        }
        XCTAssertLessThan(abs(lean.x), 0.08)
    }

    func testOneWrongFindBeforeALossIsNotHeld() {
        for after in [0.0, 1.0] {   // right after a good find, or in the middle of a loss
            var eye = FlatEye(), lean = SIMD2<Float>.zero, t = 0.0
            func run(_ p: SIMD3<Float>?, _ seconds: Double) {
                for i in 0..<Int(seconds * 60) { t += 1.0 / 60; lean = eye.update(cameraPoint: p.map { $0 + SIMD3(0, 0, Float(i % 2) * 1e-4) }, time: t) }
            }
            run(SIMD3(0.01, 0, 0.4), 2)
            run(nil, after)
            run(SIMD3(0.2, 0, 0.4), 1.0 / 60)   // one picture: each is told once
            run(nil, 3)
            XCTAssertLessThan(simd_length(lean), 0.02, "\(after)")
        }
    }

    func testStillViewerDoesNotShakeAndANewSeatBecomesTheMiddle() {
        var eye = FlatEye(), t = 0.0, low = Float(1), high = Float(-1), rng = SystemRandomNumberGenerator()
        for i in 0..<600 {
            t += 1.0 / 60
            let noise = Float.random(in: -0.0008...0.0008, using: &rng)
            let l = eye.update(cameraPoint: SIMD3(0.02 + noise, 0.1, 0.4), time: t)
            if i > 120 { low = min(low, l.x); high = max(high, l.x) }
        }
        XCTAssertLessThan(high - low, 0.004)
        var lean = SIMD2<Float>.zero
        for _ in 0..<(60 * 120) { t += 1.0 / 60; lean = eye.update(cameraPoint: SIMD3(0.12, 0.1, 0.4), time: t) }
        XCTAssertLessThan(abs(lean.x), 0.02)
    }

    func testWithoutALeanTheWindowIsTheOrdinaryView() {
        let target = SIMD3<Float>(0, 0.42, 0)
        for pitch in [Float(-1.2), 0, 0.38, 1.3] {
            let w = WindowView.look(target: target, pitch: pitch, distance: 3, fovY: 0.62, aspect: 0.7, lean: .zero)
            let eye = target + SIMD3(0, sin(pitch), cos(pitch)) * 3
            let old = perspective(fovY: 0.62, aspect: 0.7, near: 0.05, far: 40) * lookAt(eye: eye, target: target)
            for p in [SIMD4<Float>(0, 0, 0, 1), SIMD4(0.5, 1, 0.3, 1), SIMD4(-0.4, 0.2, -0.7, 1)] {
                let a = w.viewProjection * p, b = old * p
                XCTAssertLessThan(simd_distance(SIMD3(a.x, a.y, a.z) / a.w, SIMD3(b.x, b.y, b.z) / b.w), 0.002)
            }
        }
    }

    func testTheGlassStandsStillAndWhatIsInFrontMovesAgainstTheLean() {
        let target = SIMD3<Float>(0, 0.42, 0)
        func x(_ p: SIMD3<Float>, _ lean: Float) -> Float {
            let c = WindowView.look(target: target, pitch: 0, distance: 3, fovY: 0.62, aspect: 1, lean: SIMD2(lean, 0)).viewProjection * SIMD4(p, 1)
            return c.x / c.w
        }
        XCTAssertEqual(x(target, 0.3), 0, accuracy: 1e-4)
        XCTAssertLessThan(x(target + SIMD3(0, 0, 0.6), 0.3), -0.05)
        XCTAssertGreaterThan(x(target - SIMD3(0, 0, 0.6), 0.3), 0.05)
    }

    // The ordinary view, as it was drawn before the window.
    private func perspective(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let y = 1 / tan(fovY / 2), x = y / max(aspect, 1e-4)
        return simd_float4x4(columns: (SIMD4(x, 0, 0, 0), SIMD4(0, y, 0, 0),
                                       SIMD4(0, 0, far / (near - far), -1), SIMD4(0, 0, far * near / (near - far), 0)))
    }

    private func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float> = SIMD3(0, 1, 0)) -> simd_float4x4 {
        let z = PanelQuad.unit(eye - target, or: SIMD3(0, 0, 1))
        let x = PanelQuad.unit(simd_cross(up, z), or: SIMD3(1, 0, 0))
        let y = simd_cross(z, x)
        return simd_float4x4(columns: (SIMD4(x.x, y.x, z.x, 0), SIMD4(x.y, y.y, z.y, 0), SIMD4(x.z, y.z, z.z, 0),
                                       SIMD4(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)))
    }
}
