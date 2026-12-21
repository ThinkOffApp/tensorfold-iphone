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

/// One orientation per Vision request. Once one works, keep trying it on alternate
/// frames while searching for another. Brief ARKit recoveries don't erase it.
struct EyeProbes {
    private(set) var index = 0
    private var preferred: Int?
    private var next = 0
    private var misses = 0

    mutating func record(usable: Bool, count: Int) {
        if usable {
            preferred = index
            next = (index + 1) % count
            misses = 0
            return
        }
        misses += 1
        guard let preferred else {
            index = (index + 1) % count
            return
        }
        if misses <= 3 || index != preferred {
            index = preferred
        } else {
            if next == preferred { next = (next + 1) % count }
            index = next
            next = (next + 1) % count
        }
    }
}
