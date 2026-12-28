import XCTest
import simd
@testable import CanvasCore

final class EyeRecordingTests: XCTestCase {
    /// The recorded pictures once more through the path, as the app draws: 60 times a second, each picture 60 ms after it
    /// was taken. Returns the biggest step of the drawn eye from one screen picture to the next, and the biggest change
    /// of its speed, in millimetres.
    private func replay(_ lines: [EyeRecording.Line]) -> (step: Float, jerk: Float, drawn: Int) {
        guard let first = lines.first?.time, let last = lines.last?.time else { return (0, 0, 0) }
        var stage = StageEye(), flat = FlatEye(), fold = FoldEase(), next = 0, old: SIMD3<Float>?, before = SIMD3<Float>.zero
        var step: Float = 0, jerk: Float = 0, drawn = 0, wasFold: Bool?
        for i in 0..<Int((last - first + 0.2) * 60) {
            let t = first + Double(i) / 60
            var sights: [Sight] = []
            while next < lines.count, lines[next].time <= t - 0.06 {
                let l = lines[next]; next += 1
                sights.append(Sight(point: l.point / 100, time: l.time, kind: l.kind, side: l.side, farKnown: true))
            }
            let l = lines[max(next - 1, 0)], e: SIMD3<Float>
            if let hinge = l.hinge {
                let now = fold.update(hinge: hinge, lens: l.lens, split: 0.5, time: t)
                stage.steady = l.kind == .light
                e = stage.update(sights: sights, lens: now.lens, wall: now.wall, stage: now.stage, time: t)
            } else {
                flat.steady = l.kind == .light
                let a = flat.update(sights: sights, time: t)
                e = SIMD3(a.x, a.y, 0) * 0.4
            }
            if wasFold != (l.hinge != nil) { wasFold = l.hinge != nil; old = nil; before = .zero }
            if let old { step = max(step, simd_distance(e, old) * 1000); jerk = max(jerk, simd_distance(e - old, before) * 1000); before = e - old }
            old = e; drawn += 1
        }
        return (step, jerk, drawn)
    }

    func testTheLastMinuteIsKeptAndReadBack() {
        var r = EyeRecording()
        for i in 0..<3000 {
            let t = 1000 + Double(i) / 24
            r.add(.init(time: t, kind: i % 5 == 0 ? .box : .eyes, side: 0.3, point: SIMD3(1.25, 20, 40), hinge: i % 2 == 0 ? 104.5 : nil, lens: SIMD2(0.93, 0.05), drawn: SIMD3(0, 1, 2)))
        }
        let back = EyeRecording.read(r.text)
        XCTAssertLessThanOrEqual(back.last!.time - back.first!.time, EyeRecording.seconds)
        XCTAssertGreaterThan(back.count, 1400)
        XCTAssertLessThan(r.lines.count, 1600)
        XCTAssertEqual(back.last?.point, r.lines.last?.point)
        XCTAssertEqual(back.last?.hinge, r.lines.last?.hinge)
        XCTAssertEqual(back.last?.kind, r.lines.last?.kind)
        XCTAssertEqual(EyeRecording.read(EyeRecording().text), [])
        XCTAssertEqual(EyeRecording.read("a,b\n1,eyes,x,1,2,3,,0,0,0,0,0\n"), [])
    }

    func testAMadeUpRecordingIsPlayedAgain() {
        var r = EyeRecording(), dice = Simulation.Dice(5)
        let stage = Simulation.open, pose = LensPose(at: stage.onWall(x: 0.93, y: 0.05), wall: stage.wallPanel), way = Simulation.sway(25, 0.3)
        for i in 0..<600 {
            let t = 50 + Double(i) / 24
            if i % 50 < 6 { continue }                                    // lost for a quarter of a second
            var p = pose.seen(way(t))
            if i % 90 > 84 { p += SIMD3(0.2, -0.1, 0.1) }                 // and a wrong find
            p += SIMD3(dice.bell(), dice.bell(), dice.bell()) * SIMD3(0.0015, 0.0015, 0.015)
            r.add(.init(time: t, kind: .eyes, side: 0.3, point: p * 100, hinge: 100 + dice.bell() * 0.3, lens: SIMD2(0.93, 0.05), drawn: .zero))
        }
        let a = replay(EyeRecording.read(r.text))
        print("recording, made up: step \(a.step) mm, jerk \(a.jerk) mm, \(a.drawn) pictures")
        XCTAssertGreaterThan(a.drawn, 1400)
        XCTAssertLessThan(a.step, 25)
        XCTAssertLessThan(a.jerk, 7)
    }

    /// A real one from a phone: EYE_PATH_CSV=/path/eye-path.csv swift test --filter EyeRecordingTests
    func testARealRecording() throws {
        guard let path = ProcessInfo.processInfo.environment["EYE_PATH_CSV"] else { throw XCTSkip("no recording given") }
        let lines = EyeRecording.read(try String(contentsOfFile: path, encoding: .utf8)), a = replay(lines)
        print("recording: \(lines.count) camera pictures, step \(a.step) mm, jerk \(a.jerk) mm, \(a.drawn) pictures")
        XCTAssertFalse(lines.isEmpty)
        XCTAssertLessThan(a.jerk, 12)
    }
}
