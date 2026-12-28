import XCTest
import simd
@testable import CanvasCore

/// The path of the viewer on made-up movements (ViewerSimulation). The limits are what the drawing may do at worst; the
/// numbers behind "before" are from the version of 27 Dec 2026, which held, repeated and glided without a model.
final class ViewerPathTests: XCTestCase {
    /// As the app does it: the hinge and the lens's place eased, each camera picture told once with its own time.
    private func run(_ s: Simulation) -> Simulation.Result {
        var viewer = StageEye(), fold = FoldEase()
        viewer.steady = s.light
        let r = s.run { new, lens, hinge, t in
            let now = fold.update(hinge: hinge, lens: lens, split: 0.5, time: t)
            let sights = new.map { p in
                Sight(point: p.point, time: p.time, kind: s.light ? .light : p.find == .box ? .box : .eyes, side: p.side,
                      farKnown: p.find == .eyes || p.find == .box, byBox: p.find == .eyes ? p.byBox : nil)
            }
            return (viewer.update(sights: sights, lens: now.lens, wall: now.wall, stage: now.stage, time: t), now.stage)
        }
        print("path, \(s.name):", r.line)
        return r
    }

    func testTheDrawnEyeNeverJumps() {
        for s in Simulation.all {
            let r = run(s)
            // The speed changes by no more than 6 mm (10 for a camera) from one screen picture to the next, whatever is found;
            // before, by up to 18, or 33 with somebody behind.
            XCTAssertLessThan(r.jerk, s.light ? 10 : 6, s.name)
            // Beyond the viewer's own movement never more than 16 mm.
            XCTAssertLessThan(r.beyond, 16, s.name)
            XCTAssertLessThan(r.glassStep, 2.8, s.name)
        }
    }

    func testAnOrdinaryHeadIsDrawnWhereItIs() {
        for s in [Simulation.slow, .ordinary, .farOff] {   // before: 70 to 97 ms
            let r = run(s)
            XCTAssertLessThan(r.lag, 0.036, s.name)
            XCTAssertLessThan(r.error, 2.5, s.name)
            XCTAssertLessThan(r.stood, 0.02, s.name)
        }
        XCTAssertLessThan(run(.quick).lag, 0.04)
        XCTAssertLessThan(run(.leanIn).lag, 0.06)
        XCTAssertLessThan(run(.filmed).lag, 0.01)
        XCTAssertLessThan(run(.filmed).error, 2)
        XCTAssertLessThan(run(.filmedFast).lag, 0.02)
    }

    func testAStillViewerGivesAStillPicture() {
        for (s, tremble) in [(Simulation.still, Float(0.04)), (.stillDark, 0.08), (.stillFar, 0.03), (.boxes, 0.05), (.tremblingHinge, 0.04)] {
            let r = run(s)   // millimetres on the glass; 0.18 is one point. Before: 0.04, 0.16, 0.045, 0.13, 0.28
            XCTAssertLessThan(r.tremble, tremble, s.name)
        }
    }

    func testLostPicturesAreBridged() {
        for (gap, error) in [(0.1, Float(3)), (0.2, 4), (0.3, 7), (0.5, 13)] {   // before: 6.8, 9.5, 12.1, 18.3
            let r = run(.gap(gap))
            XCTAssertLessThan(r.error, error)
            if gap < 0.4 { XCTAssertLessThan(r.stood, 0.02) }
        }
        XCTAssertLessThan(run(.third).error, 4)
    }

    /// Before, both pulled the picture 18 to 34 mm away.
    func testAWrongFindAndSomebodyBehindAreLeftOut() {
        for s in [Simulation.wrong, .behind] { XCTAssertLessThan(run(s).error, 1.5, s.name) }
        XCTAssertLessThan(run(.wrongMoving).error, 4)
    }

    func testAnotherPlaceSeenSteadilyIsGoneTo() {
        for (far, within) in [(Float(0.5), 1.5), (1.4, 2.6)] {
            let s = Simulation("somebody else from 3.5 s on", { $0.other = { $0 > 3.5 ? Simulation.place(-25, 30, far) : nil } }, eye: { _ in Simulation.place(12) })
            let r = run(s), there = Simulation.place(-25, 30, far)
            XCTAssertLessThan(simd_distance(r.drawn[Int(3.7 * 60)], Simulation.place(12)), 0.02)
            XCTAssertLessThan(simd_distance(simd_normalize(r.drawn[Int((3.5 + within) * 60)] - Simulation.open.sceneOrigin), simd_normalize(there - Simulation.open.sceneOrigin)), 0.05)
        }
    }

    /// Out of the picture: on along the path, slower, then it stays; 20 s later it goes back to the seat.
    func testALossGoesOnSlowsDownAndStays() {
        let s = Simulation("lost on the way", { $0.seconds = 34; $0.find = { $0 > 3.2 ? nil : .eyes } }, eye: Simulation.sway(25, 0.3)), r = run(s)
        func at(_ t: Double) -> SIMD3<Float> { r.drawn[Int(t * 60)] }
        let steps = stride(from: 3.3, to: 4.2, by: 0.1).map { simd_distance(at($0 + 0.1), at($0)) }
        XCTAssertGreaterThan(steps[0], 0.02)
        XCTAssertLessThan(steps.last!, 0.001)
        for (a, b) in zip(steps, steps.dropFirst()) { XCTAssertLessThan(b, a + 0.003) }
        XCTAssertLessThan(simd_distance(at(3.3), at(5)), 0.09)
        XCTAssertLessThan(simd_distance(at(5), at(22.5)), 0.001)
        XCTAssertLessThan(simd_distance(at(32), FoldStage.defaultEye), 0.08)
    }

    func testAFilmingCameraWaitsWhereItIs() {
        let s = Simulation("the light goes out", { $0.light = true; $0.seconds = 40; $0.way = 0.001; $0.find = { $0 > 3 ? nil : .eyes } }, eye: { _ in Simulation.place(20) }), r = run(s)
        XCTAssertLessThan(simd_distance(r.drawn[200], r.drawn[2390]), 0.001)
    }

    /// The box sees the eyes 1.4 degrees from where they are. That is learned while both are there.
    func testAChangeToTheBoxIsNotSeen() {
        XCTAssertLessThan(run(.boxes).error, 1.3)      // before 1.8
        XCTAssertLessThan(run(.boxes).glassStep, 0.25)
    }

    func testTheHingeMovesTheSceneSmoothlyAndIsFollowed() {
        XCTAssertLessThan(run(.turning).error, 2.4)
        XCTAssertLessThan(run(.relayout).error, 1.5)
        var fold = FoldEase(), old: Float?, t = 0.0
        for i in 0..<240 {   // steps of 3 degrees each half second
            t += 1.0 / 60
            let now = fold.update(hinge: 100 + (i / 30 % 2 == 0 ? 0 : 3), lens: SIMD2(0.93, 0.05), split: 0.5, time: t).stage.hingeDegrees
            if let old { XCTAssertLessThan(abs(now - old), 1) }
            old = now
        }
        for i in 0..<60 {    // opened at 30 degrees a second
            t += 1.0 / 60
            let real = 100 + Float(i) / 2, now = fold.update(hinge: real, lens: SIMD2(0.93, 0.05), split: 0.5, time: t).stage.hingeDegrees
            if i > 20 { XCTAssertLessThan(abs(now - real), 2.5) }
            old = now
        }
        for _ in 0..<60 { t += 1.0 / 60; old = fold.update(hinge: 129.5, lens: SIMD2(0.93, 0.05), split: 0.5, time: t).stage.hingeDegrees }
        XCTAssertEqual(old!, 129.5, accuracy: 0.1)
    }

    /// a tester's iPhone, 27 Dec 2026: one region 84, 144 or 202 points wide in a view of about 750, and another at the left.
    func testTheLensStaysWhereItIs() {
        var lens = LensPlace()
        let left = LensPlace.Region(left: 25, top: 252, width: 39, height: 61)
        for (middle, wide, high) in [(Float(0.93), Float(84), Float(124)), (0.89, 144, 82), (0.84, 202, 82)] {
            lens.see([left, .init(left: middle * 750 - wide / 2, top: 1, width: wide, height: high)], width: 750, height: 1050)
            XCTAssertEqual(lens.at.x, 0.93, accuracy: 0.012)
            XCTAssertEqual(lens.at.y, 0.05, accuracy: 0.02)
        }
        let before = lens.at
        lens.see([left], width: 750, height: 1050)
        lens.see([], width: 750, height: 1050)
        XCTAssertEqual(lens.at, before)
    }

    /// The view changes from flat to the fold and back while nobody moves, also while the viewer is not seen.
    func testTheViewerIsKeptWhenTheViewChanges() {
        let stage = Simulation.open, lens = stage.onWall(x: 0.93, y: 0.05), real = Simulation.place(20), pose = LensPose(at: lens, wall: stage.wallPanel)
        var flat = FlatEye(), t = 0.0
        for _ in 0..<60 { t += 1.0 / 60; _ = flat.update(sights: [Sight(point: pose.seen(real), time: t)], time: t) }
        var fold = StageEye()
        fold.take(over: flat, lens: lens, stage: stage)
        for _ in 0..<30 { t += 1.0 / 60; XCTAssertLessThan(simd_distance(fold.update(sights: [], lens: lens, stage: stage, time: t), real), 0.005) }
        var again = FlatEye()
        again.take(over: fold, lens: lens, stage: stage)
        var worst: Float = 0
        for _ in 0..<30 { t += 1.0 / 60; worst = max(worst, simd_length(again.update(sights: [Sight(point: pose.seen(real), time: t)], time: t))) }
        XCTAssertLessThan(worst, 0.02)
    }

    func testOldPicturesAndNonsenseAreIgnored() {
        var p = ViewerPath()
        XCTAssertEqual(p.see(Sight(point: SIMD3(.nan, 0, 0.4), time: 1)), .refused)
        XCTAssertEqual(p.see(Sight(point: SIMD3(0, 0, 0.4), time: 1)), .moved)
        XCTAssertEqual(p.see(Sight(point: SIMD3(0, 0, 0.4), time: 0.9)), .refused)
        for i in 1...5000 { p.see(Sight(point: SIMD3(0.1 * sin(Float(i) / 9), 0, 0.4), time: 1 + Double(i) / 24)); _ = p.show(at: 1 + Double(i) / 24) }
        let e = p.show(at: 300)
        XCTAssertTrue(e.x.isFinite && abs(e.x) < 0.2 && abs(e.z - 0.4) < 0.05)
    }

    /// Straight on at a steady speed is easy; people start, stop and turn round. In all, and not in each: the best way for
    /// one is not the best for another. The version before this path: 2.0, 2.9 and 4.2 mm; the first path that knew a speed: 1.6, 3.0, 5.3.
    func testStartsAndStopsAreFollowed() {
        for (quick, usual, worst) in [(Float(0.3)...0.6, Float(1.8), Float(6.5)), (0.5...0.9, 2.9, 10), (0.9...1.2, 4.6, 14)] {
            let all = (1...40).map { quiet(.starts(UInt64($0), quick)) }
            let u = all.map(\.usual).sorted()[20], w = all.map(\.error).sorted()[20]
            print("path, starts and stops, \(quick) m/s: usual \(u) worst \(w) mm")
            XCTAssertLessThan(u, usual); XCTAssertLessThan(w, worst)
            for r in all { XCTAssertLessThan(r.jerk, 6) }
        }
    }

    /// Only the face's box is found, or an eye is cut by the edge, for as long as it takes: they stay where they are. The
    /// distance used to run away then, to 3 cm and to 2.5 m.
    func testWithoutADistanceTheViewerStaysWhereTheyAre() {
        let ways: [(String, (Double) -> Float)] = [("sits", { _ in 0.5 }), ("leaned in", { 0.7 - 0.25 * Simulation.ease($0, 2.3, 0.7) }), ("leaned back", { 0.45 + 0.25 * Simulation.ease($0, 2.3, 0.7) })]
        let lens = Simulation.open.onWall(x: 0.93, y: 0.05)
        for find in [Simulation.Find.box, .boxCut, .eyesCut] {
            for (name, far) in ways {
                let s = Simulation("\(name), then 5 s of \(find)", { $0.seconds = 8; $0.from = 3.3; $0.find = { $0 < 3 ? .eyes : find } }, eye: { Simulation.place(12, 38, far($0)) })
                let r = run(s), real = Simulation.place(12, 38, far(8))
                for t in [3.5, 5, 7.9] {
                    XCTAssertEqual(simd_distance(r.drawn[Int(t * 60)], lens) / simd_distance(real, lens), 1, accuracy: 0.2, s.name)
                }
                XCTAssertLessThan(r.error, name == "sits" ? 2.2 : 4, s.name)
                XCTAssertLessThan(r.jerk, 6, s.name)
            }
        }
        // The same flat: the scene must not turn.
        for kind in [Sight.Kind.box, .eyes] {
            var flat = FlatEye(), dice = Simulation.Dice(3), worst: Float = 0, far: Float = 0
            for i in 0..<480 {
                let t = Double(i) / 60, late = t > 3
                var sights: [Sight] = []
                if i % 5 == 0 {
                    let p = SIMD3<Float>(0.08 + dice.bell() * 0.002, -0.06 + dice.bell() * 0.002, 0.42 * (1 + dice.bell() * 0.05))
                    sights = [Sight(point: p, time: t - 0.05, kind: late ? kind : .eyes, side: late ? 0.02 : 0.3, farKnown: !late)]
                }
                let lean = flat.update(sights: sights, time: t)
                if t > 1 { worst = max(worst, simd_length(lean) / Simulation.degree) }
                far = simd_length(flat.path.show(at: t))
            }
            XCTAssertLessThan(worst, 4, "\(kind)")
            XCTAssertEqual(far, 0.43, accuracy: 0.06, "\(kind)")
        }
    }

    /// Found at another place: the first picture there says "more than half as far again" by mistake. That alone does
    /// not make them somebody behind, who would have to wait for more than a second.
    func testOneWrongDistanceDoesNotMakeTheViewerSomebodyBehind() {
        var path = ViewerPath(), t = 0.0
        for i in 0..<30 { t = Double(i) / 24; path.see(Sight(point: SIMD3(0, 0, 0.45), time: t)) }
        path.startShowing(at: SIMD3(0, 0, 0.45), time: t)
        let new = SIMD3<Float>(0.22, 0.05, 0.45), begin = t + 1.0 / 24
        for i in 0..<14 { t = begin + Double(i) / 24; path.see(Sight(point: new * (i == 0 ? 1.6 : 1), time: t)) }
        XCTAssertLessThan(simd_distance(path.at(t), new), 0.04)
    }

    /// Far out to a side the place has its limits. They used to be put on after the smoothing, and the eye bounced off them.
    func testTheLimitsOfThePlaceAreMetSoftly() {
        for (side, up, far, hz) in [(Float(70), Float(0), Float(0.5), 0.5), (0, 40, 0.5, 0.6), (0, 40, 0.6, 0.5), (0, 34, 0.4, 0.8)] {
            let s = Simulation("to the limit at \(side), \(up), \(far) m", eye: { let k = Float(sin(2 * .pi * hz * $0)); return Simulation.place(side * k, 45 + up * k, far) })
            XCTAssertLessThan(run(s).jerk, 6, s.name)
        }
    }

    /// Back to flat, after an earlier flat view from another place: straight ahead is where the viewer is now, not where they
    /// were then. The scene used to swing in from up to 20 degrees.
    func testBackToFlatDoesNotSwing() {
        let stage = Simulation.open, lens = stage.onWall(x: 0.93, y: 0.05), pose = LensPose(at: lens, wall: stage.wallPanel)
        var flat = FlatEye(), t = 0.0
        for i in 0..<120 { t += 1.0 / 60; _ = flat.update(sights: i % 3 == 0 ? [Sight(point: SIMD3(-0.15, 0.1, 0.4), time: t)] : [], time: t) }
        var fold = StageEye()
        fold.take(over: flat, lens: lens, stage: stage)
        let real = Simulation.place(20)
        for i in 0..<120 { t += 1.0 / 60; _ = fold.update(sights: i % 3 == 0 ? [Sight(point: pose.seen(real), time: t)] : [], lens: lens, stage: stage, time: t) }
        flat.take(over: fold, lens: lens, stage: stage)
        var worst: Float = 0
        for i in 0..<120 { t += 1.0 / 60; worst = max(worst, simd_length(flat.update(sights: i % 3 == 0 ? [Sight(point: pose.seen(real), time: t)] : [], time: t))) }
        XCTAssertLessThan(worst / Simulation.degree, 1)
    }

    /// A picture stamped later than now would keep all the next ones out as old.
    func testAPictureFromTheFutureIsLeftOut() {
        var flat = FlatEye()
        _ = flat.update(sights: [Sight(point: SIMD3(0, 0, 0.4), time: 1)], time: 1)
        _ = flat.update(sights: [Sight(point: SIMD3(0.1, 0, 0.4), time: 90)], time: 1.02)
        XCTAssertEqual(flat.path.time, 1)
    }

    private func quiet(_ s: Simulation) -> Simulation.Result {
        var viewer = StageEye(), fold = FoldEase()
        return s.run { new, lens, hinge, t in
            let now = fold.update(hinge: hinge, lens: lens, split: 0.5, time: t)
            return (viewer.update(sights: new.map { Sight(point: $0.point, time: $0.time, side: $0.side, byBox: $0.byBox) }, lens: now.lens, wall: now.wall, stage: now.stage, time: t), now.stage)
        }
    }
}
