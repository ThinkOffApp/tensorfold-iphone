import CoreImage
import Vision
import simd

/// The viewer's eyes in one camera picture after another. Vision finds a face any way up, but the eyes four times more
/// exactly and closer to the edge when the picture stands upright and has a border (measured on this Mac with one photo,
/// 26 Dec 2026). Before anything the picture is made a little soft: in a dark room the noise breaks the eyes up, though
/// the face is still found (simulated, 27 Dec 2026: jumps of 4 degrees became half a degree).
///
/// The face is looked for where it must be by now, which takes about two thirds of the time and finds smaller ones; every sixth picture,
/// and when that fails, round about that place; twice a second, and when that fails too, in the whole picture (FaceChoice says
/// which face there is the viewer). When the eyes are not found (very dark, half
/// cut off) the face's box stands in, with where the eyes usually are in it.
public final class FaceFinder {
    public enum How: String, Sendable { case eyes, box }
    public struct Found: Sendable {
        /// Between the eyes, in pixels from the picture's middle, y up, with the picture stood up by `quarter`.
        public var middle: SIMD2<Float>
        /// Metres from the lens to there.
        public var far: Float
        /// False when `far` is the last one known: an eye or the box is cut by the edge. For a box it is told from its width,
        /// roughly.
        public var farKnown: Bool
        public var quarter: Int
        public var how: How
        /// The shortest way from between the eyes to the picture's edge, as a share of the shorter side.
        public var side: Float
        /// Where the box alone would have put `middle`, when both were found on their own.
        public var byBox: SIMD2<Float>?
    }

    /// Round the whole picture, as a share of its shorter side.
    static let border: Float = 0.16
    /// The whole picture with its border is made no larger than this for the search.
    static let most: Float = 1700
    /// Blur for a picture 1280 pixels across; more makes faraway eyes worse.
    static let soft: Float = 1.5

    private var turn = FaceTurn()
    /// This person's own measures, kept for the next time: how far the eyes are from the mouth and how wide the box is, in
    /// metres, and where its middle is from between the eyes, in box widths.
    private var mouthM: Float = 0.0725, boxM: Float = 0.172, boxOff = SIMD2<Float>(0, -0.13)
    /// The face taken last.
    private var last: (at: SIMD2<Float>, far: Float, time: Double, quarter: Int)?, speed = SIMD2<Float>.zero
    /// Its box's width then, as it was found.
    private var taken: (across: Float, time: Double)?
    private var missed = 0, sinceSearch = 0, lookedAll = -Double.infinity

    public init() {}

    public func reset() { turn = FaceTurn(); last = nil; taken = nil; speed = .zero; missed = 0; sinceSearch = 0; lookedAll = -.infinity }

    /// `known`: the quarter turns that stand the picture up, when the lens's place says them. `guess`: where to begin when only
    /// the face can say it. `focal`: in pixels. `time`: when the picture was taken.
    public func find(_ picture: CIImage, known: Int?, guess: Int = 0, focal: Float, time: Double) -> Found? {
        let q = known ?? turn.quarter ?? guess
        let raw = picture.extent.size, w = Float(q % 2 == 0 ? raw.width : raw.height), h = Float(q % 2 == 0 ? raw.height : raw.width)
        guard w > 32, h > 32, focal > 10 else { return nil }
        // Upright, soft, and going on past its edges; its middle at zero.
        let stood = picture.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": Self.soft * min(w, h) / 1280])
            .cropped(to: picture.extent).clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -picture.extent.midX, y: -picture.extent.midY))
            .transformed(by: Self.turned(q))
        func long(_ m: SIMD2<Float>) -> Float { simd_length(SIMD3(m.x / focal, m.y / focal, 1)) }
        func between(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            acos(min(simd_dot(simd_normalize(SIMD3(a.x / focal, a.y / focal, 1)), simd_normalize(SIMD3(b.x / focal, b.y / focal, 1))), 1))
        }
        func out(_ p: SIMD2<Float>, _ by: Float) -> Bool { abs(p.x) > w / 2 - by || abs(p.y) > h / 2 - by }

        if let l = last, time - l.time > 2 || l.quarter != q { last = nil; speed = .zero }
        var face: Face?, given = false
        func all() -> [Face] {
            let side = max(w, h) + 2 * min(w, h) * Self.border
            sinceSearch = 0; lookedAll = time
            return Self.search(stood, at: .zero, side: side, size: min(side, Self.most))
        }
        func pick(_ faces: [Face], at: SIMD2<Float>?, across: Float, whole: Bool) -> Face? {
            let choice = FaceChoice(at: at, across: across, box: taken?.across ?? across, ago: taken.map { time - $0.time })
            return choice.pick(faces.map { FaceChoice.Seen(at: $0.boxMiddle, across: $0.across) }, whole: whole).map { faces[$0] }
        }
        if let l = last {
            let at = l.at + speed * Float(min(time - l.time, 0.2)), across = boxM * focal * long(at) / l.far
            func fits(_ f: Face) -> Bool { simd_distance(f.middle ?? f.boxMiddle - boxOff * f.across, at) < across * (0.3 + 0.3 * Float(missed)) }
            // Followed closely, whoever is followed would be kept for good: the viewer may be somebody else in the picture.
            let seen = time - lookedAll > 0.5 ? pick(all(), at: at + boxOff * across, across: across, whole: true) : nil
            if let seen, seen.middle != nil || !fits(seen) { face = seen }
            if face == nil, missed == 0, sinceSearch < 6, let f = Self.marks(stood, at: at + boxOff * across, across: across), f.middle != nil, f.sure > 0.85, fits(f) {
                face = f; given = true; sinceSearch += 1
            }
            if face == nil {
                let near = Self.search(stood, at: at + boxOff * across, side: across * (3 + min(Float(missed) * 0.5, 2)), size: 512)
                face = pick(near, at: at + boxOff * across, across: across, whole: false) ?? seen
                sinceSearch = 0
            }
        }
        if face == nil, last == nil || missed % 3 == 1, lookedAll < time { face = pick(all(), at: nil, across: 0, whole: true) }
        guard let f = face else { missed += 1; return nil }

        let boxed = f.boxMiddle - boxOff * f.across
        var middle: SIMD2<Float>, far: Float, farKnown = true, how = How.eyes
        if let m = f.middle, let a = f.a, let b = f.b {
            let says = f.mouth.flatMap { turn.see(up: FaceTurn.turned(m - $0, 4 - q)) }
            if known == nil, let says, says != q { last = nil; return nil }   // the next picture is stood up that way
            middle = m
            let gap = max(between(a, b), 1e-4), byGap = 0.063 / gap
            far = byGap
            if let mouth = f.lips {
                // Each only gets shorter, the gap when the head turns and the way to the mouth when it nods: the nearer of
                // the two is right.
                let k = max(between(m, mouth), 1e-4)
                far = min(byGap, mouthM / k)
                mouthM += (min(max(byGap * k, 0.062), 0.085) - mouthM) * (byGap * k < mouthM * 1.03 ? 0.02 : 0.002)
            }
            let edge = f.apart * 0.15
            if out(a, edge) || out(b, edge) {   // the outer eye is cut off and only guessed: so would the distance be
                farKnown = false
                far = last?.far ?? far
            } else if !given, !out(f.boxMiddle, f.across / 2) {
                boxOff += ((f.boxMiddle - m) / f.across - boxOff) * 0.15
                boxM += (min(max(f.across * far / focal / long(m), 0.12), 0.24) - boxM) * 0.1
            }
        } else {
            how = .box
            middle = boxed
            far = boxM * focal * long(middle) / f.across
            // Half a face has a narrower box, and its middle is not the face's.
            if out(f.boxMiddle, f.across / 2) {
                farKnown = false
                if let l = last { far = l.far; middle = f.boxMiddle - boxOff * (boxM * focal * long(l.at) / l.far) }
            }
        }
        far = min(max(far, 0.16), EyePoint.furthest)
        let side = min(w * 0.5 - abs(middle.x), h * 0.5 - abs(middle.y)) / min(w, h)
        guard side > -0.04 else { missed += 1; return nil }
        if let l = last {
            let dt = Float(max(time - l.time, 0.01))
            speed = missed > 3 ? .zero : speed + ((middle - l.at) / dt - speed) * 0.6
        }
        last = (middle, far, time, q); taken = (f.across, time); missed = 0
        // While nothing has said which way up the picture is, a box is only a place to look closer at.
        if how == .box, known == nil, turn.quarter == nil { return nil }
        return Found(middle: middle, far: far, farKnown: farKnown, quarter: q, how: how, side: side, byBox: how == .eyes && !given ? boxed : nil)
    }

    // MARK: Vision

    /// One face in upright picture coordinates.
    private struct Face {
        var boxMiddle: SIMD2<Float>, across: Float, sure: Float = 0
        /// The eyes, and between them; nothing when what was found cannot be eyes.
        var a: SIMD2<Float>?, b: SIMD2<Float>?, middle: SIMD2<Float>?, apart: Float = 0
        var lips: SIMD2<Float>?, mouth: SIMD2<Float>?
    }

    private static func read(_ o: VNFaceObservation, at: SIMD2<Float>, side: Float) -> Face {
        let box = o.boundingBox
        func place(_ x: CGFloat, _ y: CGFloat) -> SIMD2<Float> { at + SIMD2(Float(x) - 0.5, Float(y) - 0.5) * side }
        func centre(_ r: VNFaceLandmarkRegion2D?) -> SIMD2<Float>? {
            guard let r, r.pointCount > 0 else { return nil }
            let p = r.normalizedPoints, n = CGFloat(r.pointCount)
            return place(box.minX + p.map(\.x).reduce(0, +) / n * box.width, box.minY + p.map(\.y).reduce(0, +) / n * box.height)
        }
        var f = Face(boxMiddle: place(box.midX, box.midY), across: Float(box.width) * side)
        guard let m = o.landmarks, f.across > 8 else { return f }
        f.sure = m.confidence
        f.lips = centre(m.outerLips)
        f.mouth = f.lips ?? centre(m.nose)
        if let a = centre(m.leftPupil) ?? centre(m.leftEye), let b = centre(m.rightPupil) ?? centre(m.rightEye) {
            let middle = (a + b) * 0.5, apart = simd_distance(a, b), share = apart / f.across
            // In noise the eyes come out on top of each other or outside the face: not eyes.
            if share > 0.26, share < 0.67, simd_distance(middle, f.boxMiddle) < f.across * 0.6 { f.a = a; f.b = b; f.middle = middle; f.apart = apart }
        }
        return f
    }

    /// A square of the picture, `side` pixels round `at`, made `size` pixels large.
    private static func part(_ stood: CIImage, _ at: SIMD2<Float>, _ side: Float, _ size: Float) -> VNImageRequestHandler {
        let s = CGFloat(size / side)
        return VNImageRequestHandler(ciImage: stood
            .transformed(by: CGAffineTransform(translationX: CGFloat(side / 2 - at.x), y: CGFloat(side / 2 - at.y)))
            .transformed(by: CGAffineTransform(scaleX: s, y: s), highQualityDownsample: s < 0.6)
            .cropped(to: CGRect(x: 0, y: 0, width: CGFloat(size.rounded()), height: CGFloat(size.rounded()))), orientation: .up)
    }

    /// Every face there; the eyes of the widest three.
    private static func search(_ stood: CIImage, at: SIMD2<Float>, side: Float, size: Float) -> [Face] {
        let handler = part(stood, at, side, size), boxes = VNDetectFaceRectanglesRequest(), marks = VNDetectFaceLandmarksRequest()
        try? handler.perform([boxes])
        guard let found = boxes.results, !found.isEmpty else { return [] }
        marks.inputFaceObservations = Array(found.sorted { $0.boundingBox.width > $1.boundingBox.width }.prefix(3))
        try? handler.perform([marks])
        return (marks.results ?? found).map { read($0, at: at, side: side) }
    }

    /// The eyes of a face that is taken to be `across` wide round `at`: no search. `sure` tells whether there is one.
    private static func marks(_ stood: CIImage, at: SIMD2<Float>, across: Float) -> Face? {
        let marks = VNDetectFaceLandmarksRequest()
        marks.inputFaceObservations = [VNFaceObservation(boundingBox: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))]
        try? part(stood, at, across * 2, 320).perform([marks])
        return marks.results?.first.map { read($0, at: at, side: across * 2) }
    }

    private static func turned(_ q: Int) -> CGAffineTransform {
        switch ((q % 4) + 4) % 4 {
        case 1: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        case 2: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
        case 3: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        default: return .identity
        }
    }
}

/// Which of the faces in a picture is the viewer: the one followed so far, unless somebody clearly nearer is there too.
struct FaceChoice {
    struct Seen { var at: SIMD2<Float>, across: Float }
    /// Where the middle of their box must be by now; nil when that is not known.
    var at: SIMD2<Float>?
    /// How wide their box must be by the distance, and how wide the last one was found: in the dark it is drawn narrower.
    var across: Float, box: Float
    /// Seconds since they were last found; nil when nobody was.
    var ago: Double?

    /// `whole`: these are all there are in the whole picture, not only those round about the place.
    func pick(_ all: [Seen], whole: Bool) -> Int? {
        let big = all.indices.max { all[$0].across < all[$1].across }
        if let at {
            func off(_ i: Int) -> Float { simd_distance(all[i].at, at) / across }
            // At the place itself a box may be told far too narrow or too wide. Beside it is another person's place, unless it is
            // as wide.
            let fits = all.indices.filter { i in
                let share = [all[i].across / across, all[i].across / box]
                return off(i) < 0.5 && share.contains { $0 > 0.45 && $0 < 2.2 }
                    || off(i) < 1 + Float(min((ago ?? 0) * 6, 1)) && share.contains { $0 > 0.7 && $0 < 1.5 }
            }
            if let near = fits.min(by: { off($0) < off($1) }) { return whole && all[big!].across > all[near].across * 1.3 ? big : near }
            return whole && big.map { all[$0].across > box * 1.3 } == true ? big : nil
        }
        guard whole, let big else { return nil }
        guard let ago else { return big }
        // Not where they were: the widest, but at once only a wider one. Another is a person beside or behind them, or a poster,
        // and the viewer is given a while to come back.
        let share = all[big].across / max(box, 1), waits = share > 1.3 ? 0 : share > 0.8 ? 0.3 : share > 0.55 ? 1.5 : 3
        return ago >= waits ? big : nil
    }
}
