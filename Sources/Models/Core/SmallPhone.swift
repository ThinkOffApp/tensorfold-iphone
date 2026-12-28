import Foundation

/// Phones with 8 GB of memory (iPhone 15 Pro and 16 Pro families). TestFlight testers on a 15 and a 16 Pro Max reported
/// the app closing right after loading (0.5 to 0.7): the sizes measured on the 12 GB iPhone Duo were given to them whole,
/// because the app's own limit (5.98 GiB) leaves room for them, but the phone does not. The file-mapped weights
/// (1.2 GB) and the rest of iOS are not in that limit.
public enum SmallPhone {
    public static func isSmall(physicalBytes: UInt64) -> Bool { physicalBytes < 10 << 30 }

    public static let isThis = isSmall(physicalBytes: ProcessInfo.processInfo.physicalMemory)

    /// Fast mode's expert cache. 1536 MB is the size that stopped the crash on the 16 Pro Max of a user whose app closed
    /// itself at 4096 (25 Dec 2026). Our own 16 Pro Max also ran 2560 (11 Dec 2026: 11.1 tok/s against 9.2-9.9 at 1536),
    /// so it can be chosen, but an app that stays open comes first. 4096 MB is from the Duo.
    public static func fastCacheMB(small: Bool) -> Int { small ? 1536 : 4096 }

    public static func fastChoicesMB(small: Bool) -> [Int] {
        small ? [1024, 1536, 2048, 2560] : [1024, 1536, 2048, 2560, 3008, 3584, 4096]
    }

    /// A larger size saved by an earlier version, not offered here any more, becomes the default.
    public static func clampFast(_ wantedMB: Int, small: Bool) -> Int {
        small && wantedMB > 2560 ? fastCacheMB(small: true) : wantedMB
    }

    /// Tokens read in one pass. Passes of 512 take about 450 MB less at the peak than passes of 4096 (Duo, 22 Dec 2026),
    /// and read a long prompt about half as fast.
    public static func promptPass(small: Bool) -> String { small ? "512" : "4096" }

    /// Inkling 2: a 15 Pro Max ended its first question with GpuFailed at a 3776 MB cache (0.7.1).
    public static func inklingCacheMB(small: Bool) -> Int { small ? 2048 : 3840 }

    /// What Inkling may plan with: the app's free memory, on a small phone never more than the GPU's own working set.
    public static func inklingRoomMB(availableMB: Int, gpuMB: Int, small: Bool) -> Int {
        small && gpuMB > 0 && availableMB > 0 ? min(availableMB, gpuMB) : availableMB
    }
}
