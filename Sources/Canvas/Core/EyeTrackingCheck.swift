import simd

/// Local fold-stage diagnostics. No images or landmarks enter the event log, only how far the viewer leaned and sat, in
/// degrees and centimetres.
struct EyeTrackingCheck {
    private var started: Double?
    private var firstCamera: Float?
    private var firstStage: Float?
    private var frames = 0, used = 0
    private var cameraMoved = false, stageMoved = false
    private var ways: Set<String> = []
    private var lastSummary = ""
    private var low = SIMD2<Float>(repeating: 99), high = SIMD2<Float>(repeating: -99), far: Float?

    /// Report a significant horizontal lean separately from a change in the rendered viewpoint.
    /// Count frames supplied with a fresh point, excluding the spring's return after tracking loss.
    mutating func record(cameraX: Float?, stageX: Float, lean: SIMD2<Float> = .zero, lost: String? = nil, far: Float? = nil, time: Double) -> String? {
        if started == nil { started = time }
        frames += 1
        low = simd_min(low, lean); high = simd_max(high, lean)
        if let far { self.far = far }
        if let x = cameraX {
            used += 1
            if abs(lean.x) > 0.09 { ways.insert(lean.x > 0 ? "right" : "left") }
            if abs(lean.y) > 0.09 { ways.insert(lean.y > 0 ? "up" : "down") }
            if let firstCamera, let firstStage {
                cameraMoved = cameraMoved || abs(x - firstCamera) >= 0.02
                stageMoved = stageMoved || abs(stageX - firstStage) >= 0.01
            } else {
                firstCamera = x
                firstStage = stageX
            }
        }
        guard let started, time - started >= 2 else { return nil }
        let status = used == 0 ? "none" : used == frames ? "continuous" : "partial"
        var summary = "eye input \(status), lateral change camera \(cameraMoved), stage \(stageMoved)"
        if !ways.isEmpty { summary += ", leaned " + ways.sorted().joined(separator: " and ") }
        if used < frames, let lost { summary += ", lost " + lost }
        var line = "\(summary), \(used)/\(frames) render frames with fresh input"
        if let far = self.far {
            func d(_ v: Float) -> Int { Int((v * 180 / .pi).rounded()) }
            line += ", eyes \(Int((far * 100).rounded())) cm away, view \(d(low.x)) to \(d(high.x))° sideways, \(d(low.y)) to \(d(high.y))° up"
        }
        let changed = summary != lastSummary
        self = Self()
        lastSummary = summary
        return changed ? line : nil
    }
}
