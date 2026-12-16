import Darwin
import Foundation
import SwiftUI

struct ChatMessage: Identifiable {
    enum Role { case user, assistant, note }
    let id = UUID()
    let role: Role
    var text: String
}

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isStopped: Bool {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

/// Small on-device event log, so a problem seen on the phone can be read back over the cable afterwards.
/// It holds what happened and when (turn started, stopped, microphone, voice), never the text of a chat.
/// File: Library/Caches/tf-events.log in the app's container; it starts over when it passes 300 KB.
enum EventLog {
    private static let queue = DispatchQueue(label: "tensorfold.eventlog")
    private static let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("tf-events.log")

    static func add(_ text: String) {
        let now = Date()
        queue.async {
            let ms = Int(now.timeIntervalSince1970.truncatingRemainder(dividingBy: 1) * 1000)
            let line = now.ISO8601Format() + String(format: " .%03d ", ms) + text + "\n"
            guard let data = line.data(using: .utf8) else { return }
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 300_000 {
                try? fm.removeItem(at: url)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
    }
}

@MainActor
final class ChatSession: ObservableObject {
    enum Phase: Equatable {
        case idle, loading, ready, generating, failed(String)
        var isFailure: Bool { if case .failed = self { return true } else { return false } }
    }

    nonisolated static let contextTokens = 4096
    nonisolated static let replyTokens = 512

    @Published var selectedModel: ModelFamily
    @Published var availableModels: [ModelFamily] = []
    @Published var cacheMB: Int
    /// Qwen4 fast mode (4-bit always-loaded weights, 2-bit experts; faster and less exact). See `FastMode`.
    @Published var fastMode = FastMode.isOn
    @Published var attachedDocument: AttachedDocument? = nil
    /// Tokens the engine's stream holds now (system message and the chat so far), as the last turn or priming
    /// reported them; 0 before the first report. Sets how much of an attached document fits.
    @Published private(set) var contextUsed = 0
    @Published var messages: [ChatMessage] = []
    @Published var phase: Phase = .idle
    @Published var status = ""
    /// The last load's note for the stats line (fast mode's expert source; empty in exact mode).
    private var engineNote = ""
    @Published var sampling = false
    @Published var checkLines: [String] = []
    @Published var checkMatched = false
    @Published var checking = false

    private let queue = DispatchQueue(label: "tensorfold.engine.serial", qos: .userInitiated)
    private nonisolated(unsafe) var engine: TensorFoldEngine?
    private var stopFlag: StopFlag?
    private var turnStartedAt = Date.distantPast

    /// Streaming hooks (used by VoiceChat). Called on the main actor.
    var onAssistantPiece: ((String) -> Void)?
    /// Called when a turn starts generating (not for headless benchmark turns).
    var onTurnStart: (() -> Void)?
    /// Headless voice test (launch environment TF_VOICE_TEST): true while an answer is still being spoken.
    var voiceBusy: (() -> Bool)?
    static let voiceTest = ProcessInfo.processInfo.environment["TF_VOICE_TEST"] != nil
    var onAssistantDone: (() -> Void)?

    init() {
        let env = ProcessInfo.processInfo.environment
        let detected = ModelDiscovery.availableFamilies()
        self.availableModels = detected

        let initial: ModelFamily
        if let requested = env["TF_AUTOCHAT_MODEL"]?.lowercased(), let family = ModelFamily(rawValue: requested) {
            initial = family
        } else if env["TF_QWEN4_AUTOCHAT"] != nil {
            initial = .qwen4
        } else if let saved = UserDefaults.standard.string(forKey: "tf.selectedModel"),
                  let family = ModelFamily(rawValue: saved),
                  detected.contains(family) {
            initial = family
        } else {
            initial = detected.first ?? .qwen4
        }

        self.selectedModel = initial
        self.cacheMB = EngineMemory.effectiveCacheMB(for: initial)
        let built = Bundle.main.executablePath.flatMap { try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date }
        EventLog.add("app start, built \(built?.ISO8601Format() ?? "?"), model \(initial.rawValue)")
    }

    private func autochatPrompt() -> String? {
        let env = ProcessInfo.processInfo.environment
        for key in ["TF_AUTOCHAT", "TF_QWEN4_AUTOCHAT"] {
            if let q = env[key], !q.isEmpty { return q }
        }
        return nil
    }

    func switchModel(to family: ModelFamily) {
        guard family != selectedModel, phase != .generating, phase != .loading else { return }
        UserDefaults.standard.set(family.rawValue, forKey: "tf.selectedModel")
        selectedModel = family
        cacheMB = EngineMemory.wantedCacheMB(for: family)   // fitted to free memory by load, after the old engine closed
        messages = []
        contextUsed = 0
        checkLines = []
        checkMatched = false
        reload()
    }

    /// Turns Qwen4 fast mode on or off and loads the model again with it. The cache size is the mode's own.
    func setFastMode(_ on: Bool) {
        guard on != fastMode, phase != .generating, phase != .loading else { return }
        UserDefaults.standard.set(on, forKey: FastMode.defaultsKey)
        fastMode = on
        // The mode's own cache, fitted to free memory by load once the old engine has closed (measured now, with the
        // old engine still loaded, it came out at the 128 MB floor: Exact wrote at 2 tok/s).
        cacheMB = EngineMemory.wantedCacheMB(for: selectedModel)
        EventLog.add("fast mode \(on ? "on" : "off"), cache wanted \(cacheMB) MB")
        if phase == .ready || phase.isFailure {
            reload()
        }
    }

    func updateCacheMB(_ newMB: Int) {
        UserDefaults.standard.set(newMB, forKey: selectedModel.cacheDefaultsKey)
        let wanted = newMB > 0 ? newMB : EngineMemory.wantedCacheMB(for: selectedModel)
        guard wanted != cacheMB || phase.isFailure else { return }   // the same cache: nothing to reload
        cacheMB = wanted   // fitted to free memory by load, after the old engine closed
        if phase == .ready || phase.isFailure {
            reload()
        }
    }

    func reload() {
        guard phase != .generating, phase != .loading else { return }
        let old = engine
        engine = nil
        phase = .idle
        contextUsed = 0
        queue.async {
            old?.close()
            if old != nil { Self.waitForRelease() }
            DispatchQueue.main.async { self.load() }
        }
    }

    /// A closed engine's memory can leave the app's footprint after close returns (iPhone Duo, 14 Dec 2026: Qwen4
    /// still showed 4.31 GiB when the next load measured, so Inkling got a 1.8 GB cache instead of 3.8 and wrote at
    /// 12.7 tok/s instead of 14.6). The next load sizes its cache from the memory left, so wait until the footprint
    /// is down near the app's own (at most 5 s).
    private static func waitForRelease() {
        let start = Date()
        let floor: UInt64 = 600 << 20
        while EngineMemory.footprint().now > floor, Date().timeIntervalSince(start) < 5 {
            Thread.sleep(forTimeInterval: 0.1)
        }
        let waited = Date().timeIntervalSince(start)
        EventLog.add(String(format: "engine release waited %.1f s, footprint %@", waited,
                            EngineMemory.formatGiB(EngineMemory.footprint().now)))
        print(String(format: "TF released after %.1f s, footprint %@", waited, EngineMemory.formatGiB(EngineMemory.footprint().now)))
    }

    func load() {
        guard phase == .idle || phase.isFailure else { return }
        availableModels = ModelDiscovery.availableFamilies()
        let family = selectedModel
        guard let dir = ModelDiscovery.directory(for: family) else {
            phase = .failed(family.missingModelHint)
            status = "limit \(EngineMemory.formatGiB(EngineMemory.availableBytes())) available"
            return
        }

        // Ask for the setting's size every load (cacheMB holds the last fitted size, which only ever shrinks).
        let wanted = EngineMemory.wantedCacheMB(for: family)
        let effectiveCache = EngineMemory.effectiveCacheMB(for: family, requestedMB: wanted)
        EventLog.add("load, cache \(effectiveCache) MB of \(wanted) MB wanted")
        cacheMB = effectiveCache
        phase = .loading
        status = "loading \(family.shortName) · cache \(EngineMemory.formatMB(effectiveCache)) · limit \(EngineMemory.formatGiB(EngineMemory.availableBytes()))"
        print("TF before load [\(family.rawValue)]: \(status), footprint \(EngineMemory.formatGiB(EngineMemory.footprint().now)), thermal \(ProcessInfo.processInfo.thermalState.rawValue)")

        let config = EngineConfig(modelDir: dir, contextTokens: Self.contextTokens, cacheMB: effectiveCache)
        let newEngine = EngineFactory.make(family)
        engineNote = ""
        // Fast mode's first load writes the 2-bit expert file (about 8 GB, 18 s on an iPhone 16 Pro Max): a progress
        // line from the size of the file being written, until the load ends.
        var progressTimer: Timer?
        if fastMode, family == .qwen4, ProcessInfo.processInfo.environment["TF_QWEN4_EXPERT_Q2"] == nil,
           FastMode.experts(in: dir) == .writeTwoBitFile {
            let total = Double(FastMode.q2FileBytes) / 1e9
            status = String(format: "Fast Mode, first use: preparing the 2-bit experts (%.1f GB, once)...", total)
            progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.phase == .loading, let f = FastMode.q2WriteProgress(in: dir) else { return }
                    self.status = String(format: "Fast Mode, first use: preparing the 2-bit experts %.1f of %.1f GB (%d%%), once",
                                         f * total, total, Int(f * 100))
                }
            }
        }

        queue.async {
            do {
                let stats = try newEngine.load(config: config)
                self.primeLater(newEngine)
                DispatchQueue.main.async {
                    progressTimer?.invalidate()
                    self.engine = newEngine
                    self.contextUsed = 0
                    self.phase = .ready
                    self.engineNote = stats.note
                    self.status = String(
                        format: "loaded %@ in %.1f s · cache %@ · peak %@",
                        dir.lastPathComponent,
                        stats.loadSeconds,
                        EngineMemory.formatMB(effectiveCache),
                        EngineMemory.formatGiB(stats.peakFootprintBytes)
                    ) + (stats.note.isEmpty ? "" : " · " + stats.note)
                    print("TF " + self.status)
                    if let q = self.autochatPrompt() { self.send(q) }
                }
            } catch {
                let fp = EngineMemory.footprint()
                let msg = error.localizedDescription
                print("TF load failed [\(family.rawValue)]: \(msg), peak \(EngineMemory.formatGiB(fp.peak)), now \(EngineMemory.formatGiB(fp.now)), available \(EngineMemory.formatGiB(EngineMemory.availableBytes())), cache \(effectiveCache) MB")
                DispatchQueue.main.async {
                    progressTimer?.invalidate()
                    self.phase = .failed(msg)
                }
            }
        }
    }

    /// Queues the system message's processing behind the load or reset that just ran: the app is ready at once, and a
    /// message sent meanwhile simply waits its turn on the same queue (no longer than it would have without this).
    private func primeLater(_ eng: TensorFoldEngine) {
        queue.async {
            let stats = eng.prime()
            guard stats.rc != 0 || stats.promptTokens > 0 else { return }
            if stats.rc == 0 {
                let held = stats.contextTokens
                DispatchQueue.main.async { self.contextUsed = held }
            }
            EventLog.add("primed, rc \(stats.rc) \(stats.errorName), \(stats.promptTokens) tok" + String(format: " %.2f s", stats.prefillSeconds))
        }
    }

    func send(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if attachedDocument != nil {
            sendDocument(question: text)
            return
        }
        guard phase == .ready, !text.isEmpty, engine != nil else { return }
        runTurn(prompt: text)
    }

    // MARK: Attached document

    /// Characters per token the cap assumes. The shown estimate uses 4 (English prose is about that); 3.5 leaves
    /// room for text that splits into more tokens, so a document cut to the cap still fits.
    nonisolated static let capCharsPerToken = 3.5
    /// Room kept for the system message before the engine has reported what it holds.
    nonisolated static let systemReserveTokens = 256
    /// Room kept for the chat template and the line that names the document.
    nonisolated static let documentFramingTokens = 32

    /// How many characters of a document fit this chat now, next to a question of `questionChars` characters and a
    /// full-length reply. The engine refuses a turn whose prompt plus `replyTokens` would pass `contextTokens`.
    func documentBudgetChars(questionChars: Int = 0) -> Int {
        let held = contextUsed > 0 ? contextUsed : Self.systemReserveTokens
        let question = max(64, Int((Double(questionChars) / 3.0).rounded(.up)))
        let tokens = Self.contextTokens - held - Self.replyTokens - 1 - Self.documentFramingTokens - question
        return max(0, Int(Double(tokens) * Self.capCharsPerToken))
    }

    /// The fit the chip shows: what would be sent with a short question.
    var attachedDocumentFit: AttachedDocument.Fit? {
        attachedDocument.map { $0.fitted(maxChars: documentBudgetChars()) }
    }

    /// "report.pdf (12 pages)", or "(first 5 of 12 pages)" when the rest did not fit.
    static func documentLabel(_ doc: AttachedDocument, _ fit: AttachedDocument.Fit) -> String {
        guard doc.isPDF else { return fit.truncated ? "\(doc.name) (first part)" : doc.name }
        let total = doc.pageCount == 1 ? "1 page" : "\(doc.pageCount) pages"
        if !fit.truncated { return "\(doc.name) (\(total))" }
        if fit.pages == 0 { return "\(doc.name) (part of page 1 of \(doc.pageCount))" }
        return "\(doc.name) (first \(fit.pages) of \(total))"
    }

    private func sendDocument(question rawQuestion: String) {
        guard phase == .ready, engine != nil, let doc = attachedDocument else { return }
        let question = rawQuestion.isEmpty ? AttachedDocument.defaultQuestion : rawQuestion
        let fit = doc.fitted(maxChars: documentBudgetChars(questionChars: question.count))
        guard !fit.text.isEmpty else {
            messages.append(ChatMessage(role: .note, text: "No room left in this chat for \(doc.name): start a new chat."))
            return
        }
        attachedDocument = nil
        var prompt = "Document: \(doc.name)\n\n" + fit.text + "\n\n"
        if fit.truncated { prompt += "(The document continues; only this first part is included.)\n\n" }
        prompt += question
        let shown = "📄 " + Self.documentLabel(doc, fit) + "\n" + question
        EventLog.add("document turn, \(doc.pageCount) pages, \(fit.text.count) of \(doc.pages.reduce(0) { $0 + $1.count }) chars sent")
        runTurn(prompt: prompt, shownText: shown)
        status = "reading \(doc.name), about \(fit.approxTokens) tok..."
    }

    private func runTurn(prompt text: String, shownText: String? = nil) {
        guard let eng = engine else { return }
        messages.append(ChatMessage(role: .user, text: shownText ?? text))
        messages.append(ChatMessage(role: .assistant, text: ""))
        let index = messages.count - 1
        phase = .generating
        turnStartedAt = Date()
        EventLog.add("turn start, prompt \(text.count) chars, message \(index)")
        if autochatPrompt() == nil || Self.voiceTest { onTurnStart?() }

        let flag = StopFlag()
        self.stopFlag = flag
        let temperature: Float = sampling ? 0.7 : 0
        let isAutochat = autochatPrompt() != nil

        queue.async {
            let stats = eng.generate(prompt: text, maxTokens: Self.replyTokens, temperature: temperature) { piece in
                DispatchQueue.main.async {
                    if index < self.messages.count {
                        if self.messages[index].text.isEmpty {
                            EventLog.add(String(format: "first token %.2f s after turn start", Date().timeIntervalSince(self.turnStartedAt)))
                        }
                        self.messages[index].text += piece
                    }
                    self.onAssistantPiece?(piece)
                }
                return flag.isStopped
            }
            // While the answer is still being read out: what the next turn starts with, whatever is said.
            if !isAutochat { self.primeLater(eng) }
            DispatchQueue.main.async {
                let stopped = flag.isStopped
                self.stopFlag = nil
                self.phase = .ready
                self.onAssistantDone?()
                EventLog.add("turn end, rc \(stats.rc) \(stats.errorName), prefill \(stats.promptTokens) tok" + String(format: " %.2f s, decode ", stats.prefillSeconds) + "\(stats.generatedTokens) tok" + String(format: " %.1f tok/s, stopped ", stats.decodeTokPerSec) + "\(stopped)")
                // A stopped answer says so: a turn that ends after a word or two must not look like a hang.
                if stopped, stats.rc == 0 { self.messages.append(ChatMessage(role: .note, text: "Stopped.")) }
                if stats.rc == 0 { self.contextUsed = stats.contextTokens }
                if stats.rc != 0 {
                    if index < self.messages.count, self.messages[index].text.isEmpty {
                        self.messages.remove(at: index)
                    }
                    let why = stats.errorName == "ContextFull"
                        ? "context full (\(Self.contextTokens) tokens): start a new chat"
                        : "error: \(stats.errorName)"
                    self.messages.append(ChatMessage(role: .note, text: why))
                }
                self.status = String(
                    format: "prefill %d tok %.1f tok/s · decode %d tok %.1f tok/s · ctx %d · peak %@",
                    stats.promptTokens, stats.prefillTokPerSec,
                    stats.generatedTokens, stats.decodeTokPerSec,
                    stats.contextTokens, EngineMemory.formatGiB(stats.peakFootprintBytes)
                ) + (stopped ? " · stopped" : "") + (self.engineNote.hasPrefix("4-bit") ? " · 4-bit experts (no 2-bit file)" : "")
                if isAutochat {
                    print("TF reply: " + (index < self.messages.count ? self.messages[index].text : ""))
                    print("TF rc \(stats.rc) " + self.status + " · thermal \(ProcessInfo.processInfo.thermalState.rawValue)")
                    print("TF after turn: footprint \(EngineMemory.formatGiB(stats.currentFootprintBytes)), available \(EngineMemory.formatGiB(EngineMemory.availableBytes()))")
                    self.engine = nil
                    let finish = {
                        self.queue.async {
                            eng.close()
                            fflush(stdout)
                            exit(0)
                        }
                    }
                    guard Self.voiceTest else { finish(); return }
                    // Voice test: let the answer be spoken to the end (at most 90 s) before the app exits.
                    Task { @MainActor in
                        for _ in 0..<180 {
                            try? await Task.sleep(for: .milliseconds(500))
                            if self.voiceBusy?() != true { break }
                        }
                        print("TF voice test end")
                        finish()
                    }
                }
            }
        }
    }

    /// Stops the running answer. Returns false when the tap was ignored: the Stop button takes the place of the
    /// send arrow the moment a turn starts, so the second tap of a double tap would otherwise cut the answer off
    /// at its first word.
    @discardableResult
    func stop() -> Bool {
        guard let flag = stopFlag else { return false }
        let age = Date().timeIntervalSince(turnStartedAt)
        guard age > 1.0 else {
            EventLog.add(String(format: "stop tap ignored %.2f s after turn start", age))
            return false
        }
        flag.isStopped = true
        EventLog.add(String(format: "stop tapped %.1f s after turn start", age))
        return true
    }

    func newChat() {
        guard phase == .ready, let eng = engine else { return }
        messages = []
        contextUsed = 0
        queue.async {
            do {
                try eng.reset()
                self.primeLater(eng)
            } catch {
                DispatchQueue.main.async { self.phase = .failed(error.localizedDescription) }
            }
        }
    }

    func greedyCheck() {
        guard phase == .ready || phase.isFailure || phase == .idle else { return }
        let family = selectedModel
        guard let dir = ModelDiscovery.directory(for: family) else { return }
        checking = true
        checkMatched = false
        checkLines = ["running \(family.displayName) greedy check..."]

        let old = engine
        engine = nil
        phase = .loading
        let wanted = EngineMemory.wantedCacheMB(for: family)

        queue.async {
            old?.close()
            // Fitted to free memory only now that the old engine is closed.
            let config = EngineConfig(modelDir: dir, contextTokens: Self.contextTokens,
                                      cacheMB: EngineMemory.effectiveCacheMB(for: family, requestedMB: wanted))
            let checker = EngineFactory.make(family)
            let result = checker.greedyCheck(config: config)
            print(result.lines.joined(separator: "\n"))
            DispatchQueue.main.async {
                self.checkLines = result.lines
                self.checkMatched = result.matched
                self.checking = false
                self.messages = []
                self.phase = .idle
                self.load()
            }
        }
    }
}
