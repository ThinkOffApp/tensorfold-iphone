import Darwin
import Foundation
import Metal

/// Supported on-device TensorFold MoE models.
public enum ModelFamily: String, CaseIterable, Identifiable, Sendable {
    // The order is the model selector's: smallest first.
    /// LFM3-1.7B (Liquid AI) and MiniCPM5-2B (OpenBMB): dense models on libtfqwen4.a's small-model engine, which keeps
    /// every weight in memory in 8 bits (1.9 and 2.5 GB), so no expert cache, draft head or Fast mode.
    case lfm3_1_7B = "lfm3-1.7b"
    case minicpm5_2B = "minicpm5-2b"
    /// MiniCPM5-15B-A2.5B (OpenBMB): a mixture of experts, 160 a layer with 16 in use, its experts in NVFP4 (10.5 GB)
    /// and read from storage into a cache; the other weights (2.3 GB, BF16) stay in memory. Text only.
    case minicpm5_15B = "minicpm5-15b"
    /// Inkling 2 Mini in EXL3 3.1 bits (turboderp's sc_3.10bpw, 11.1 GB), on the Metal EXL3 engine (libtfinkling2.a).
    case inkling2Exl3 = "inkling2-exl3"
    case qwen4
    /// A second Qwen4 from the model list the user added in Settings, beside the app's own and on the same engine.
    case qwen4Listed = "qwen4-listed"

    public var id: String { rawValue }

    /// Runs on the Qwen4 engine, with its modes and settings.
    public var isQwen4: Bool { self == .qwen4 || self == .qwen4Listed }

    /// A small dense model with all weights in memory: nothing is read from storage while it answers.
    public var isSmall: Bool { self == .lfm3_1_7B || self == .minicpm5_2B }

    /// Text only, with a short system message: no photos, tools or page rule.
    public var isPlain: Bool { isSmall || self == .minicpm5_15B }

    /// Its converted files are on Hugging Face since 17 Dec 2026 (ThinkOff/MiniCPM5-15B-A2.5B-NVFP4-experts). false hides it again.
    public static let minicpm5_15BPublished = true

    /// One line for the model selector: what to pick it for.
    public var goodFor: String {
        switch self {
        case .lfm3_1_7B: return "The smallest download. For short questions and quick drafts."
        case .minicpm5_2B: return "Small. For short questions and everyday text."
        case .minicpm5_15B: return "In between: knows more than the small ones, a smaller download than Qwen4."
        case .inkling2Exl3: return "In between: more knowledge than the small ones, a smaller download than Qwen4."
        case .qwen4: return "Knows and reasons the most. For Canvas, code and hard questions."
        case .qwen4Listed: return "From the model list you added in Settings."
        }
    }

    /// Whether this build's engine runs the model.
    public var engineReady: Bool {
        switch self {
        case .qwen4, .qwen4Listed: return true
        case .inkling2Exl3, .lfm3_1_7B, .minicpm5_2B, .minicpm5_15B: return true
        }
    }

    /// Test switch: list models whose engine is not in the build yet, to try the picker and the download.
    /// `-tf.showUnreadyModels YES` at launch, or TF_ALL_MODELS in the environment.
    public static let showUnreadyKey = "tf.showUnreadyModels"

    /// The models this build shows and offers for download.
    public static var offered: [ModelFamily] {
        own + (ListedModel.manifest != nil ? [.qwen4Listed] : [])
    }

    /// The app's own models: all but the one from the user's list.
    public static var own: [ModelFamily] {
        let all = ProcessInfo.processInfo.environment["TF_ALL_MODELS"] != nil
            || UserDefaults.standard.bool(forKey: showUnreadyKey)
        return allCases.filter {
            $0 != .qwen4Listed && ($0.engineReady || all)
                && ($0 != .minicpm5_15B || minicpm5_15BPublished || all || on15BPhone)
        }
    }

    /// The 15B's folder is on the phone (copied there for a test).
    private static let on15BPhone: Bool = {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return FileManager.default.fileExists(atPath: documents.appendingPathComponent("MiniCPM5-15B-A2.5B-NVFP4-experts/config.json").path)
    }()

    public var displayName: String {
        switch self {
        case .qwen4: return "Qwen4-35B-A3B"
        case .qwen4Listed: return ListedModel.manifest?.name ?? "Qwen4 from your list"
        case .inkling2Exl3: return "Inkling 2 Mini (EXL3)"
        case .lfm3_1_7B: return "LFM3-1.7B"
        case .minicpm5_2B: return "MiniCPM5-2B"
        case .minicpm5_15B: return "MiniCPM5-15B"
        }
    }

    public var shortName: String {
        switch self {
        case .qwen4: return "Qwen4"
        case .qwen4Listed: return displayName
        case .inkling2Exl3: return "Inkling 2"
        case .lfm3_1_7B: return "LFM3"
        case .minicpm5_2B: return "MiniCPM5"
        case .minicpm5_15B: return "MiniCPM5-15B"
        }
    }

    public var specSubtitle: String {
        switch self {
        case .qwen4, .qwen4Listed: return FastMode.isOn ? "35B MoE · Q4 + NVFP4 · fast mode" : "35B MoE · Q8 + NVFP4"
        case .inkling2Exl3: return "Looped MoE · EXL3 3.1 bits"
        case .lfm3_1_7B: return "1.7B dense · 8-bit on the phone"
        case .minicpm5_2B: return "2B dense · 8-bit on the phone"
        case .minicpm5_15B: return "15B MoE · NVFP4 experts"
        }
    }

    public var cacheDefaultsKey: String {
        switch self {
        // ".v2": the measured defaults changed on 8 Dec 2026; a size stored under the old key is not carried over.
        // Fast mode keeps a size of its own: its weights leave room for a larger cache than the normal mode has.
        // Fast ".v2": its measured default moved from 1536 to 2560 MB on 11 Dec 2026.
        case .qwen4, .qwen4Listed: return FastMode.isOn ? "tf.qwen4.fastCacheMB.v2" : "tf.qwen4.expertCacheMB.v2"
        case .inkling2Exl3: return "tf.inkling2exl3.expertCacheMB"
        case .minicpm5_15B: return "tf.minicpm5-15b.expertCacheMB"
        case .lfm3_1_7B, .minicpm5_2B: return "tf.small.expertCacheMB"   // never set: no cache
        }
    }

    public var defaultCacheMB: Int {
        switch self {
        // Sizes of the fastest measured runs on the iPhone 16 Pro Max (8 Dec 2026; fast mode 9 Dec 2026).
        case .qwen4, .qwen4Listed: return FastMode.isOn ? FastMode.cacheMB : 1536
        // iPhone Duo (14 Dec 2026, test app): 3840 MB 15.2 tok/s (peak 5.65 GiB), 3584 MB 14.2, 1024 MB 13.9.
        // EngineMemory.effectiveCacheMB caps it on a phone with less free memory.
        // 8 GB phones get 2048 (SmallPhone).
        case .inkling2Exl3: return SmallPhone.inklingCacheMB(small: SmallPhone.isThis)
        case .minicpm5_15B: return 2048   // the engine's own default; not yet measured on a phone
        case .lfm3_1_7B, .minicpm5_2B: return 0
        }
    }

    public var cacheChoicesMB: [Int] {
        switch self {
        // Nothing above 2048: on the 8 GB iPhone 16 Pro Max a 3072 MB cache ran the whole phone out of memory
        // and 2560 MB was slower than 1536 MB (9 Dec 2026). The limit is the phone's memory, not the app's.
        // Fast mode: its always-loaded weights are 1.1 GB smaller. With the 2-bit expert file (iPhone 16 Pro Max,
        // 11 Dec 2026, forced 400): 1536 MB 9.2-9.9 tok/s, 2560 MB 11.1 tok/s (peak 4.21 GiB), 3008 MB 11.6 tok/s
        // (peak 4.65 GiB). On 8 GB phones the default is 1536 and 2560 the largest (SmallPhone).
        case .qwen4, .qwen4Listed: return FastMode.isOn ? FastMode.cacheChoicesMB : [256, 512, 1024, 1536, 2048]
        case .inkling2Exl3: return [1024, 1536, 2048, 2560, 3072, 3584, 3840]
        case .minicpm5_15B: return [512, 1024, 1536, 2048, 3072, 4096]
        case .lfm3_1_7B, .minicpm5_2B: return []
        }
    }

    /// Estimated non-cache engine RAM footprint (MB) at 4K context, used to cap cache safely below jetsam.
    public var engineNeedMB: Int {
        switch self {
        case .qwen4, .qwen4Listed: return FastMode.isOn ? 1800 : 2900
        // iPhone Duo: 2017 MB besides a 1024 MB cache (17 Dec 2026), up to 2048 MB besides a 3840 MB one (14 Dec).
        // With 1900 here the cache filled the limit and iOS closed the app at the first question. 200 MB kept in hand.
        case .inkling2Exl3: return 2250
        // Weights in 8 bits as measured on the Mac (1852 and 2455 MB), and the conversation's memory at 4K tokens.
        case .lfm3_1_7B: return 2000
        case .minicpm5_2B: return 2700
        // iPhone Duo (17 Dec 2026): 3.27 GiB in all with a 448 MB cache in full precision, so 2900 MB besides the cache.
        // In 8 bits the weights take 1016 MB less; 200 MB kept in hand as before.
        case .minicpm5_15B: return 2100
        }
    }

    public var greedyPromptTokens: [UInt32] {
        switch self {
        case .lfm3_1_7B: return [597]
        case .minicpm5_2B, .minicpm5_15B: return [608]
        default: return [9419]
        }
    }
    public var greedyNewTokens: Int { 32 }

    public var greedyReferenceIds: [UInt32] {
        switch self {
        case .qwen4:
            return [11, 353, 2688, 4313, 310, 1236, 264, 4145, 1746, 1332, 488, 599, 310, 4066, 383, 264,
                    3037, 310, 1236, 264, 3542, 7538, 13, 353, 599, 279, 1970, 364, 279, 3542, 28055, 11]
        case .qwen4Listed:
            return []   // other weights, so no reference
        // What the same 8-bit engine writes on a Mac (862c7fbc1, 17 Dec 2026, twice the same).
        case .lfm3_1_7B:
            return [6725, 8951, 1549, 355, 5347, 405, 6852, 63990, 21, 1549, 550, 229, 25, 415, 11481, 229, 24, 22, 29, 207, 21, 1549, 550, 229, 26, 415, 11481, 229, 24, 22, 29, 8]
        case .minicpm5_2B:
            return [5, 114, 6, 1533, 24293, 29986, 35, 119206, 958, 5026, 24293, 29986, 85713, 958, 220, 12243, 1250, 26099, 7178, 2104, 394, 4877, 10781, 49, 44592, 51, 4472, 958, 220, 394, 2112, 26099]
        case .minicpm5_15B:
            return []   // checked on the Mac against OpenBMB's reference instead: 224 of 224 tokens (17 Dec 2026)
        case .inkling2Exl3:
            return []   // set from the Mac Metal EXL3 reference once the phone engine runs
        }
    }

    public var missingModelHint: String {
        switch self {
        case .qwen4:
            return "The model is not on this \(ThisDevice.name) yet. Qwen4 knows the most and is a 47 GB download. "
                + "Want to start sooner? Tap Choose another model: the smallest is 3.5 GB."
        case .qwen4Listed:
            return "This model is from the list you added. It is not on this \(ThisDevice.name) yet."
        case .inkling2Exl3:
            return "No Inkling 2 Mini EXL3 model found. Download it from the model list."
        case .lfm3_1_7B, .minicpm5_2B, .minicpm5_15B:
            return "\(displayName) is not on this \(ThisDevice.name) yet. Tap Download."
        }
    }
}

/// Engine-level configuration passed on load (never ignored by the UI layer).
public struct EngineConfig: Sendable {
    public let modelDir: URL
    public let contextTokens: Int
    public let cacheMB: Int
    public let forecastExperts: Int
    /// False for a session whose draft head is missing or older: the model runs without drafting, and Fast mode as
    /// the user set it (the saved setting is not touched).
    public let draftHead: Bool

    public init(modelDir: URL, contextTokens: Int = 4096, cacheMB: Int, forecastExperts: Int = 2, draftHead: Bool = true) {
        self.draftHead = draftHead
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
    /// A file of a model the app downloaded is no longer the file that was downloaded.
    case modelChanged(String)

    public var errorDescription: String? {
        switch self {
        case .modelChanged(let path): return "\(path) in the model folder has changed since it was downloaded. Delete the model and download it again."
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
    func generateWithImage(prompt: String, imageRowsBF16: [UInt16], gridH: UInt32, gridW: UInt32, maxTokens: Int, temperature: Float, onToken: @escaping (String) -> Bool) -> TurnStats
    func reset() throws
    func close()
    func greedyCheck(config: EngineConfig) -> GreedyCheckResult
    /// Processes the part every conversation starts with (the system message) ahead of the first turn, so that
    /// turn only has the user's words left to process. Call it on the engine's queue after `load` and `reset`.
    func prime() -> TurnStats
    /// True when a Local API caller cannot use tools of its own now: the model would mix them up with the phone's.
    var callerToolsBlocked: Bool { get }
    var supportsSystemPrompt: Bool { get }
}

public extension TensorFoldEngine {
    var callerToolsBlocked: Bool { false }
    var supportsSystemPrompt: Bool { false }
    func prime() -> TurnStats { TurnStats(rc: 0) }
    func generateWithImage(prompt: String, imageRowsBF16: [UInt16], gridH: UInt32, gridW: UInt32, maxTokens: Int, temperature: Float, onToken: @escaping (String) -> Bool) -> TurnStats {
        TurnStats(rc: -1, errorName: "VisionUnsupported")
    }
}

/// Opt-in 16K context window for Qwen4 on 10+ GiB RAM devices (off by default so 8 GB phones and short-chat users keep
/// the full expert cache). Uses ~305 MiB extra memory in Fast Mode (index keys + draft head cache).
public enum ExtendedContext {
    public static let key = "tf.qwen4.extendedContext"
    public static let minPhysicalBytes: UInt64 = 10 * 1024 * 1024 * 1024
    public static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }
    public static var supportedOnThisDevice: Bool { ProcessInfo.processInfo.physicalMemory >= minPhysicalBytes }
}

/// Single-slot KV + GDN prefix snapshot cache for Local API turns on 10+ GiB RAM devices.
/// Cost: ~75 MiB fixed GDN/conv state + ~23.2 MiB per 1K prefix tokens.
/// - < 10 GiB (8 GB iPhone): disabled (0 MB)
/// - 10–14 GiB (12 GB iPhone): 352 MB (~11.9K prefix tokens)
/// - >= 15 GiB (16 GB iPad Pro): 448 MB (~15K–16K prefix tokens)
public enum PrefixCache {
    public static let localAPIEnabledKey = "tf.localAPI.enabled"
    public static let minPhysicalMemoryBytes: UInt64 = 10 * 1024 * 1024 * 1024
    public static let highMemoryBytes: UInt64 = 15 * 1024 * 1024 * 1024
    public static func budgetMB(forPhysicalMemory bytes: UInt64) -> Int {
        if bytes >= highMemoryBytes { return 448 }
        if bytes >= minPhysicalMemoryBytes { return 352 }
        return 0
    }
    public static var budgetMB: Int { budgetMB(forPhysicalMemory: ProcessInfo.processInfo.physicalMemory) }
    public static var isSupported: Bool { budgetMB > 0 }
    public static var isEnabled: Bool { isSupported && UserDefaults.standard.bool(forKey: localAPIEnabledKey) }
    public static var activeBudgetMB: Int { isEnabled ? budgetMB : 0 }
}

/// Qwen4 fast mode: the always-loaded weights as 4-bit codes instead of 8-bit ones (1.2 GB instead of 2.3 GB), and
/// the memory that frees given to the expert cache. Faster (iPhone 16 Pro Max, cool, 9 Dec 2026: a five-sentence
/// story at 8.3 tok/s against 6.8) and less exact: fed the same 192 tokens on a Mac, it chose the same next token
/// as the full-precision weights in 87% of the steps, where the normal mode's 8-bit weights do in 97%. On by default
/// since 12 Dec 2026 (an older install is switched to it once); the user can turn it off, the choice is stored, and
/// `-tf.qwen4.fastMode NO` at launch sets it for one run.
public enum FastMode {
    public static let defaultsKey = "tf.qwen4.fastMode"
    private static let defaultOnceKey = "tf.qwen4.fastModeDefault1212"
    public static var isOn: Bool {
        let d = UserDefaults.standard
        if !d.bool(forKey: defaultOnceKey) {
            d.set(true, forKey: defaultsKey)
            d.set(true, forKey: defaultOnceKey)
        }
        return d.bool(forKey: defaultsKey)
    }
    /// iPhone 16 Pro Max, 2-bit expert file, forced 400 (11 Dec 2026): 2560 MB with 4 experts read ahead 11.11 and
    /// 11.12 tok/s, peak 4.21 GiB, against 9.20 and 9.91 at 1536 MB with 2. A size the user picked stays; on a phone
    /// with less free memory EngineMemory.effectiveCacheMB caps it as before.
    /// iPhone Duo (14 Dec 2026, Game Mode on, file-mapped weights, one question then a 3-question chat): 3008 MB 23.9-24.6,
    /// 3584 MB 25.1, 4096 MB 25.8-25.9 tok/s at a 4.73 GiB peak; 4544 MB was no faster and one of two chats at it fell to
    /// 17-19 tok/s, so 4096 is the default. EngineMemory.effectiveCacheMB still caps it on a phone with less free memory.
    /// 8 GB phones get 1536 MB (SmallPhone): the Duo's 4096 closed the app there.
    public static let cacheMB = SmallPhone.fastCacheMB(small: SmallPhone.isThis)
    public static let cacheChoicesMB = SmallPhone.fastChoicesMB(small: SmallPhone.isThis)
    /// Experts read ahead per layer (TF_QWEN4_EXPERT_FORECAST) in fast mode; exact mode keeps EngineConfig's 2.
    /// iPhone Duo (14 Dec 2026, 3008 MB, two runs each): 2 and 4 measured the same, both about 9% faster than none; 2 reads less.
    public static let forecastExperts = 2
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
    /// 14 Dec 2026: on again with a reviewer's engine (fa1180dd9: multi-row lanes_mr verify + chained drafting at
    /// depth 2), 30.5 tok/s on the iPhone Duo in their test app.
    public static let mtp = true
    /// Drafted tokens per forward when drafting is on. 15 Dec 2026: 3 with Qwen's Dec 8 MTP weights (the head must
    /// be that update: the older head drafted ~2.9 tokens a pass at depth 5, the new one ~5). On the Duo, depth 3
    /// measured 36.1 / 37.1 tok/s against 33.0 / 34.6 at depth 4 (a reviewer's test app, 59-token Tetris prompt).
    /// 22 Dec 2026: 1. At depth 1 the engine's gate (mtp_gate.zig) also leaves out guesses that would not pay; above 1
    /// every pass drafts. iPhone Duo, 4096 MB cache, a rested phone, the same replies, depth 1 against 3: story 30.8 /
    /// 22.7 tok/s, Finnish 26.6 / 18.0, code 29.7 / 30.8. Several runs in a row slow the phone by about 40%, so compare
    /// only runs with a pause of some minutes before each.
    /// 28 Dec 2026: up to 3, with a reviewer's engine 5babf0f20b (TF_QWEN4_MTP_ADAPT, on by default): it guesses on
    /// only while the chance that all guesses land is worth another row, and stops at 0 or 1 in ordinary text. The same
    /// replies on the Mac. NOT YET MEASURED ON A PHONE: go back to 1 before the release if it loses there to
    /// TF_QWEN4_MTP_DEPTH=1 in the launch environment.
    public static let mtpDepth = "3"
    /// What names the experts read ahead (TF_QWEN4_EXPERT_FORECAST_SRC). "0": the next layer's router on this layer's
    /// input, which costs no GPU pass of its own; "1", exact mode's: the next layer's mixer and router, right more
    /// often. iPhone Duo, 22 Dec 2026, 4096 MB cache, one guess, a rested phone, the same replies: story 31.6 tok/s
    /// with "0" against 30.7, and a quarter less read from storage (12.2 against 16.1 MB a token). The engine reads it
    /// once, at its first load, so after a mode switch it follows at the next start of the app.
    public static let forecastSource = "0"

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
        let wanted = stored > 0 ? stored : family.defaultCacheMB
        return family.isQwen4 && FastMode.isOn ? SmallPhone.clampFast(wanted, small: SmallPhone.isThis) : wanted
    }

    /// What the Caramel voice takes once loaded (iPhone Duo, 17 Dec 2026: 1640 MB) and a margin.
    public static let voiceNeedMB = 1800
    /// Set by the app: whether the voice is on the phone, and whether it is loaded (then free memory is already without it).
    nonisolated(unsafe) public static var voiceInstalled = false
    nonisolated(unsafe) public static var voiceLoaded = false
    /// The voice is loading right now: its memory is coming whatever the next chat model plans.
    nonisolated(unsafe) public static var voiceLoading = false
    /// What the app will use in all once the chat model's cache has filled. The cache fills during the first answers, so
    /// free memory just after a load looks much larger than it is.
    nonisolated(unsafe) private static var expectedMB = 0
    nonisolated(unsafe) private static var noRoomForVoice = false

    /// Qwen4 in fast mode on an 8 GB phone: the app's own limit has room for the voice too, the phone has not
    /// (about 6.4 GiB in all with the mapped weights). The chat model gets the room and the system voice speaks.
    public static func voiceStaysOut(_ family: ModelFamily) -> Bool { SmallPhone.isThis && family.isQwen4 && FastMode.isOn }

    public static func contextTokens(for family: ModelFamily) -> Int {
        ChatMemory.contextTokens(qwen4: family.isQwen4, enabled: ExtendedContext.isOn,
                                 phoneIsLarge: ExtendedContext.supportedOnThisDevice, availableMB: Int(availableBytes() / 1048576))
    }

    static func extraKVMB(for family: ModelFamily, contextTokens: Int) -> Int {
        ChatMemory.extraMB(qwen4: family.isQwen4, contextTokens: contextTokens)
    }

    public static func prefixCacheReserveMB(for family: ModelFamily) -> Int {
        family.isQwen4 ? PrefixCache.activeBudgetMB : 0
    }

    public static func effectiveCacheMB(for family: ModelFamily, requestedMB: Int? = nil, contextTokens: Int = 4096) -> Int {
        var availableMB = Int(availableBytes() / 1048576)
        if family == .inkling2Exl3 {
            let gpuMB = Int((MTLCreateSystemDefaultDevice()?.recommendedMaxWorkingSetSize ?? 0) / 1048576)
            availableMB = SmallPhone.inklingRoomMB(availableMB: availableMB, gpuMB: gpuMB, small: SmallPhone.isThis)
        }
        let needMB = family.engineNeedMB + extraKVMB(for: family, contextTokens: contextTokens) + prefixCacheReserveMB(for: family)
        let voiceToCome = voiceInstalled && !voiceLoaded && !voiceStaysOut(family)
        return ChatMemory.cacheMB(wantedMB: requestedMB ?? wantedCacheMB(for: family), availableMB: availableMB,
                                  needMB: needMB, voiceToComeMB: voiceToCome ? voiceNeedMB : 0, voiceIsComing: voiceLoading)
    }

    /// Whether this model still gets a usable cache (1024 MB, or less if it wants less) beside the loaded voice. When it
    /// does not, the voice is let go before the model loads: the chat matters more, and the system voice speaks.
    public static func fitsBesideLoadedVoice(_ family: ModelFamily, contextTokens: Int = 4096) -> Bool {
        if voiceStaysOut(family) { return false }
        let free = Int(availableBytes() / 1048576)
        let need = family.engineNeedMB + extraKVMB(for: family, contextTokens: contextTokens) + prefixCacheReserveMB(for: family)
        return ChatMemory.fitsBesideVoice(wantedMB: wantedCacheMB(for: family), availableMB: free, needMB: need)
    }

    /// Call just before a chat model loads.
    public static func willLoad(_ family: ModelFamily, cacheMB: Int) {
        noRoomForVoice = voiceStaysOut(family)
        expectedMB = Int(footprint().now / 1048576) + cacheMB + family.engineNeedMB + prefixCacheReserveMB(for: family)
    }

    /// Whether the voice fits beside the chat model with its cache full. Until 17 Dec 2026 only the free memory of the
    /// moment was asked for, and iOS closed the app at the first question when both grew at once.
    public static func voiceFits() -> Bool {
        if noRoomForVoice { return false }
        let free = Int(availableBytes() / 1048576)
        return free > 0 && free - max(0, expectedMB - Int(footprint().now / 1048576)) >= voiceNeedMB - 150   // the app's own 60 MB, and rounding
    }
}

/// Discovers model directories placed in the app's Documents folder by inspecting config.json and folder names.
public enum ModelDiscovery {
    public static func directory(for family: ModelFamily) -> URL? {
        #if targetEnvironment(simulator)
        if SimulatorStandInEngine.isRequested { return SimulatorStandInEngine.modelDirectory }
        #endif
        let candidates = candidates()
        // Prefer the folder the app's own download makes, then an exact family match via config.json model_type /
        // architectures or folder name. With this build's manifest in use (bundled, or from the model list), a folder
        // missing a file or with a file of the wrong size is not a model (see incomplete).
        let manifest = ActiveManifests.manifest(family)
        if let folder = manifest?.folder,
           let own = candidates.first(where: { $0.lastPathComponent == folder && isComplete($0, manifest) }) {
            return own
        }
        if let exact = candidates.first(where: { matches(url: $0, family: family) && isComplete($0, manifest) }) {
            return exact
        }
        // If only one model folder exists and no other family claims it, only return it if it matches.
        return nil
    }

    /// Documents itself and each folder in it with a config.json.
    private static func candidates() -> [URL] {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var out: [URL] = []
        if FileManager.default.fileExists(atPath: docs.appendingPathComponent("config.json").path) {
            out.append(docs)
        }
        // By name: which folder is found first must not depend on the order the system lists them in.
        let kids = ((try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        // A folder ending in .partial is a model download that is not complete and verified yet: never a model.
        for kid in kids where !kid.lastPathComponent.hasSuffix(".partial")
            && FileManager.default.fileExists(atPath: kid.appendingPathComponent("config.json").path) {
            out.append(kid)
        }
        return out
    }

    /// A folder that looks like this family's model but is missing files (the draft head's own excepted) or has one of the wrong size, for the
    /// message that says which (nil when there is none, or there is no manifest).
    public static func incompleteDirectory(for family: ModelFamily) -> (url: URL, report: ModelCheck.Report)? {
        guard let manifest = ActiveManifests.manifest(family) else { return nil }
        for url in candidates() where matches(url: url, family: family) {
            let report = ModelCheck.sizes(dir: url, manifest: manifest)
            if !report.mainProblems.isEmpty { return (url, report) }
        }
        return nil
    }

    /// Folders in Documents that look like this family's model, complete or not.
    static func folders(for family: ModelFamily) -> [URL] {
        candidates().filter { matches(url: $0, family: family) }
    }

    /// The manifest bundled in the app for the family (the model list may name another: see ActiveManifests).
    static func bundledManifest(_ family: ModelFamily) -> ModelManifest? {
        guard let url = Bundle.main.url(forResource: family.rawValue + ".manifest", withExtension: "json") else { return nil }
        return try? ModelManifest.load(from: url)
    }

    private static func isComplete(_ url: URL, _ manifest: ModelManifest?) -> Bool {
        guard let manifest else { return true }
        // The draft head may be missing or older: the model then runs without it (ChatSession offers the update).
        return ModelStore.draftHead(dir: url, manifest: manifest).mainOK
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
            return (modelType.contains("qwen") || name.contains("qwen")) && !ModelStore.isListedModel(dir: url)
        case .qwen4Listed:
            return ModelStore.isListedModel(dir: url)
        case .lfm3_1_7B:
            return modelType.contains("lfm3")
        case .minicpm5_2B:
            // Published as plain Llama; the larger MiniCPM5-15B names an architecture of its own.
            return modelType.contains("llama") && name.contains("minicpm5-2b")
        case .minicpm5_15B:
            return modelType.contains("minicpm5moe")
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
    public var supportsSystemPrompt: Bool { true }
    /// The prompt as the engine's C call reads it: up to the first NUL, so none may be inside.
    static func withoutNUL(_ text: String) -> String {
        text.contains("\u{0}") ? text.replacingOccurrences(of: "\u{0}", with: "") : text
    }

    public let family: ModelFamily
    private var session: OpaquePointer?

    public var isLoaded: Bool { session != nil }

    /// Whether tf_qwen4_reset takes the system message (TF_QWEN4_SYSTEM) anew. The pinned library reads it only at
    /// tf_qwen4_open, so the plain message for a Local API caller is not used and the model still sees the phone tools.
    /// Set this to true together with ENGINE_PINS.json, when the engine is commit 4666154fd or a later one.
    static let resetReadsSystemMessage = false
    private var openedWithPhoneTools = false
    private var held = HeldSystemMessage(readAgainAtReset: Qwen4Engine.resetReadsSystemMessage)
    public var callerToolsBlocked: Bool { openedWithPhoneTools && !Self.resetReadsSystemMessage }

    public init(family: ModelFamily = .qwen4) { self.family = family }

    deinit { close() }

    private static let systemMessage = "You are running entirely on this \(ThisDevice.name) through the TensorFold engine. "
        + "You work offline and need no internet connection. The app reads your answers aloud when the user asks by voice."
    private static let measuredProfile: [(String, String)] = [
        ("TF_QWEN4_GPU_WARM", "1"),
        ("TF_QWEN4_GPU_WARM_GAP_US", "1000"),
        ("TF_QWEN4_EXPERT_SPLIT", "1"),
        ("TF_QWEN4_TG32", "3"),
        ("TF_QWEN4_MOE_SERIAL", "3"),
        ("TF_QWEN4_MOE_SERIAL_T", "1"),
    ]

    /// 4-bit weights asked for in the launch environment (a headless test run) stay in force at every load.
    private static let launchFourBit = ProcessInfo.processInfo.environment["TF_QWEN4_RESIDENT_Q4"]

    /// Launch-environment system prompt override (for headless benchmarks).
    private static let launchSystemMessage = ProcessInfo.processInfo.environment["TF_QWEN4_SYSTEM"]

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
    /// pass of up to 4096 tokens with read-ahead), as a reviewer's local/camera-vision 79273b0 sets it: measured on
    /// the iPhone 16 Pro Max at 229.4 tok/s for a 3.3K-token prompt. MPS stays off until measured on A19/A20.
    /// Each switch is (key, fast value, exact value): the engine turns most of these on when unset, so exact mode
    /// names the values that keep its scalar path and 512-token passes, the prompt reading it shipped with.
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
        ("TF_QWEN4_PREFILL_MACRO", SmallPhone.promptPass(small: SmallPhone.isThis), "512"),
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
        // The small models have none of Qwen4's switches: only the system message.
        guard family.isQwen4 else {
            // Attention, shared layers and the output in 8 bits: about 1 GB less memory, which goes to the expert cache.
            if family == .minicpm5_15B { setenv("TF_MINICPM5_DENSE_Q8", "1", 1) }
            if family == .minicpm5_15B { setenv("TF_MINICPM5_CACHE_MB", String(min(4096, max(64, config.cacheMB))), 1) }
            _ = refreshSystemEnv()
            return
        }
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
        Self.put("TF_QWEN4_RESIDENT_Q8_FILE", Self.residentFileUsable(in: config.modelDir, fourBit: fourBit) ? "1" : nil)
        // Fast mode's prompt reading and decode switches; exact mode's values are the ones it shipped with.
        for (key, fastValue, exactValue) in Self.prefillSwitches { Self.put(key, fourBit ? fastValue : exactValue) }
        for (key, value) in Self.decodeSwitches { Self.put(key, fourBit ? value : nil) }
        Self.applyExperts(fourBit ? experts : nil)
        let mtpFile = config.modelDir.appendingPathComponent(FastMode.mtpExpertsFile).path
        let drafting = fourBit && FastMode.mtp && config.draftHead && FileManager.default.fileExists(atPath: mtpFile)
        Self.put("TF_QWEN4_MTP", drafting ? "1" : nil)
        Self.put("TF_QWEN4_MTP_DEPTH", drafting ? FastMode.mtpDepth : nil)
        // The fastest configuration measured on the iPhone 16 Pro Max (8 Dec 2026: 5.9 tok/s at 1536 MB, the same
        // reply as the reference in every run). The engine's own defaults are unchanged, so the app asks for it.
        // A value in the launch environment wins, so a headless test run can still vary each switch.
        for (key, value) in Self.measuredProfile { setenv(key, value, 0) }
        // Without it the model guesses it is a cloud service and tells the user it needs the internet.
        // Headless benchmark turns stay without it, so their replies remain comparable with the engine's references.
        let env = ProcessInfo.processInfo.environment
        if env["TF_VOICE_TEST"] != nil || (env["TF_QWEN4_AUTOCHAT"] == nil && env["TF_AUTOCHAT"] == nil), Self.launchSystemMessage == nil {
            var sys = Self.systemMessage
            if family == .qwen4Listed, let own = ListedModel.manifest?.instructions, !own.isEmpty { sys += " " + own }
            // The first-run answers (name, what to help with), for the chat on this phone only: never for a
            // local API caller.
            if !Self.plainSystemPrompt, let personal = PersonalStore.systemLine { sys += " " + personal }
            if AgentToolsCore.isEnabled && !Self.plainSystemPrompt {
                sys += "\n" + AgentToolsCore.systemBlock(webSearch: BuiltInSearchStore.source(privateChat: !Self.roomSystemPrompt) != .none, gmail: GmailKeychain.offered(.gmail),
                                                          calendar: GmailKeychain.offered(.calendar), drive: GmailKeychain.offered(.drive),
                                                          outlook: OutlookKeychain.isConnected,
                                                          slack: SlackVault.read() != nil,
                                                          pendant: PendantHIDBridge.isTold, calls: PhoneBook.canCall)
            }
            let canvas = !Self.plainSystemPrompt && UserDefaults.standard.bool(forKey: ChatSession.canvasKey)
            if canvas { sys += "\n" + CanvasCore.standingRule }
            setenv("TF_QWEN4_SYSTEM", sys, 1)
        }
        // Set at every load (a launch value still wins), so switching modes changes it at the next load.
        Self.put("TF_QWEN4_EXPERT_FORECAST", String(fourBit ? FastMode.forecastExperts : config.forecastExperts))
        Self.put("TF_QWEN4_EXPERT_FORECAST_SRC", fourBit ? FastMode.forecastSource : "1")
        Self.put("TF_QWEN4_PREFIX_CACHE_MB", PrefixCache.activeBudgetMB > 0 ? String(PrefixCache.activeBudgetMB) : nil)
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
        var experts = family.isQwen4 ? Self.plannedExperts(config: config) : nil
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
        let message = getenv("TF_QWEN4_SYSTEM").map { String(cString: $0) } ?? ""
        openedWithPhoneTools = message.contains(AgentToolsCore.toolsHeading)
        held.opened(canvasRule: message.contains(CanvasCore.standingRule))
        CanvasCore.ruleGiven = held.canvasRule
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

    public func generateWithImage(prompt: String, imageRowsBF16: [UInt16], gridH: UInt32, gridW: UInt32, maxTokens: Int, temperature: Float, onToken: @escaping (String) -> Bool) -> TurnStats {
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
        let rc: Int32 = Self.withoutNUL(prompt).withCString { cPrompt in
            imageRowsBF16.withUnsafeBufferPointer { rowsBuf in
                tf_qwen4_chat_image(s, cPrompt, strlen(cPrompt), rowsBuf.baseAddress, gridH, gridW, maxTokens, temperature, piece, user, &raw)
            }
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

    /// True while a local API request runs: its turn gets the plain system message, without the phone tools.
    /// Set and cleared on the engine queue, before each reset.
    nonisolated(unsafe) public static var plainSystemPrompt = false
    /// True while the model's memory is a room's or Group mode's: it is told of web search only with the user's own key. Set
    /// on the engine queue at each clean start, read by the next turn.
    nonisolated(unsafe) static var roomSystemPrompt = false
    /// Optional caller-supplied static prefix (system + tools) for a Local API request; never includes phone tools.
    nonisolated(unsafe) public static var apiSystemPrompt: String? = nil

    /// Writes the system message for the engine. Returns whether it has the Canvas rule.
    private func refreshSystemEnv() -> Bool {
        var canvas = false
        let env = ProcessInfo.processInfo.environment
        if env["TF_VOICE_TEST"] != nil || (env["TF_QWEN4_AUTOCHAT"] == nil && env["TF_AUTOCHAT"] == nil), Self.launchSystemMessage == nil {
            if Self.plainSystemPrompt, let custom = Self.apiSystemPrompt, !custom.isEmpty {
                CanvasCore.ruleGiven = false
                let sys = (family == .qwen4Listed ? ListedModel.manifest?.instructions : nil)
                    .flatMap { $0.isEmpty ? nil : $0 + "\n\n" + custom } ?? custom
                setenv("TF_QWEN4_SYSTEM", Self.withoutNUL(sys), 1)
                return false
            }
            // A small model does not know its own name, and gets no tools or page rule: long instructions confuse it.
            var sys = (family.isPlain ? "You are \(family.displayName). " : "") + Self.systemMessage
            if family == .qwen4Listed, let own = ListedModel.manifest?.instructions, !own.isEmpty { sys += " " + own }
            // The first-run answers (name, what to help with), for the chat on this phone only: never for a
            // local API caller.
            if !Self.plainSystemPrompt, let personal = PersonalStore.systemLine { sys += " " + personal }
            if AgentToolsCore.isEnabled && !Self.plainSystemPrompt && !family.isPlain {
                sys += "\n" + AgentToolsCore.systemBlock(webSearch: BuiltInSearchStore.source(privateChat: !Self.roomSystemPrompt) != .none, gmail: GmailKeychain.offered(.gmail),
                                                          calendar: GmailKeychain.offered(.calendar), drive: GmailKeychain.offered(.drive),
                                                          outlook: OutlookKeychain.isConnected,
                                                          slack: SlackVault.read() != nil,
                                                          pendant: PendantHIDBridge.isTold, calls: PhoneBook.canCall)
            }
            canvas = !family.isPlain && !Self.plainSystemPrompt && UserDefaults.standard.bool(forKey: ChatSession.canvasKey)
            if canvas { sys += "\n" + CanvasCore.standingRule }
            setenv("TF_QWEN4_SYSTEM", sys, 1)
        }
        return canvas
    }

    public func reset() throws {
        guard let s = session else { throw EngineError.notLoaded }
        CanvasCore.ruleGiven = held.afterReset(write: refreshSystemEnv)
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
        let planned = family.isQwen4 ? Self.plannedExperts(config: config) : nil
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
        case .qwen4, .qwen4Listed, .lfm3_1_7B, .minicpm5_2B, .minicpm5_15B: return Qwen4Engine(family: family)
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
