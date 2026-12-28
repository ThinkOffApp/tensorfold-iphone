import CoreImage
import simd
import XCTest
@testable import CanvasCore

/// Which face is the viewer's, and what is told when only its box is there.
final class FaceFinderTests: XCTestCase {
    private typealias Seen = FaceChoice.Seen

    func testTheOneFollowedIsKeptAndSomebodyBesideIsNot() {
        let me = Seen(at: SIMD2(200, 0), across: 200), beside = Seen(at: SIMD2(-150, 0), across: 125), next = Seen(at: SIMD2(60, 0), across: 120)
        let follow = FaceChoice(at: SIMD2(205, 5), across: 200, box: 200, ago: 0.04)
        XCTAssertEqual(follow.pick([beside, me], whole: false), 1)
        XCTAssertEqual(follow.pick([beside, me], whole: true), 1)
        // The viewer turned away: the face beside them, also one that nearly touches, is somebody else.
        XCTAssertNil(follow.pick([beside, next], whole: false))
        XCTAssertNil(follow.pick([beside, next], whole: true))
        // A quick lean, and the box of a dark picture, which is drawn far too narrow.
        XCTAssertEqual(follow.pick([Seen(at: SIMD2(350, 40), across: 190)], whole: false), 0)
        XCTAssertEqual(follow.pick([Seen(at: SIMD2(230, 10), across: 115)], whole: false), 0)
    }

    func testAClearlyNearerFaceIsTheViewer() {
        let far = Seen(at: SIMD2(-300, 0), across: 90), near = Seen(at: SIMD2(300, 0), across: 210), alike = Seen(at: SIMD2(300, 0), across: 105)
        let follow = FaceChoice(at: SIMD2(-300, 0), across: 90, box: 90, ago: 0.04)
        XCTAssertEqual(follow.pick([far, near], whole: true), 1)
        XCTAssertEqual(follow.pick([far, alike], whole: true), 0)   // of two alike not first the one, then the other
    }

    func testASmallerFaceElsewhereWaits() {
        let small = Seen(at: SIMD2(-300, 0), across: 125), poster = Seen(at: SIMD2(-300, 0), across: 60), wide = Seen(at: SIMD2(-300, 0), across: 210)
        func choice(_ ago: Double?) -> FaceChoice { FaceChoice(at: nil, across: 0, box: 200, ago: ago) }
        XCTAssertEqual(choice(nil).pick([poster, small], whole: true), 1)
        XCTAssertNil(choice(0.1).pick([wide], whole: true))
        XCTAssertEqual(choice(0.4).pick([wide], whole: true), 0)
        XCTAssertNil(choice(1.2).pick([small], whole: true))
        XCTAssertEqual(choice(1.6).pick([small], whole: true), 0)
        XCTAssertNil(choice(2.5).pick([poster], whole: true))
        XCTAssertEqual(choice(3.1).pick([poster], whole: true), 0)
        XCTAssertNil(choice(9).pick([], whole: true))
    }

    // MARK: On drawn faces

    private static let size = 960, focal: Float = 900
    private struct Drawn { var x: CGFloat, across: CGFloat }

    /// A face made of ovals: enough for Vision to find it with its eyes. No picture of anybody is kept here.
    private static func draw(_ faces: [Drawn], soft: Double = 0, noise: Bool = false, quarter: Int = 0) -> CIImage {
        let n = size, c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        func skin(_ v: CGFloat) -> CGColor { CGColor(srgbRed: min(v * 1.15, 1), green: v, blue: v * 0.75, alpha: 1) }
        func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ k: CGColor) { c.setFillColor(k); c.fillEllipse(in: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)) }
        func line(_ a: CGPoint, _ b: CGPoint, _ by: CGPoint, _ w: CGFloat, _ k: CGColor) { c.setStrokeColor(k); c.setLineWidth(w); c.move(to: a); c.addQuadCurve(to: b, control: by); c.strokePath() }
        c.setLineCap(.round)
        c.setFillColor(CGColor(srgbRed: 0.4, green: 0.43, blue: 0.47, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: n, height: n))
        for f in faces {
            c.saveGState(); c.translateBy(x: CGFloat(n) / 2 + f.x, y: CGFloat(n) / 2); c.scaleBy(x: f.across / 100, y: f.across / 100)
            oval(0, 12, 118, 150, skin(0.16)); oval(0, -62, 56, 60, skin(0.55))
            c.saveGState(); c.addEllipse(in: CGRect(x: -50, y: -72, width: 100, height: 138)); c.clip()
            let shade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [skin(0.8), skin(0.7), skin(0.45)] as CFArray, locations: [0, 0.6, 1])!
            c.drawRadialGradient(shade, startCenter: CGPoint(x: -4, y: 5), startRadius: 5, endCenter: CGPoint(x: 0, y: -4), endRadius: 74, options: .drawsAfterEndLocation)
            c.restoreGState()
            for s in [CGFloat(-1), 1] {
                oval(s * 21, 9, 27, 15, skin(0.55)); oval(s * 21, 8, 20, 9, CGColor(gray: 0.95, alpha: 1)); oval(s * 21, 8, 9, 9, skin(0.25)); oval(s * 21, 8, 4.5, 4.5, CGColor(gray: 0.02, alpha: 1))
                line(CGPoint(x: s * 10, y: 20), CGPoint(x: s * 34, y: 19), CGPoint(x: s * 22, y: 27), 3.6, skin(0.18))
                line(CGPoint(x: s * 11, y: 9), CGPoint(x: s * 32, y: 8), CGPoint(x: s * 21, y: 16), 1.6, skin(0.18))
                oval(s * 5, -19, 5, 3, skin(0.28))
            }
            line(CGPoint(x: 5, y: 6), CGPoint(x: 8, y: -17), CGPoint(x: 7, y: -5), 2, skin(0.5))
            oval(0, -36, 34, 11, CGColor(srgbRed: 0.68, green: 0.33, blue: 0.32, alpha: 1))
            line(CGPoint(x: -16, y: -36), CGPoint(x: 16, y: -36), CGPoint(x: 0, y: -38), 1.5, skin(0.22))
            c.restoreGState()
        }
        var i = CIImage(cgImage: c.makeImage()!)
        let all = i.extent
        if soft > 0 { i = i.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": soft]).cropped(to: all) }
        if quarter % 4 != 0 { i = i.transformed(by: CGAffineTransform(translationX: -all.midX, y: -all.midY)).transformed(by: CGAffineTransform(rotationAngle: .pi / 2 * CGFloat(quarter))).transformed(by: CGAffineTransform(translationX: all.midX, y: all.midY)) }
        return i
    }

    private func follow(_ finder: FaceFinder, _ picture: CIImage, from: Double, for seconds: Double, known: Int? = 0) -> [FaceFinder.Found?] {
        stride(from: from, to: from + seconds, by: 1.0 / 24).map { t in autoreleasepool { finder.find(picture, known: known, focal: Self.focal, time: t) } }
    }

    private func needsVision() throws {
        guard FaceFinder().find(Self.draw([Drawn(x: 150, across: 210)]), known: 0, focal: Self.focal, time: 0)?.how == .eyes else { throw XCTSkip("this Mac's Vision does not find the drawn face") }
    }

    /// Somebody small was there first; the viewer sits down on the other side. The small one used to be kept for good.
    func testTheViewerIsTakenFromSomebodySmall() throws {
        try needsVision()
        let finder = FaceFinder(), small = Drawn(x: -260, across: 85)
        let alone = follow(finder, Self.draw([small]), from: 0, for: 1), both = follow(finder, Self.draw([small, Drawn(x: 200, across: 210)]), from: 1, for: 1.5)
        XCTAssertLessThan(try XCTUnwrap(alone.last ?? nil).middle.x, -200)
        for f in both.suffix(20) { XCTAssertGreaterThan(try XCTUnwrap(f).middle.x, 150) }
        XCTAssertGreaterThan(try XCTUnwrap(both[14]).middle.x, 150)   // within 0.6 s
    }

    /// The viewer's face is hidden for a moment and somebody sits beside them: used to go there, and to stay there for good.
    func testSomebodyBesideDoesNotTakeOver() throws {
        try needsVision()
        let finder = FaceFinder(), beside = Drawn(x: -180, across: 125), both = Self.draw([beside, Drawn(x: 190, across: 200)])
        let first = follow(finder, both, from: 0, for: 1), hidden = follow(finder, Self.draw([beside]), from: 1, for: 0.6), back = follow(finder, both, from: 1.6, for: 1)
        for f in first { XCTAssertGreaterThan(try XCTUnwrap(f).middle.x, 140) }
        for f in hidden { XCTAssertNil(f) }
        for f in back.dropFirst(6) { XCTAssertGreaterThan(try XCTUnwrap(f).middle.x, 140) }
    }

    /// So blurred that only the box is found, for five seconds: the distance is told from its width, and stays.
    func testABoxSaysItsDistanceAndKeepsIt() throws {
        try needsVision()
        let finder = FaceFinder(), viewer = [Drawn(x: 100, across: 210)]
        let far = try XCTUnwrap(follow(finder, Self.draw(viewer), from: 0, for: 1).last ?? nil).far
        let dark = follow(finder, Self.draw(viewer, soft: 10), from: 1, for: 5).compactMap { $0 }, boxes = dark.filter { $0.how == .box }
        guard boxes.count > 20 else { throw XCTSkip("the blurred face is not found as a box here (\(boxes.count) of \(dark.count))") }
        print("finder: \(boxes.count) boxes, distance \(boxes.map(\.far).min()! / far) to \(boxes.map(\.far).max()! / far) of the one before")
        for b in boxes { XCTAssertTrue(b.farKnown); XCTAssertEqual(b.far / far, 1, accuracy: 0.45) }
        XCTAssertEqual(boxes.last!.far / boxes.first!.far, 1, accuracy: 0.15)
    }

    /// Nothing has said yet which way up the picture is: a box in it does not say where the viewer is.
    func testABoxSaysNothingWhileTheTurnIsNotKnown() throws {
        try needsVision()
        for quarter in [0, 2] {   // Vision finds a drawn face upside down too, but not on its side as it does a real one
            let finder = FaceFinder()
            let boxes = follow(finder, Self.draw([Drawn(x: 100, across: 210)], soft: 10, quarter: quarter), from: 0, for: 0.5, known: nil)
            for f in boxes { XCTAssertNotEqual(f?.how, .box) }
            // Clear again, the face says it, and the place is the same whichever way the picture lies.
            let clear = follow(finder, Self.draw([Drawn(x: 100, across: 210)], quarter: quarter), from: 0.5, for: 0.4, known: nil).last ?? nil
            XCTAssertEqual(try XCTUnwrap(clear).middle.x, 100, accuracy: 15)
            XCTAssertEqual(try XCTUnwrap(clear).quarter, (4 - quarter) % 4)
        }
    }
}
