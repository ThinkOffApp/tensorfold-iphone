/// Local fold-stage diagnostics. No images, landmarks or coordinates enter the event log.
struct EyeTrackingCheck {
    private var started: Double?
    private var firstCamera: Float?
    private var firstStage: Float?
    private var frames = 0, used = 0
    private var cameraMoved = false, stageMoved = false
    private var lastSummary = ""

    /// Report a significant horizontal lean separately from a change in the rendered viewpoint.
    /// Count frames supplied with a fresh point, excluding the spring's return after tracking loss.
    mutating func record(cameraX: Float?, stageX: Float, time: Double) -> String? {
        if started == nil { started = time }
        frames += 1
        if let x = cameraX {
            used += 1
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
        let summary = "eye input \(status), lateral change camera \(cameraMoved), stage \(stageMoved)"
        let line = "\(summary), \(used)/\(frames) render frames with fresh input"
        let changed = summary != lastSummary
        self = Self()
        lastSummary = summary
        return changed ? line : nil
    }
}
