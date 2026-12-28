import XCTest
import simd
@testable import CanvasCore

/// The screen turns by a quarter while the viewer stays where they are, as HologramView does it: the points of the camera's
/// pictures lie another way from then on.
final class ScreenTurnTests: XCTestCase {
    /// As EyePoint makes it from a picture that is stood up by `quarter` turns.
    private func point(_ picture: SIMD2<Float>, _ quarter: Int, far: Float = 0.45) -> SIMD3<Float> { EyePoint.point(picture, far: far, focal: 900, quarter: quarter)! }

    func testAPointIsTurnedAsThePictureIs() {
        let spot = SIMD2<Float>(210, -90)
        for q in 0..<4 {
            for next in 0..<4 {
                let s = Sight(point: point(spot, q), time: 1, byBox: point(spot + 20, q), quarter: q).stood(by: next)
                XCTAssertLessThan(simd_distance(s.point, point(spot, next)), 1e-5)
                XCTAssertLessThan(simd_distance(s.byBox!, point(spot + 20, next)), 1e-5)
                XCTAssertEqual(s.quarter, next)
            }
        }
        let own = Sight(point: SIMD3(0.1, 0.2, 0.4), time: 1)   // ARKit's own face
        XCTAssertEqual(own.stood(by: 2).point, own.point)
        XCTAssertEqual(Sight(point: own.point, time: 1, quarter: 1).stood(by: nil).point, own.point)
    }

    /// Flat, the viewer sits off to a side, and the screen turns. The pictures of the new way come at once, or only after the
    /// camera has begun again; one from before the turn may still be on its way. The scene used to swing by up to 32 degrees.
    func testFlatTheSceneStaysWhenTheScreenTurns() {
        let spot = SIMD2<Float>(330, -240)
        for change in [1, 2, 3] {
            for pause in [0, 60] {
                var viewer = FlatEye(), t = 0.0, worst: Float = 0
                for i in 0..<300 {
                    t += 1.0 / 60
                    let turned = i >= 150, q = turned ? change : 0
                    if i == 150 { viewer.turned(by: change) }
                    let late = i == 150, silent = i > 150 && i < 150 + pause
                    let sights = i % 3 == 0 && !silent ? [Sight(point: point(spot, late ? 0 : q), time: t - 0.03, quarter: late ? 0 : q).stood(by: q)] : []
                    let lean = viewer.update(sights: sights, time: t)
                    if i > 60 { worst = max(worst, simd_length(lean) / Simulation.degree) }
                }
                XCTAssertLessThan(worst, 2, "\(change) quarters, \(pause)")
            }
        }
    }

    /// Turned to the side and folded in one: the viewer is handed over in the new directions.
    func testTurnedAndFoldedTheViewerIsKept() {
        let stage = Simulation.open, lens = stage.onWall(x: 0.93, y: 0.05), pose = LensPose(at: lens, wall: stage.wallPanel)
        let real = Simulation.place(18), seen = pose.seen(real)
        var flat = FlatEye(), fold = StageEye(), t = 0.0
        for i in 0..<120 { t += 1.0 / 60; _ = flat.update(sights: i % 3 == 0 ? [Sight(point: Sight.turned(seen, by: -1), time: t)] : [], time: t) }
        flat.turned(by: 1)
        fold.take(over: flat, lens: lens, stage: stage)
        for i in 0..<60 {
            t += 1.0 / 60
            let e = fold.update(sights: i % 3 == 0 && i > 20 ? [Sight(point: seen, time: t)] : [], lens: lens, stage: stage, time: t)
            let a = simd_normalize(e - stage.sceneOrigin), b = simd_normalize(real - stage.sceneOrigin)
            XCTAssertLessThan(acos(min(simd_dot(a, b), 1)) / Simulation.degree, 2)
        }
    }
}
