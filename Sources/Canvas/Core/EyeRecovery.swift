/// Prefer ARKit, but leave enough of the 400 ms freshness window for Vision to take over.
struct EyeFallback {
    private var lastGoodOrStart: Double?
    private var usingVision = false
    private var nativeRun = 0

    mutating func needsVision(at time: Double, hasUsablePoint: Bool) -> Bool {
        // One fleeting ARKit anchor must not replace a working Vision point.
        if usingVision {
            nativeRun = hasUsablePoint ? nativeRun + 1 : 0
            guard nativeRun >= 4 else { return true }
            usingVision = false
            nativeRun = 0
        }
        if hasUsablePoint || lastGoodOrStart == nil { lastGoodOrStart = time }
        if let lastGoodOrStart { usingVision = time >= lastGoodOrStart + 0.15 }
        return usingVision
    }
}
