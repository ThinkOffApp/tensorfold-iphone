import XCTest
import simd
@testable import CanvasCore

final class LightFollowerTests: XCTestCase {
    /// A made-up room: each light has a place, a radius in pixels and a strength (1 = just white at a second).
    private struct Lamp { var at: SIMD2<Float>, r: Float, strength: Double }
    private let w = 640, h = 480

    private final class Room {
        var follower: LightFollower
        init(_ shortest: Double = 1.0 / 20_000) { follower = LightFollower(shortest: shortest) }
        var coming: [Double] = []
        var t = 0, first: Int?, news = 0
    }

    /// One picture; a change of exposure shows three pictures later.
    private func picture(_ room: Room, _ lamps: [Lamp]) -> LightFollower.Step {
        room.coming.append(room.follower.exposure)
        let e = room.coming[max(0, room.coming.count - 4)]
        func level(_ s: Double) -> UInt8 { UInt8(min(255, 16 + 239 * pow(s * e, 1 / 2.2))) }
        var p = [UInt8](repeating: level(3), count: w * h)
        for l in lamps {
            let v = level(l.strength), x0 = max(Int(l.at.x - l.r), 0), x1 = min(Int(l.at.x + l.r), w - 1), y0 = max(Int(l.at.y - l.r), 0), y1 = min(Int(l.at.y + l.r), h - 1)
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 { for x in x0...x1 where simd_distance(SIMD2(Float(x), Float(y)), l.at) <= l.r { p[y * w + x] = max(p[y * w + x], v) } }
        }
        let s = p.withUnsafeBufferPointer { room.follower.step($0.baseAddress!, width: w, height: h, row: w) }
        if s.isNew { room.news += 1 }
        if s.spot != nil, room.first == nil { room.first = room.t }
        room.t += 1
        return s
    }

    private let torch = 100_000.0, bulb = 3_000.0, spotlight = 15_000.0

    private func near(_ s: LightFollower.Step, _ p: SIMD2<Float>, _ line: UInt = #line) {
        guard let q = s.spot else { return XCTFail("not seen", line: line) }
        XCTAssertLessThan(simd_distance(q, p), 3, line: line)
    }

    func testFindsTheTorchAmongLampsAndFollowsIt() throws {
        let room = Room(), lamps = [Lamp(at: [500, 60], r: 14, strength: bulb), Lamp(at: [90, 80], r: 4, strength: spotlight)]
        for i in 0..<150 {
            let at = SIMD2<Float>(320 + 250 * sin(Float(i) * 0.12), 240 + 80 * cos(Float(i) * 0.1))   // 30 px a picture
            let s = picture(room, lamps + [Lamp(at: at, r: 4, strength: torch)])
            if s.spot != nil { near(s, at) }
        }
        XCTAssertLessThan(try XCTUnwrap(room.first), 60)
        XCTAssertEqual(room.news, 1)
    }

    /// The button first, the torch after: the lamp gives way, and the torch's place is a new middle.
    func testTheTorchTakesOverFromALamp() {
        for lamp in [bulb, spotlight] {
            let room = Room(), l = Lamp(at: [500, 100], r: 12, strength: lamp)
            for _ in 0..<130 { _ = picture(room, [l]) }
            XCTAssertEqual(room.news, 1)
            var s = LightFollower.Step()
            for _ in 0..<150 { s = picture(room, [l, Lamp(at: [200, 300], r: 4, strength: torch)]) }
            near(s, [200, 300])
            XCTAssertEqual(room.news, 2)
        }
    }

    /// The same, but the lamp is covered while the torch is lit: still another light, still a new middle.
    func testTheTorchComesWhileTheLampIsCovered() {
        for lamp in [bulb, spotlight] {
            let room = Room(), l = Lamp(at: [500, 100], r: 12, strength: lamp)
            for _ in 0..<130 { _ = picture(room, [l]) }
            for _ in 0..<20 { _ = picture(room, []) }
            var s = LightFollower.Step()
            for _ in 0..<130 { s = picture(room, [Lamp(at: [200, 300], r: 4, strength: torch)]) }
            for _ in 0..<60 { s = picture(room, [l, Lamp(at: [200, 300], r: 4, strength: torch)]) }
            near(s, [200, 300])
            XCTAssertEqual(room.news, 2)
        }
    }

    /// The torch is out of the picture for three seconds: no lamp is taken for it, not even one close by, and it is
    /// followed again at once, with the middle it had.
    func testWaitsForTheTorch() {
        for lamp in [bulb, spotlight] { for x in [Float(240), 290, 340] {
            let room = Room(), l = Lamp(at: [x, 270], r: 12, strength: lamp)
            for _ in 0..<80 { _ = picture(room, [l, Lamp(at: [200, 300], r: 4, strength: torch)]) }
            for i in 0..<90 { if let q = picture(room, [l]).spot { XCTAssertLessThan(simd_distance(q, [200, 300]), 45, "picture \(i), lamp \(lamp) at \(x)") } }
            var s = LightFollower.Step()
            for _ in 0..<12 { s = picture(room, [l, Lamp(at: [560, 380], r: 4, strength: torch)]) }
            near(s, [560, 380])
            XCTAssertEqual(room.news, 1)
        } }
    }

    /// Straight past a lamp, fast.
    func testTheTorchPassesALamp() {
        let room = Room(), l = Lamp(at: [320, 240], r: 10, strength: spotlight)
        var wrong = 0
        for i in 0..<240 {
            let at = SIMD2<Float>(320 + 280 * sin(Float(i) * 0.11), 240)
            let s = picture(room, [l, Lamp(at: at, r: 5, strength: torch)])
            if i > 60, let q = s.spot, simd_distance(q, at) > 40 { wrong += 1 }
        }
        XCTAssertLessThan(wrong, 12)
        XCTAssertEqual(room.news, 1)
    }

    /// Another light just as strong is in the picture all the time (a tester's other phone, 27 Dec 2026). Hidden for one or a
    /// few pictures, the torch is the one that comes back where it must be by now.
    func testAnEquallyStrongLightDoesNotTakeOverAfterALostPicture() {
        for hidden in [1, 3, 8] {
            let room = Room()
            var at = SIMD2<Float>(200, 300), wrong = 0
            for i in 0..<300 {
                at = SIMD2(200 + 60 * sin(Float(i) * 0.05), 300)
                let there = i >= 60, gone = there && i % 40 < hidden
                let s = picture(room, (gone ? [] : [Lamp(at: at, r: 4, strength: torch)]) + (there ? [Lamp(at: [520, 90], r: 5, strength: torch)] : []))
                if i > 60, let q = s.spot, simd_distance(q, at) > 40 { wrong += 1 }
            }
            XCTAssertEqual(room.news, 1, "\(hidden)")
            XCTAssertEqual(wrong, 0, "\(hidden)")
        }
    }

    /// Turned half away it is weaker for a while; a lamp is in the picture all the time.
    func testAWeakerTorchIsStillTheTorch() {
        let room = Room(), l = Lamp(at: [520, 90], r: 12, strength: bulb)
        var lost = 0
        for i in 0..<260 {
            let at = SIMD2<Float>(200 + Float(i) * 0.6, 300), s = picture(room, [l, Lamp(at: at, r: 4, strength: (100..<190).contains(i) ? torch / 20 : torch)])
            guard i > 60 else { continue }
            if let q = s.spot { XCTAssertLessThan(simd_distance(q, at), 3, "picture \(i)") } else { lost += 1 }
        }
        XCTAssertEqual(room.news, 1)
        XCTAssertLessThan(lost, 5)
    }

    /// Close to the lens with a big glow round it, lit after the button.
    func testABigGlow() {
        let room = Room()
        for _ in 0..<150 { _ = picture(room, []) }
        var s = LightFollower.Step()
        for _ in 0..<130 { s = picture(room, [Lamp(at: [300, 200], r: 150, strength: 2_500), Lamp(at: [300, 200], r: 9, strength: torch * 2)]) }
        near(s, [300, 200])
    }

    /// A camera whose shortest picture is too long or too short for the plan still follows what is there.
    func testATorchSeenOnlyInLongerPictures() {
        let room = Room(1.0 / 60_000)
        for i in 0..<400 {
            let at = SIMD2<Float>(200 + Float(i) * 0.5, 300), s = picture(room, [Lamp(at: at, r: 4, strength: bulb)])
            if let q = s.spot { XCTAssertLessThan(simd_distance(q, at), 3) }
        }
        XCTAssertEqual(room.news, 1)
    }

    /// Walked further off and covered for a moment: a torch that comes back weaker than at its best is still followed.
    func testAWeakerTorchComesBack() {
        let room = Room(1.0 / 60_000), at = SIMD2<Float>(250, 260)
        func show(_ strength: Double?, _ n: Int) -> LightFollower.Step {
            var s = LightFollower.Step()
            for _ in 0..<n { s = picture(room, strength.map { [Lamp(at: at, r: 5, strength: $0)] } ?? []) }
            return s
        }
        _ = show(30_000, 60)
        near(show(22_000, 30), at)
        XCTAssertNil(show(nil, 30).spot)
        near(show(22_000, 10), at)
        XCTAssertEqual(room.news, 1)
    }

    /// The button first, the torch after, in a room where only longer pictures show anything: once the filmer walks,
    /// straight ahead does not move any more.
    func testNoNewMiddleOnceTheFilmerWalks() {
        for lamp in [nil, 1_500.0] {
            for lit in [40, 60, 75] {
                let room = Room(), l = lamp.map { [Lamp(at: [500, 100], r: 12, strength: $0)] } ?? []
                for _ in 0..<lit { _ = picture(room, l) }
                var late = 0
                for i in 0..<160 {
                    let s = picture(room, l + [Lamp(at: [200 + Float(max(0, i - 45)), 300], r: 4, strength: torch)])
                    if s.isNew, i > 40 { late += 1 }
                }
                XCTAssertEqual(late, 0, "lamp \(lamp ?? 0), lit at \(lit)")
            }
        }
    }

    /// Rooms with lamps, someone walking about with the torch, hands in front of it and lamps behind heads.
    func testManyRooms() {
        var rnd = Seeded(state: 26), wrong = 0, seen = 0, visible = 0
        for n in 0..<6 {
            let room = Room([20_000, 35_000, 60_000].map { 1 / $0 }.randomElement(using: &rnd)!)
            let lamps = (0..<Int.random(in: 0...3, using: &rnd)).map { _ in
                Lamp(at: [Float.random(in: 20...620, using: &rnd), Float.random(in: 20...460, using: &rnd)], r: Float.random(in: 3...16, using: &rnd), strength: exp(Double.random(in: log(800)...log(16_000), using: &rnd)))
            }
            let lit = Int.random(in: 0...120, using: &rnd), power = Double.random(in: 1e5...1e6, using: &rnd)
            var at = SIMD2<Float>(Float.random(in: 80...560, using: &rnd), Float.random(in: 80...400, using: &rnd)), v = SIMD2<Float>.zero
            var hidden = 0, covered = 0, cover = -1, bad = 0
            for i in 0..<500 {
                v = v * 0.93 + SIMD2(Float.random(in: -1.6...1.6, using: &rnd), Float.random(in: -1.6...1.6, using: &rnd))
                at = simd_clamp(at + v, [20, 20], [620, 460])
                hidden = hidden > 0 ? hidden - 1 : (i > lit + 170 && Int.random(in: 0..<120, using: &rnd) == 0 ? Int.random(in: 5...80, using: &rnd) : 0)
                if covered > 0 { covered -= 1 } else if !lamps.isEmpty, Int.random(in: 0..<150, using: &rnd) == 0 { covered = 60; cover = Int.random(in: 0..<lamps.count, using: &rnd) }
                var all = lamps.enumerated().filter { covered == 0 || $0.offset != cover }.map(\.element)
                let on = i >= lit && hidden == 0
                if on { all.append(Lamp(at: at, r: 4, strength: power)) }
                let s = picture(room, all)
                guard i > lit + 170 else { continue }
                if on { visible += 1 }
                if let q = s.spot { if simd_distance(q, at) > 45 { bad += 1 } else if on { seen += 1 } }
            }
            if bad > 8 { wrong += 1; print("room \(n): \(bad) pictures on another light") }
        }
        print("many rooms: \(wrong) rooms wrong, seen in \(seen * 100 / max(visible, 1)) % of the pictures it is in")
        XCTAssertEqual(wrong, 0)
        XCTAssertGreaterThan(seen * 100, visible * 88)
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Two that stay equally white: one is taken, Reset view takes the other.
    func testResetTakesTheOtherOfTwoEqualLights() throws {
        let room = Room(), two = [Lamp(at: [150, 120], r: 5, strength: 1e7), Lamp(at: [480, 330], r: 5, strength: 1e7)]
        var s = LightFollower.Step()
        for _ in 0..<60 { s = picture(room, two) }
        let one = try XCTUnwrap(s.spot)
        room.follower.chooseAgain()
        for _ in 0..<60 { s = picture(room, two) }
        XCTAssertGreaterThan(simd_distance(try XCTUnwrap(s.spot), one), 200)
    }

    /// Alone it is taken again by Reset view.
    func testResetWithOneLight() {
        let room = Room(), one = [Lamp(at: [150, 120], r: 5, strength: torch)]
        for _ in 0..<60 { _ = picture(room, one) }
        room.follower.chooseAgain()
        var s = LightFollower.Step()
        for _ in 0..<60 { s = picture(room, one) }
        near(s, [150, 120])
        XCTAssertEqual(room.news, 2)
    }

    /// The hinge turns the lens by 40 degrees while nobody moves: the view stays.
    func testTheHingeDoesNotTipTheView() {
        var eye = FlatEye(), t = 0.0, lean = SIMD2<Float>.zero
        eye.steady = true
        eye.gain = 1
        for i in 0..<240 {
            t += 1.0 / 60
            let turned = i < 60 ? 0 : min(Float(i - 60) / 120, 1) * 40 * Float.pi / 180
            if i > 60, i <= 180 { eye.lensTurned(by: -40 * .pi / 180 / 120) }
            lean = eye.update(cameraPoint: SIMD3(0, 0.5 * tan(turned), 0.5), time: t)
        }
        XCTAssertEqual(lean.y, 0, accuracy: 0.03)
    }

    /// While filming the middle stays where it was taken, however long the camera stands to one side or is gone.
    func testSteadyViewerNeitherDriftsNorReturns() {
        var eye = FlatEye(), t = 0.0, lean = SIMD2<Float>.zero
        eye.steady = true
        eye.gain = 1
        func run(_ x: Float?, _ s: Double) { for _ in 0..<Int(s * 60) { t += 1.0 / 60; lean = eye.update(cameraPoint: x.map { SIMD3($0, 0, 0.5) }, time: t) } }
        run(0, 1); run(0.25, 60)
        let there = lean.x
        XCTAssertGreaterThan(there, 0.40)
        run(nil, 20)
        XCTAssertEqual(lean.x, there, accuracy: 0.01)
        run(0, 2)
        XCTAssertEqual(lean.x, 0, accuracy: 0.01)
    }
}
