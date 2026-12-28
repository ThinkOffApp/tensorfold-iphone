import simd

/// The hinge's angle and the lens's place as the fold is drawn and as the camera's points are placed. Both are told in
/// steps: the hinge wobbles by a degree in a hand, and the region round the lens changes its size with the status bar.
/// Neither moves the scene in one step, and a real turn of the hinge is followed within about a tenth of a second.
public struct FoldEase: Sendable {
    public struct Now: Sendable {
        /// What is drawn.
        public var stage: FoldStage
        /// The wall and the lens on it as they really are now, for placing what the camera sees.
        public var wall: PanelQuad, lens: SIMD3<Float>
    }
    /// Degrees a told angle may differ from the last before it counts at once; less is averaged.
    static let quiet: Float = 0.3

    private var angle: Float?, told = 0.0
    private var drawn = Eased(), real = Eased(), lensX = Eased(), lensY = Eased()

    public init() {}

    public mutating func update(hinge: Float, lens: SIMD2<Float>, split: Float, time: Double) -> Now {
        var a = angle ?? hinge
        a += (hinge - a) * Float(min(max(time - told, 0), 0.1)) / 0.6
        a = min(max(a, hinge - Self.quiet), hinge + Self.quiet)
        angle = a; told = time
        let stage = FoldStage(hingeDegrees: drawn.toward(a, rate: 40, time: time), splitFraction: split)
        let now = FoldStage(hingeDegrees: real.toward(a, rate: 200, time: time), splitFraction: split)
        let at = SIMD2(lensX.toward(lens.x, rate: 5, time: time), lensY.toward(lens.y, rate: 5, time: time))
        return Now(stage: stage, wall: now.wallPanel, lens: now.onWall(x: at.x, y: at.y))
    }
}

/// The lens's place in the view, from the regions the system keeps free of content. The lens does not move on the glass,
/// but its region does: on a tester's iPhone (27 Dec 2026) it was 84, 144 or 202 points wide with its outer end always at the
/// same place, and at times only another region, on the other side, was told.
public struct LensPlace: Sendable {
    /// 0 to 1 from the view's left and top.
    public private(set) var at: SIMD2<Float>
    public init(guess: SIMD2<Float> = SIMD2(0.93, 0.05)) { at = guess }

    public struct Region: Sendable {
        var left, top, width, height: Float
        public init(left: Float, top: Float, width: Float, height: Float) { self.left = left; self.top = top; self.width = width; self.height = height }
    }

    public mutating func see(_ regions: [Region], width: Float, height: Float) {
        guard width > 1, height > 1 else { return }
        let places = regions.filter { $0.width > 1 && $0.height > 1 }.map { r -> SIMD2<Float> in
            // As wide as high at its outer end: the rest is room for other things.
            let half = min(r.width, r.height) / 2
            return SIMD2(r.left + r.width / 2 > width / 2 ? r.left + r.width - half : r.left + half, r.top + half) / SIMD2(width, height)
        }
        guard let near = places.min(by: { simd_distance($0, at) < simd_distance($1, at) }), simd_distance(near, at) < 0.25 else { return }
        at = near
    }
}
