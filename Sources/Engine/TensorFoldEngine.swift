import Darwin
import Foundation

/// Supported on-device TensorFold MoE models.
public enum ModelFamily: String, CaseIterable, Identifiable, Sendable {
    case qwen4
    /// Inkling 2 Mini in EXL3 3.1 bits (turboderp's sc_3.10bpw, 11.1 GB), on the Metal EXL3 engine (libtfinkling2.a).
    case inkling2Exl3 = "inkling2-exl3"

    public var id: String { rawValue }

    /// Whether this build's engine runs the model.
    public var engineReady: Bool {
        switch self {
        case .qwen4: return true
        case .inkling2Exl3: return true
        }
    }

    /// Test switch: list models whose engine is not in the build yet, to try the picker and the download.
    /// `-tf.showUnreadyModels YES` at launch, or TF_ALL_MODELS in the environment.
    public static let showUnreadyKey = "tf.showUnreadyModels"

    /// The models this build shows and offers for download.
    public static var offered: [ModelFamily] {
        let all = ProcessInfo.processInfo.environment["TF_ALL_MODELS"] != nil
            || UserDefaults.standard.bool(forKey: showUnreadyKey)
        return allCases.filter { $0.engineReady || all }
    }

    public var displayName: String {
        switch self {
        case .qwen4: return "Qwen4-35B-A3B"
        case .inkling2Exl3: return "Inkling 2 Mini (EXL3)"
        }
    }

    public var shortName: String {
        switch self {
        case .qwen4: return "Qwen4"
        case .inkling2Exl3: return "Inkling 2"
        }
    }

    public var specSubtitle: String {
        switch self {
        case .qwen4: return FastMode.isOn ? "35B MoE · Q4 + NVFP4 · fast mode" : "35B MoE · Q8 + NVFP4"
        case .inkling2Exl3: return "Looped MoE · EXL3 3.1 bits"
        }
    }

    public var cacheDefaultsKey: String {
        switch self {
        // ".v2": the measured defaults changed on 8 Dec 2026; a size stored under the old key is not carried over.
        // Fast mode keeps a size of its own: its weights leave room for a larger cache than the normal mode has.
        // Fast ".v2": its measured default moved from 1536 to 2560 MB on 11 Dec 2026.
        case .qwen4: return FastMode.isOn ? "tf.qwen4.fastCacheMB.v2" : "tf.qwen4.expertCacheMB.v2"
        case .inkling2Exl3: return "tf.inkling2exl3.expertCacheMB"
        }
    }

    public var defaultCacheMB: Int {
        switch self {
        // Sizes of the fastest measured runs on the iPhone 16 Pro Max (8 Dec 2026; fast mode 9 Dec 2026).
        case .qwen4: return FastMode.isOn ? FastMode.cacheMB : 1536
        // iPhone Duo (14 Dec 2026, test app): 3840 MB 15.2 tok/s (peak 5.65 GiB), 3584 MB 14.2, 1024 MB 13.9.
        // EngineMemory.effectiveCacheMB caps it on a phone with less free memory.
        case .inkling2Exl3: return 3840
        }
    }

    public var cacheChoicesMB: [Int] {
        switch self {
        // Nothing above 2048: on the 8 GB iPhone 16 Pro Max a 3072 MB cache ran the whole phone out of memory
        // and 2560 MB was slower than 1536 MB (9 Dec 2026). The limit is the phone's memory, not the app's.
        // Fast mode: its always-loaded weights are 1.1 GB smaller. With the 2-bit expert file (iPhone 16 Pro Max,
        // 11 Dec 2026, forced 400): 1536 MB 9.2-9.9 tok/s, 2560 MB 11.1 tok/s (peak 4.21 GiB), 3008 MB 11.6 tok/s
        // (peak 4.65 GiB). 3008 is offered to try in the app; the default stays 2560.
        case .qwen4: return FastMode.isOn ? FastMode.cacheChoicesMB : [256, 512, 1024, 1536, 2048]
        case .inkling2Exl3: return [1024, 1536, 2048, 2560, 3072, 3584, 3840]
        }
    }

    /// Estimated non-cache engine RAM footprint (MB) at 4K context, used to cap cache safely below jetsam.
    public var engineNeedMB: Int {
        switch self {
        case .qwen4: return FastMode.isOn ? 1800 : 2900
        // iPhone Duo (14 Dec 2026): a 3840 MB cache peaked at 5.65 to 5.75 GiB, so about 1.9 GB besides the cache.
        case .inkling2Exl3: return 1900
        }
    }

    public var greedyPromptTokens: [UInt32] { [9419] }
    public var greedyNewTokens: Int { 32 }

    public var greedyReferenceIds: [UInt32] {
        switch self {
        case .qwen4:
            return [11, 353, 2688, 4313, 310, 1236, 264, 4145, 1746, 1332, 488, 599, 310, 4066, 383, 264,
                    3037, 310, 1236, 264, 3542, 7538, 13, 353, 599, 279, 1970, 364, 279, 3542, 28055, 11]
        case .inkling2Exl3:
            return []   // set from the Mac Metal EXL3 reference once the phone engine runs
        }
    }

    public var missingModelHint: String {
        switch self {
        case .qwen4:
            return "No Qwen4 model found. Copy the Qwen4-35B-A3B-NVFP4 folder (with config.json) into the app's Documents."
        case .inkling2Exl3:
            return "No Inkling 2 Mini EXL3 model found. Download it from the model list."
        }
    }
}

/// Engine-level configuration passed on load (never ignored by the UI layer).
public struct EngineConfig: Sendable {
    public let modelDir: URL
    public let contextTokens: Int
    public let cacheMB: Int
    public let forecastExperts: Int

    public init(modelDir: URL, contextTokens: Int = 4096, cacheMB: Int, forecastExperts: Int = 2) {
        self.modelDir = modelDir
        self.contextTokens = contextTokens
        self.cacheMB = cacheMB
        self.forecastExperts = forecastExperts
    }
}

/// Unified telemetry returned by load and generate calls across all TensorFold backends.
public struct TurnStats: Sendable {
    public var rc: Int32 = 0
    public var loadSeconds: Double = 0
    public var prefillSeconds: Double = 0
    public var decodeSeconds: Double = 0
    public var prefillTokPerSec: Double = 0
    public var decodeTokPerSec: Double = 0
    public var promptTokens: Int = 0
    public var generatedTokens: Int = 0
    public var contextTokens: Int = 0
    public var peakFootprintBytes: UInt64 = 0
    public var currentFootprintBytes: UInt64 = 0
    public var errorName: String = ""
    /// From a load: what the stats line should say about it (fast mode's expert source when it is not the 2-bit file).
    public var note: String = ""
}

public struct GreedyCheckResult: Sendable {
    public let lines: [String]
    public let matched: Bool
}

public enum EngineError: Error, LocalizedError {
    case loadFailed(String)
    case resetFailed(String)
    case notLoaded

    public var errorDescription: String? {
        switch self {
        case .loadFailed(let msg): return "load failed: \(msg)"
        case .resetFailed(let msg): return "reset failed: \(msg)"
        case .notLoaded: return "engine not loaded"
        }
    }
}

/// Shared minimal interface matching the cross-platform TensorFold mobile contract:
/// load, set cache MB (via EngineConfig), generate with token callback, reset, close, and telemetry.
public protocol TensorFoldEngine: AnyObject, Sendable {
    var family: ModelFamily { get }
    var isLoaded: Bool { get }
    func load(config: EngineConfig) throws -> TurnStats
    func generate(prompt: String, maxTokens: Int, temperature: Float, onToken: @escaping (String) -> Bool) -> TurnStats
    func reset() throws
    func close()
    func greedyCheck(config: EngineConfig) -> GreedyCheckResult
    /// Processes the part every conversation starts with (the system message) ahead of the first turn, so that
    /// turn only has the user's words left to process. Call it on the engine's queue after `load` and `reset`.
    func prime() -> TurnStats
}

public extension TensorFoldEngine {
    func prime() -> TurnStats { TurnStats(rc: 0) }
}

/// Qwen4 fast mode: the always-loaded weights as 4-bit codes instead of 8-bit ones (1.2 GB instead of 2.3 GB), and
/// the memory that frees given to the expert cache. Faster (iPhone 16 Pro Max, cool, 9 Dec 2026: a five-sentence
/// story at 8.3 tok/s against 6.8) and less exact: fed the same 192 tokens on a Mac, it chose the same next token
/// as the full-precision weights in 87% of the steps, where the normal mode's 8-bit weights do in 97%. Off unless
/// the user turns it on; the choice is stored, and `-tf.qwen4.fastMode YES` at launch sets it for one run.
public enum FastMode {
    public static let defaultsKey = "tf.qwen4.fastMode"
    public static var isOn: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }
    /// iPhone 16 Pro Max, 2-bit expert file, forced 400 (11 Dec 2026): 2560 MB with 4 experts read ahead 11.11 and
    /// 11.12 tok/s, peak 4.21 GiB, against 9.20 and 9.91 at 1536 MB with 2. A size the user picked stays; on a phone
    /// with less free memory EngineMemory.effectiveCacheMB caps it as before.
    public static let cacheMB = 2560
    public static let cacheChoicesMB = [1024, 1536, 2048, 2560, 3008]
    /// Experts read ahead per layer (TF_QWEN4_EXPERT_FORECAST) in fast mode; exact mode keeps EngineConfig's 2.
    public static let forecastExperts = 4
    /// The file the 4-bit weights are mapped from, beside the model like the 8-bit one.
    public static let residentFile = "tf-resident-q4.bin"

    /// The routed experts at 2 bits, converted once from the model's 4-bit ones into a file beside it
    /// (TF_QWEN4_EXPERT_Q2_FILE): a cache miss then reads half the bytes and converts nothing. Written by the engine
    /// at the first fast-mode load (on the iPhone 16 Pro Max: 18.4 s), as NAME.part renamed when complete.
    public static let q2FileName = "Qwen4-35B-A3B-NVFP4.experts_q2"
    /// Its size for Qwen4-35B-A3B: a 16 KiB header and 10280 keys of 768 KiB (7.53 GiB).
    public static let q2FileBytes: Int64 = 16_384 + 10_280 * 786_432
    /// Free space kept on top of the file, so writing it never fills the phone.
    public static let q2FreeMarginBytes: Int64 = 2 << 30
    /// The drafting head's 4-bit experts (TF_QWEN4_MTP with TF_QWEN4_MTP_EXPERTS): drafting is switched on only
    /// when this file is beside the model, since without it the head would map 1.5 GiB of BF16 experts.
    public static let mtpExpertsFile = "mtp_experts_nvfp4.safetensors"
    /// MTP depth 1 in fast mode (one drafted token a forward, the same replies as without it). Off: on the iPhone 16
    /// Pro Max with the lanes GEMV it measured 9.7 tok/s against 10.1 without (11 Dec 2026), although it gained
    /// before the lanes GEMV (6.51 -> 7.50) and on the Mac. Even when on, it needs the head's file beside the model.
    public static let mtp = false

    /// Where fast mode's routed experts come from at the next load.
    public enum Experts: Equatable {
        /// 2-bit codes from the file beside the model.
        case twoBitFile
        /// The same, after the engine writes the file during this load (first use).
        case writeTwoBitFile
        /// The model's 4-bit experts: there is no room for the file. `note` says so in the stats line.
        case fourBit(note: String)
    }

    public static func q2URL(in dir: URL) -> URL { dir.appendingPathComponent(q2FileName) }
    public static func q2PartURL(in dir: URL) -> URL { dir.appendingPathComponent(q2FileName + ".part") }

    /// Free space for writing the file: what the volume offers for important use, plus a leftover NAME.part of an
    /// interrupted write (the engine truncates it).
    public static func freeBytesForQ2(in dir: URL) -> Int64 {
        let free = (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? 0
        let part = (try? FileManager.default.attributesOfItem(atPath: q2PartURL(in: dir).path)[.size] as? NSNumber)?.int64Value ?? 0
        return free + part
    }

    public static func experts(in dir: URL) -> Experts {
        if FileManager.default.fileExists(atPath: q2URL(in: dir).path) { return .twoBitFile }
        let free = freeBytesForQ2(in: dir)
        let need = q2FileBytes + q2FreeMarginBytes
        if free >= need { return .writeTwoBitFile }
        return .fourBit(note: String(format: "4-bit experts: the 2-bit file needs %.1f GB free, %.1f GB is",
                                     Double(need) / 1e9, Double(max(free, 0)) / 1e9))
    }

    /// While the engine writes the file: how much of it is written (0...1), else nil.
    public static func q2WriteProgress(in dir: URL) -> Double? {
        guard let n = (try? FileManager.default.attributesOfItem(atPath: q2PartURL(in: dir).path)[.size] as? NSNumber)?.int64Value
        else { return nil }
        return min(1, Double(n) / Double(q2FileBytes))
    }
}

public enum EngineMemory {
    public static func footprint() -> (now: UInt64, peak: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, 0) }
        let peak = info.ledger_phys_footprint_peak > 0 ? UInt64(info.ledger_phys_footprint_peak) : info.phys_footprint
        return (info.phys_footprint, peak)
    }

    public static func availableBytes() -> UInt64 {
        UInt64(os_proc_available_memory())
    }

    public static func formatGiB(_ bytes: UInt64) -> String {
        String(format: "%.2f GiB", Double(bytes) / 1073741824.0)
    }

    public static func formatMB(_ mb: Int) -> String {
        mb >= 1024 ? String(format: "%.1f GB", Double(mb) / 1024.0) : "\(mb) MB"
    }

    /// Computes effective cache size in MB: reads user preference (or env override), capped to fit process memory.
    /// The cache the user's setting (or the mode's default) asks for, before fitting it to free memory. Measure the
    /// fit only once the old engine is closed: while it is loaded, its own memory makes the free space look tiny.
    public static func wantedCacheMB(for family: ModelFamily) -> Int {
        let stored = UserDefaults.standard.integer(forKey: family.cacheDefaultsKey)
        return stored > 0 ? stored : family.defaultCacheMB
    }

    public static func effectiveCacheMB(for family: ModelFamily, requestedMB: Int? = nil) -> Int {
        let stored = UserDefaults.standard.integer(forKey: family.cacheDefaultsKey)
        let want = requestedMB ?? (stored > 0 ? stored : family.defaultCacheMB)
        let availableMB = Int(availableBytes() / 1048576)
        guard availableMB > 0 else { return want }
        let fits = max(128, (availableMB - family.engineNeedMB) / 64 * 64)
        return min(want, fits)
    }
}

/// Discovers model directories placed in the app's Documents folder by inspecting config.json and folder names.
public enum ModelDiscovery {
    public static func directory(for family: ModelFamily) -> URL? {
        #if targetEnvironment(simulator)
        if SimulatorStandInEngine.isRequested { return SimulatorStandInEngine.modelDirectory }
        #endif
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var candidates: [URL] = []
        if FileManager.default.fileExists(atPath: docs.appendingPathComponent("config.json").path) {
            candidates.append(docs)
        }
        let kids = (try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil)) ?? []
        // A folder ending in .partial is a model download that is not complete and verified yet: never a model.
        for kid in kids where !kid.lastPathComponent.hasSuffix(".partial")
            && FileManager.default.fileExists(atPath: kid.appendingPathComponent("config.json").path) {
            candidates.append(kid)
        }
        // Prefer an exact family match via config.json model_type / architectures or folder name.
        if let exact = candidates.first(where: { matches(url: $0, family: family) }) {
            return exact
        }
        // If only one model folder exists and no other family claims it, only return it if it matches.
        return nil
    }

    public static func availableFamilies() -> [ModelFamily] {
        ModelFamily.offered.filter { directory(for: $0) != nil }
    }

    private static func matches(url: URL, family: ModelFamily) -> Bool {
        let name = url.lastPathComponent.lowercased()
        let configURL = url.appendingPathComponent("config.json")
        var modelType = ""
        if let data = try? Data(contentsOf: configURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            modelType = (obj["model_type"] as? String ?? "").lowercased()
            if let archs = obj["architectures"] as? [String] {
                modelType += " " + archs.joined(separator: " ").lowercased()
            }
        }
        switch family {
        case .qwen4:
            return modelType.contains("qwen") || name.contains("qwen")
        case .inkling2Exl3:
            // EXL3 copies carry quantization_config.json; the older NVFP4 Inkling folder does not.
            let exl3 = FileManager.default.fileExists(atPath: url.appendingPathComponent("quantization_config.json").path)
            return (modelType.contains("inkling") || name.contains("inkling")) && exl3
        }
    }
}

/// Internal C callback trampoline for token streaming.
final class StreamCallbackBox {
    let onToken: (String) -> Bool
    init(onToken: @escaping (String) -> Bool) { self.onToken = onToken }
}

private func cErrorString<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
}

// MARK: - Qwen4 Backend (libtfqwen4.a)

public final class Qwen4Engine: TensorFoldEngine, @unchecked Sendable {
    /// The prompt as the engine's C call reads it: up to the first NUL, so none may be inside.
    static func withoutNUL(_ text: String) -> String {
        text.contains("\u{0}") ? text.replacingOccurrences(of: "\u{0}", with: "") : text
    }

    public let family: ModelFamily = .qwen4
    private var session: OpaquePointer?

    public var isLoaded: Bool { session != nil }

    public init() {}

    deinit { close() }

    private static let systemMessage = "You are running entirely on this iPhone through the TensorFold engine. "
        + "You work offline and need no internet connection. The app reads your answers aloud when the user asks by voice."
    private static let measuredProfile: [(String, String)] = [
        ("TF_QWEN4_GPU_WARM", "1"),
        ("TF_QWEN4_GPU_WARM_GAP_US", "1000"),
        ("TF_QWEN4_EXPERT_SPLIT", "1"),
        ("TF_QWEN4_EXPERT_FORECAST_SRC", "1"),
        ("TF_QWEN4_TG32", "3"),
        ("TF_QWEN4_MOE_SERIAL", "3"),
        ("TF_QWEN4_MOE_SERIAL_T", "1"),
    ]

    /// 4-bit weights asked for in the launch environment (a headless test run) stay in force at every load.
    private static let launchFourBit = ProcessInfo.processInfo.environment["TF_QWEN4_RESIDENT_Q4"]

    private static func residentFileUsable(in dir: URL, fourBit: Bool) -> Bool {
        let name = fourBit ? FastMode.residentFile : "tf-resident-q8.bin"
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) { return true }
        let free = (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? 0
        return free >= 4 << 30
    }

    /// The launch environment as the process started, before any load set a switch: a switch named there (a headless
    /// test run) is never changed by the app.
    private static let launchEnv = ProcessInfo.processInfo.environment

    /// Sets (or with nil clears) a switch the app manages per load, unless the launch environment names it.
    private static func put(_ key: String, _ value: String?) {
        if launchEnv[key] != nil { return }
        if let value { setenv(key, value, 1) } else { unsetenv(key) }
    }

    /// Fast mode's prompt-reading stack (CoreML ANE projections, the simdgroup_matrix GEMMs, Flash16 attention, one
    /// pass of up to 4096 tokens with read-ahead): measured on the iPhone 16 Pro Max at 229.4 tok/s for a 3.3K-token
    /// prompt. MPS stays off until measured on A19/A20.
    /// Each switch is (key, fast value, exact value). The engine leaves them all off when unset (512-token passes, the
    /// scalar path: the reference replies); the app still names every value at each load, so a switch from fast to
    /// exact mode within one run clears what fast mode set.
    private static let prefillSwitches: [(String, String, String)] = [
        ("TF_WO_ANE_GEMM", "1", "0"),
        ("TF_WO_MPS_GEMM", "0", "0"),
        ("TF_QWEN4_QSA_FLASH16", "1", "0"),
        ("TF_WO_MLX8_SG", "1", "0"),
        ("TF_WO_MLX8_SG64", "1", "0"),
        ("TF_WO_BF16_SG", "1", "0"),
        ("TF_QWEN4_PREFILL_MOE_SG", "1", "0"),
        ("TF_QWEN4_PREFILL_P1_WIDE", "1", "0"),
        ("TF_QWEN4_ROUTER_SG", "1", "0"),
        ("TF_QWEN4_PREFILL_MACRO", "4096", "512"),
        ("TF_QWEN4_PREFILL_PREFETCH", "1", "0"),
    ]

    /// Fast mode's decode switches, cleared in exact mode. Measured on the iPhone 16 Pro Max on 11 Dec 2026 (forced
    /// 400 tokens, 4-bit resident, 2-bit file): the lane-per-group 4-bit GEMV 9.0 to 10.0 tok/s against 6.9 to 8.2
    /// without it, the same tokens. The wide 2-bit expert kernel gives the current kernels' values bit for bit.
    private static let decodeSwitches: [(String, String)] = [
        ("TF_QWEN4_GEMV4_LANES", "1"),
        ("TF_QWEN4_Q2_WIDE", "3"),
    ]

    /// The 2-bit expert switches for `experts` (nil: exact mode, all cleared).
    private static func applyExperts(_ experts: FastMode.Experts?) {
        switch experts {
        case .twoBitFile?, .writeTwoBitFile?:
            put("TF_QWEN4_EXPERT_Q2", "1")
            put("TF_QWEN4_EXPERT_Q2_FILE", FastMode.q2FileName)
            put("TF_QWEN4_EXPERT_Q2_WRITE", experts == .writeTwoBitFile ? "1" : nil)
        case .fourBit?, nil:
            put("TF_QWEN4_EXPERT_Q2", nil)
            put("TF_QWEN4_EXPERT_Q2_FILE", nil)
            put("TF_QWEN4_EXPERT_Q2_WRITE", nil)
        }
    }

    private func applyProfile(config: EngineConfig, experts: FastMode.Experts?) {
        setenv("TF_QWEN4_ROUTED", "1", 0)
        setenv("TF_QWEN4_RESIDENT_Q8", "1", 0)
        // The always-loaded 8-bit weights come from a file beside the model (tf-resident-q8.bin, 2.3 GB, written on
        // the first load): later loads take about 5 s instead of 13 s and the weights are mapped, not copied.
        // Only when the file is already there or the disk has room to write it.
        // Fast mode: the same matrices as 4-bit codes, in a file of their own. Set and cleared at every load, so
        // turning the mode off takes effect at the next one.
        if Self.launchFourBit == nil {
            if FastMode.isOn { setenv("TF_QWEN4_RESIDENT_Q4", "1", 1) } else { unsetenv("TF_QWEN4_RESIDENT_Q4") }
        }
        let fourBit = Self.launchFourBit == "1" || (Self.launchFourBit == nil && FastMode.isOn)
        if Self.residentFileUsable(in: config.modelDir, fourBit: fourBit) { setenv("TF_QWEN4_RESIDENT_Q8_FILE", "1", 0) }
        // Fast mode's prompt reading and decode switches; exact mode's values are the ones it shipped with.
        for (key, fastValue, exactValue) in Self.prefillSwitches { Self.put(key, fourBit ? fastValue : exactValue) }
        for (key, value) in Self.decodeSwitches { Self.put(key, fourBit ? value : nil) }
        Self.applyExperts(fourBit ? experts : nil)
        let mtpFile = config.modelDir.appendingPathComponent(FastMode.mtpExpertsFile).path
        Self.put("TF_QWEN4_MTP", fourBit && FastMode.mtp && FileManager.default.fileExists(atPath: mtpFile) ? "1" : nil)
        // The fastest configuration measured on the iPhone 16 Pro Max (8 Dec 2026: 5.9 tok/s at 1536 MB, the same
        // reply as the reference in every run). The engine's own defaults are unchanged, so the app asks for it.
        // A value in the launch environment wins, so a headless test run can still vary each switch.
        for (key, value) in Self.measuredProfile { setenv(key, value, 0) }
        // Without it the model guesses it is a cloud service and tells the user it needs the internet.
        // Headless benchmark turns stay without it, so their replies remain comparable with the engine's references.
        let env = ProcessInfo.processInfo.environment
        if env["TF_QWEN4_AUTOCHAT"] == nil, env["TF_AUTOCHAT"] == nil { setenv("TF_QWEN4_SYSTEM", Self.systemMessage, 0) }
        // Set at every load (a launch value still wins), so switching modes changes it at the next load.
        Self.put("TF_QWEN4_EXPERT_FORECAST", String(fourBit ? FastMode.forecastExperts : config.forecastExperts))
        setenv("TF_QWEN4_EXPERT_CACHE_MB", String(config.cacheMB), 1)
    }

    /// Fast mode's expert source for this load (nil in exact mode, or when the launch environment sets the 2-bit
    /// switches itself).
    private static func plannedExperts(config: EngineConfig) -> FastMode.Experts? {
        let fourBit = launchFourBit == "1" || (launchFourBit == nil && FastMode.isOn)
        guard fourBit, launchEnv["TF_QWEN4_EXPERT_Q2"] == nil else { return nil }
        return FastMode.experts(in: config.modelDir)
    }

    private func open(config: EngineConfig, experts: FastMode.Experts?) -> (OpaquePointer?, TFQwen4Stats) {
        applyProfile(config: config, experts: experts)
        var raw = TFQwen4Stats()
        let s = config.modelDir.path.withCString { tf_qwen4_open($0, config.contextTokens, &raw) }
        // TF_QWEN4_EXPERT_Q2_WRITE writes at every open that has it: only this one.
        if experts == .writeTwoBitFile { Self.put("TF_QWEN4_EXPERT_Q2_WRITE", nil) }
        return (s, raw)
    }

    public func load(config: EngineConfig) throws -> TurnStats {
        close()
        var experts = Self.plannedExperts(config: config)
        if experts == .writeTwoBitFile { try? FileManager.default.removeItem(at: FastMode.q2PartURL(in: config.modelDir)) }
        var (s, raw) = open(config: config, experts: experts)
        var note = ""
        if case .fourBit(let why)? = experts { note = why }
        // Fast mode never fails over its 2-bit file: a file that could not be written (or read) is set aside and the
        // model opens with its 4-bit experts, and the stats line says so.
        if s == nil, experts == .twoBitFile || experts == .writeTwoBitFile {
            let err = cErrorString(raw.error_name)
            print("TF 2-bit expert file failed (\(err.isEmpty ? "unknown" : err)), opening with 4-bit experts")
            try? FileManager.default.removeItem(at: FastMode.q2PartURL(in: config.modelDir))
            if experts == .writeTwoBitFile || err == "Qwen4ExpertQ2FileMismatch" {
                try? FileManager.default.removeItem(at: FastMode.q2URL(in: config.modelDir))
            }
            note = "4-bit experts: the 2-bit file " + (experts == .writeTwoBitFile ? "could not be written" : "could not be read") + (err.isEmpty ? "" : " (\(err))")
            experts = .fourBit(note: note)
            (s, raw) = open(config: config, experts: experts)
        }
        let fp = EngineMemory.footprint()
        let err = cErrorString(raw.error_name)
        guard let s else {
            throw EngineError.loadFailed(err.isEmpty ? "unknown" : err)
        }
        self.session = s
        if experts == .twoBitFile || experts == .writeTwoBitFile { note = "2-bit experts" }
        return TurnStats(
            rc: 0,
            loadSeconds: raw.load_seconds,
            peakFootprintBytes: fp.peak,
            currentFootprintBytes: fp.now,
            note: note
        )
    }

    public func generate(prompt: String, maxTokens: Int, temperature: Float, onToken: @escaping (String) -> Bool) -> TurnStats {
        guard let s = session else {
            return TurnStats(rc: -1, errorName: "NotLoaded")
        }
        let box = StreamCallbackBox(onToken: onToken)
        let user = Unmanaged.passRetained(box).toOpaque()
        var raw = TFQwen4Stats()
        let piece: TFQwen4Piece = { user, bytes, len in
            let b = Unmanaged<StreamCallbackBox>.fromOpaque(user!).takeUnretainedValue()
            var shouldStop = false
            if let bytes, len > 0 {
                let data = UnsafeRawBufferPointer(start: bytes, count: len)
                shouldStop = b.onToken(String(decoding: data, as: UTF8.self))
            }
            return shouldStop ? 1 : 0
        }
        // A NUL inside the text (from an attached file) would end the C string there and silently drop the rest,
        // the user's question included (GitHub iPhone #11).
        let rc = Self.withoutNUL(prompt).withCString {
            tf_qwen4_chat(s, $0, strlen($0), maxTokens, temperature, piece, user, &raw)
        }
        Unmanaged<StreamCallbackBox>.fromOpaque(user).release()
        let fp = EngineMemory.footprint()
        return TurnStats(
            rc: rc,
            loadSeconds: raw.load_seconds,
            prefillSeconds: raw.prefill_seconds,
            decodeSeconds: raw.decode_seconds,
            prefillTokPerSec: raw.prefill_tokens_per_second,
            decodeTokPerSec: raw.decode_tokens_per_second,
            promptTokens: Int(raw.prompt_tokens),
            generatedTokens: Int(raw.generated),
            contextTokens: Int(raw.context_tokens),
            peakFootprintBytes: fp.peak,
            currentFootprintBytes: fp.now,
            errorName: cErrorString(raw.error_name)
        )
    }

    public func reset() throws {
        guard let s = session else { throw EngineError.notLoaded }
        if tf_qwen4_reset(s) != 0 { throw EngineError.resetFailed("tf_qwen4_reset") }
    }

    public func prime() -> TurnStats {
        guard let s = session else { return TurnStats(rc: -1, errorName: "NotLoaded") }
        var raw = TFQwen4Stats()
        let rc = tf_qwen4_prime(s, &raw)
        return TurnStats(
            rc: rc,
            prefillSeconds: raw.prefill_seconds,
            prefillTokPerSec: raw.prefill_tokens_per_second,
            promptTokens: Int(raw.prompt_tokens),
            contextTokens: Int(raw.context_tokens),
            errorName: cErrorString(raw.error_name)
        )
    }

    public func close() {
        if let s = session {
            session = nil
            tf_qwen4_close(s)
        }
    }

    public func greedyCheck(config: EngineConfig) -> GreedyCheckResult {
        close()
        // The greedy check runs the mode in use, with the 2-bit file only when it is already there (no first write here).
        let planned = Self.plannedExperts(config: config)
        applyProfile(config: config, experts: planned == .writeTwoBitFile ? .fourBit(note: "") : planned)
        var raw = TFQwen4Stats()
        let prompt = family.greedyPromptTokens
        let count = family.greedyNewTokens
        var out = [UInt32](repeating: 0, count: count)
        let rc = config.modelDir.path.withCString { p in
            tf_qwen4_greedy(p, prompt, prompt.count, &out, count, config.contextTokens, &raw)
        }
        let fp = EngineMemory.footprint()
        var lines: [String] = [
            "model: \(config.modelDir.lastPathComponent)",
            "cache: \(EngineMemory.formatMB(config.cacheMB))",
            "limit: \(EngineMemory.formatGiB(EngineMemory.availableBytes())) available"
        ]
        if rc != 0 { lines.append("error: \(cErrorString(raw.error_name))") }
        lines.append(String(format: "load %.1f s, prefill %.2f s", raw.load_seconds, raw.prefill_seconds))
        lines.append(String(format: "decode %.2f tok/s (%u tokens)", raw.decode_tokens_per_second, raw.generated))
        lines.append("peak footprint \(EngineMemory.formatGiB(fp.peak)), now \(EngineMemory.formatGiB(fp.now))")
        let ids = Array(out.prefix(Int(raw.generated)))
        let matched = (rc == 0 && ids == family.greedyReferenceIds)
        lines.append(matched ? "ids MATCH the server reference" : "ids DIFFER from the server reference")
        lines.append("ids: " + ids.map(String.init).joined(separator: " "))
        return GreedyCheckResult(lines: lines, matched: matched)
    }
}

// MARK: - Inkling 2 Mini EXL3 Backend (libtfinkling2.a)

/// Inkling 2 Mini in EXL3 on Metal. The session keeps the conversation itself and applies the chat template; the
/// expert cache size goes in through TF_INKLING2_EXPERT_CACHE_MB before the session opens.
public final class Inkling2Engine: TensorFoldEngine, @unchecked Sendable {
    public let family: ModelFamily = .inkling2Exl3
    private var session: OpaquePointer?
    public var isLoaded: Bool { session != nil }

    public init() {}

    /// A switch named in the launch environment (a headless test run) is left as it is.
    private static let launchEnv = ProcessInfo.processInfo.environment

    private func applyProfile(config: EngineConfig) {
        setenv("TF_INKLING2_RESIDENT_Q8", "1", 0)
        if Self.launchEnv["TF_INKLING2_EXPERT_CACHE_MB"] == nil {
            setenv("TF_INKLING2_EXPERT_CACHE_MB", String(config.cacheMB), 1)
        }
    }

    public func load(config: EngineConfig) throws -> TurnStats {
        close()
        applyProfile(config: config)
        var raw = TFInkling2Stats()
        let s = config.modelDir.path.withCString { tf_inkling2_open($0, config.contextTokens, &raw) }
        guard let s else {
            let name = cErrorString(raw.error_name)
            throw EngineError.loadFailed(name.isEmpty ? "tf_inkling2_open" : name)
        }
        session = s
        let fp = EngineMemory.footprint()
        return TurnStats(rc: 0, loadSeconds: raw.load_seconds, peakFootprintBytes: fp.peak, currentFootprintBytes: fp.now)
    }

    public func generate(prompt: String, maxTokens: Int, temperature: Float, onToken: @escaping (String) -> Bool) -> TurnStats {
        guard let s = session else { return TurnStats(rc: -1, errorName: "NotLoaded") }
        let box = StreamCallbackBox(onToken: onToken)
        let user = Unmanaged.passRetained(box).toOpaque()
        var raw = TFInkling2Stats()
        let piece: TFInkling2Piece = { user, bytes, len in
            let b = Unmanaged<StreamCallbackBox>.fromOpaque(user!).takeUnretainedValue()
            var shouldStop = false
            if let bytes, len > 0 {
                let data = UnsafeRawBufferPointer(start: bytes, count: len)
                shouldStop = b.onToken(String(decoding: data, as: UTF8.self))
            }
            return shouldStop ? 1 : 0
        }
        let rc = Qwen4Engine.withoutNUL(prompt).withCString { tf_inkling2_chat(s, $0, strlen($0), maxTokens, temperature, piece, user, &raw) }
        Unmanaged<StreamCallbackBox>.fromOpaque(user).release()
        let fp = EngineMemory.footprint()
        return TurnStats(
            rc: rc,
            loadSeconds: raw.load_seconds,
            prefillSeconds: raw.prefill_seconds,
            decodeSeconds: raw.decode_seconds,
            prefillTokPerSec: raw.prefill_tokens_per_second,
            decodeTokPerSec: raw.decode_tokens_per_second,
            promptTokens: Int(raw.prompt_tokens),
            generatedTokens: Int(raw.generated),
            contextTokens: Int(raw.context_tokens),
            peakFootprintBytes: fp.peak,
            currentFootprintBytes: fp.now,
            errorName: cErrorString(raw.error_name)
        )
    }

    public func reset() throws {
        guard let s = session else { throw EngineError.notLoaded }
        if tf_inkling2_reset(s) != 0 { throw EngineError.resetFailed("tf_inkling2_reset") }
    }

    public func close() {
        if let s = session {
            session = nil
            tf_inkling2_close(s)
        }
    }

    /// Runs the fixed greedy prompt and shows the ids; there is no phone reference for Inkling yet, so it never
    /// reports a match.
    public func greedyCheck(config: EngineConfig) -> GreedyCheckResult {
        close()
        applyProfile(config: config)
        var raw = TFInkling2Stats()
        let prompt = family.greedyPromptTokens
        let count = family.greedyNewTokens
        var out = [UInt32](repeating: 0, count: count)
        let rc = config.modelDir.path.withCString { p in
            tf_inkling2_greedy(p, prompt, prompt.count, &out, count, config.contextTokens, &raw)
        }
        let fp = EngineMemory.footprint()
        var lines: [String] = [
            "model: \(config.modelDir.lastPathComponent)",
            "cache: \(EngineMemory.formatMB(config.cacheMB))",
            "limit: \(EngineMemory.formatGiB(EngineMemory.availableBytes())) available"
        ]
        if rc != 0 { lines.append("error: \(cErrorString(raw.error_name))") }
        lines.append(String(format: "load %.1f s, prefill %.2f s", raw.load_seconds, raw.prefill_seconds))
        lines.append(String(format: "decode %.2f tok/s (%u tokens)", raw.decode_tokens_per_second, raw.generated))
        lines.append("peak footprint \(EngineMemory.formatGiB(fp.peak)), now \(EngineMemory.formatGiB(fp.now))")
        let ids = Array(out.prefix(Int(raw.generated)))
        lines.append("no phone reference for Inkling yet")
        lines.append("ids: " + ids.map(String.init).joined(separator: " "))
        return GreedyCheckResult(lines: lines, matched: false)
    }
}

public enum EngineFactory {
    public static func make(_ family: ModelFamily) -> TensorFoldEngine {
        #if targetEnvironment(simulator)
        if SimulatorStandInEngine.isRequested { return SimulatorStandInEngine() }
        #endif
        switch family {
        case .qwen4: return Qwen4Engine()
        case .inkling2Exl3: return Inkling2Engine()
        }
    }
}

/// Stands in for an engine that is not in this build yet: the model can be listed, downloaded and selected for
/// testing, and loading it says so plainly instead of failing somewhere deeper.
public final class PendingEngine: TensorFoldEngine, @unchecked Sendable {
    public let family: ModelFamily
    public var isLoaded: Bool { false }

    public init(family: ModelFamily) { self.family = family }

    public func load(config: EngineConfig) throws -> TurnStats {
        throw EngineError.loadFailed("\(family.displayName) is downloaded, but its engine is not in this build yet")
    }

    public func generate(prompt: String, maxTokens: Int, temperature: Float, onToken: @escaping (String) -> Bool) -> TurnStats {
        TurnStats(rc: -1, errorName: "EngineNotInBuild")
    }

    public func reset() throws { throw EngineError.notLoaded }
    public func close() {}

    public func greedyCheck(config: EngineConfig) -> GreedyCheckResult {
        GreedyCheckResult(lines: ["\(family.displayName): engine not in this build yet"], matched: false)
    }
}
