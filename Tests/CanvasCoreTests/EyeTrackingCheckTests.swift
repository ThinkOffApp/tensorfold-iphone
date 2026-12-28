import simd
import XCTest
@testable import CanvasCore

final class EyeTrackingCheckTests: XCTestCase {
    func testMissingInputAndNoRepeatedLogs() {
        var check = EyeTrackingCheck()
        XCTAssertNil(check.record(cameraX: nil, stageX: 0.08, time: 0))
        let line = check.record(cameraX: nil, stageX: 0, time: 2)
        XCTAssertTrue(line?.contains("eye input none, lateral change camera false, stage false") == true)
        XCTAssertNil(check.record(cameraX: nil, stageX: 0, time: 3))
        XCTAssertNil(check.record(cameraX: nil, stageX: 0, time: 5))
    }

    func testMotionWithoutStageResponseAndDroppedPoint() {
        var check = EyeTrackingCheck()
        _ = check.record(cameraX: 0, stageX: 0, time: 0)
        _ = check.record(cameraX: 0.09, stageX: 0, time: 1)
        let line = check.record(cameraX: nil, stageX: 0.08, time: 2)
        XCTAssertEqual(line, "eye input partial, lateral change camera true, stage false, 2/3 render frames with fresh input")
    }

    func testSimulatedLeanAtObservedHingeMovesBothProjections() {
        let stage = FoldStage(hingeDegrees: 116, splitFraction: 0.5)
        var check = EyeTrackingCheck(), viewer = FlatEye()
        viewer.gain = FlatEye.foldGain
        var start = FoldStage.defaultEye, end = start
        var line: String?
        for frame in 0...120 {
            let time = Double(frame) / 60
            let camera = SIMD3<Float>(frame < 60 ? 0 : 0.10, 0, 0.4)
            let lean = viewer.update(cameraPoint: camera, time: time)
            end = stage.eye(lean: lean)
            if frame == 0 { start = end }
            line = check.record(cameraX: camera.x, stageX: end.x, lean: lean, time: time)
        }
        XCTAssertEqual(line, "eye input continuous, lateral change camera true, stage true, leaned right, 121/121 render frames with fresh input")
        for (i, panel) in [stage.wallPanel, stage.floorPanel].enumerated() {
            func projectedX(_ eye: SIMD3<Float>, height: Float) -> Float {
                let p = PanelProjection.compute(panel: panel, eye: eye)
                let clip = p.projection * p.view * SIMD4(stage.sceneOrigin + SIMD3(0, height, 0), 1)
                return clip.x / clip.w
            }
            // A point on the lower glass stays put. Test parallax on a point above it.
            if i == 1 { XCTAssertEqual(projectedX(start, height: 0), projectedX(end, height: 0), accuracy: 0.0001) }
            XCTAssertGreaterThan(abs(projectedX(start, height: 0.03) - projectedX(end, height: 0.03)), 0.001)
        }
    }
}
