import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit

struct ChatMessage: Identifiable {
    enum Role { case user, assistant, note }
    let id = UUID()
    let role: Role
    var text: String
    var image: UIImage? = nil
    /// On an error note: the message to send again when the user taps Try again.
    var retryPrompt: String? = nil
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
    /// Qwen4 fast mode (4-bit always-loaded weights, a larger cache; faster and less exact). See `FastMode`.
    @Published var fastMode = FastMode.isOn
    /// Bytes the draft-head update downloads at most, while the model on the phone lacks the current head (it then runs
    /// without it, Fast mode unchanged); nil when it is current or the update was dismissed.
    @Published private(set) var draftHeadUpdateBytes: Int64?
    private var draftHeadDismissed = false
    /// The tool calls already run since the user's last message (name and arguments). A model that calls the same one
    /// again after seeing its result (Qwen4 on the Duo did, 20 Dec 2026, and the second result filled the context) is
    /// told to answer instead.
    private var chainCalls: [String] = []
    /// The user's last message asks for their Gmail, Slack, calendar or Drive: until a tool has run for it, nothing
    /// the model writes is shown or spoken.
    private var turnNeedsTool = false
    /// The tool this message's request needs, named to the model (AgentToolsCore.serviceTool).
    private var askedTool: String?
    /// The user's own words for this turn (preserved across depth > 0 nudges).
    private var askedPrompt: String = ""
    /// The app already ran the tool this message asked for: the reply is the answer, not held.
    private var appRanTool = false
    /// The voice was told this turn started when the question was sent (before the app's own search).
    private var turnStartAnnounced = false
    /// The app's own Gmail search is running (no model turn yet); Stop ends it.
    private var appSearching = false
    private var appSearchID = 0
    func dismissDraftHeadUpdate() { draftHeadDismissed = true; draftHeadUpdateBytes = nil }
    /// The update finished: load again so the engine takes the draft head.
    func draftHeadMayHaveArrived() {
        guard phase == .ready, selectedModel.isQwen4, draftHeadUpdateBytes != nil || draftHeadDismissed else { return }
        if let dir = ModelDiscovery.directory(for: selectedModel), let m = ActiveManifests.manifest(selectedModel),
           ModelStore.draftHead(dir: dir, manifest: m).ready {
            draftHeadDismissed = false
            reload()
        }
    }
    @Published var agentToolsEnabled = AgentToolsCore.isEnabled
    @Published var webSearchOn = WebSearchKey.isSet
    @Published var slackOn = SlackVault.read() != nil
    @Published var pendantOn = PendantHIDBridge.isAvailable
    private var slackTurn = UUID()

    func updatePendant() {
        let on = PendantHIDBridge.isAvailable
        guard on != pendantOn else { return }
        pendantOn = on
        if agentToolsEnabled && (phase == .ready || phase.isFailure) {
            if phase == .ready { markFreshStart(on ? "Pendant connected." : "Pendant disconnected.") }
            reload()
        }
    }

    func updateSlack() {
        let on = SlackVault.read() != nil
        guard on != slackOn else { return }
        slackOn = on
        slackTurn = UUID()
        SlackConnection.shared.clearSearch()
        if agentToolsEnabled && (phase == .ready || phase.isFailure) {
            if phase == .ready { markFreshStart(on ? "Slack connected." : "Slack disconnected.") }
            reload()
        }
    }

    /// The one Google connection (read-only): each service is on when its scope is granted.
    @Published var gmailOn = GmailKeychain.has(.gmail)
    @Published var calendarOn = GmailKeychain.has(.calendar)
    @Published var driveOn = GmailKeychain.has(.drive)
    @Published var googleEmail = GmailKeychain.email
    @Published var outlookOn = OutlookKeychain.isConnected
    @Published var outlookEmail = OutlookKeychain.email

    func googleOn(_ service: GoogleService) -> Bool {
        switch service {
        case .gmail: return gmailOn
        case .calendar: return calendarOn
        case .drive: return driveOn
        }
    }

    private func readGoogle() {
        gmailOn = GmailKeychain.has(.gmail)
        calendarOn = GmailKeychain.has(.calendar)
        driveOn = GmailKeychain.has(.drive)
        googleEmail = GmailKeychain.isConnected ? GmailKeychain.email : nil
    }
    /// Canvas: answers come as one HTML page, which opens in CanvasView (offline). Off by default.
    @Published private(set) var canvasMode = ChatSession.savedCanvas() || ChatSession.canvasTest
    /// The page to show now (set when a Canvas answer ends, or by "Open Canvas" on a reply).
    @Published var canvasPage: CanvasPage?
    /// "Scroll up" and the like, for the chat screen (ChatScroll).
    let scrollAsked = PassthroughSubject<ChatScroll, Never>()

    /// The app is in front and alone on the screen. Behind another app, or beside one, a scroll is meant for that app.
    private static var fillsScreen: Bool {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return false }
        let window = scene.coordinateSpace.bounds.size, screen = scene.screen.coordinateSpace.bounds.size
        return window.width >= screen.width - 1 && window.height >= screen.height - 1
    }
    nonisolated static let canvasKey = "tf.canvas.on"
    /// The saved Canvas setting. Builds before 0.5 (14) saved it whenever a starter or remix chip was tapped, so it
    /// could be on without the reader ever choosing it: that saved value is cleared once.
    nonisolated static func savedCanvas() -> Bool {
        let d = UserDefaults.standard
        if !d.bool(forKey: "tf.canvas.unstuck1") {
            d.set(true, forKey: "tf.canvas.unstuck1")
            d.set(false, forKey: canvasKey)
        }
        return d.bool(forKey: canvasKey)
    }
    /// Canvas for the next question only (a starter or remix chip), without changing the saved setting; nil follows it.
    private var canvasNext: Bool?
    private var canvasAsked = false
    /// Whether the turn running now (and its tool follow-ups) writes a page.
    private var turnCanvas = false
    /// Said by voice when a page answer ends, since the page itself is not read aloud.
    nonisolated static let pageReadyLine = "Your page is ready."
    nonisolated static let sceneReadyLine = "Your 3D scene is ready."
    /// A photo and a document are not sent together: attaching one drops the other.
    @Published var attachedImage: UIImage? = nil {
        didSet { if attachedImage != nil { attachedDocument = nil } }
    }
    @Published var attachedDocument: AttachedDocument? = nil {
        didSet { if attachedDocument != nil { attachedImage = nil } }
    }
    /// Tokens the engine's stream holds now (system message and the chat so far), as the last turn or priming
    /// reported them; 0 before the first report. Sets how much of an attached document fits.
    @Published private(set) var contextUsed = 0 {
        didSet { if contextUsed == 0 { notesGiven = [] } }   // the engine starts fresh: no note is in it any more
    }
    /// Notes (ids in notes.json) the engine's stream already holds from this chat's questions; not given again.
    private var notesGiven = Set<Int>()
    /// Most tokens of notes in front of one question (the estimate ChatArchive.tokens counts).
    nonisolated static let notesCapTokens = 256
    @Published var visionPreset: VisionResolutionPreset = .fast
    @Published var messages: [ChatMessage] = []
    @Published var phase: Phase = .idle {
        // A finished turn is saved at once, so the chat survives the app closing.
        didSet {
            if oldValue == .generating && phase != .generating {
                UserDefaults.standard.set(false, forKey: Self.turnActiveKey)
                saveChat()
            }
        }
    }
    /// Set while an answer is being written; still set at launch means the app was closed in the middle of one.
    private static let turnActiveKey = "tf.chat.turnActive"
    /// The saved chats for the Chats list, newest first.
    @Published private(set) var savedChats: [ChatArchive.Summary] = []
    let archive = ChatArchive.standard()
    /// The open chat's ID in the archive; nil until its first save.
    private var chatID: String? {
        didSet {
            if oldValue != chatID { slackTurn = UUID(); SlackConnection.shared.clearSearch() }
        }
    }
    /// The chat so far as text, put in front of the next message when the model starts without it in memory
    /// (a reopened chat, a relaunch, a model reload). See `ChatArchive.recap`.
    private var pendingRecap: String?
    private var faceToFaceBegun = false
    /// Tool outcomes the user saw after the last turn, given to the model in front of the next question.
    private var pendingStatus: [String] = []
    /// Room talk: room lines (`[Room] author: text`) the model has not been given yet. They go in front of the next
    /// turn, a room reply or a typed question, newest `RoomPrompt.pendingCap` only.
    private(set) var pendingRoomLines: [String] = []
    @Published var status = ""
    /// True while answering a network Local API request so the UI keeps its layout steady instead of flashing.
    @Published private(set) var servingLocalAPI = false
    private var reprimeTask: Task<Void, Never>?
    /// The last reply's measured decode speed (tokens a second), for the stats line's plain-words part; nil until a
    /// reply has been written since the model loaded.
    @Published private(set) var lastDecodeTokPerSec: Double?
    /// The last load's note for the stats line (fast mode's expert source; empty in exact mode).
    private var engineNote = ""
    @Published var sampling = false
    @Published var checkLines: [String] = []
    @Published var checkMatched = false
    @Published var checking = false

    let agentRunner = iOSAgentRunner()
    /// What a tool did after the user's yes or no (sent, saved, cancelled), for the voice to say; set by VoiceChat.
    var onToolNote: ((String) -> Void)?

    private let queue = DispatchQueue(label: "tensorfold.engine.serial", qos: .userInitiated)
    private nonisolated(unsafe) var engine: TensorFoldEngine?
    private var loadedModelDir: URL?
    var loadedModelLabel: String { loadedModelDir?.lastPathComponent ?? "" }
    private var stopFlag: StopFlag?
    private var turnStartedAt = Date.distantPast

    /// Streaming hooks (used by VoiceChat). Called on the main actor.
    var onAssistantPiece: ((String) -> Void)?
    /// Runs a location tool (where_am_i, save_place, find_place, remind_at_place); set by the sensors build only.
    var onPlaceTool: ((AgentToolsCore.Call) async -> AgentToolsCore.ToolOutcome)?
    /// Changes a voice setting ("voice" or "speak") for the model's `change_setting` tool; set by VoiceChat.
    var onVoiceSetting: ((_ name: String, _ value: String) -> AgentToolsCore.ToolOutcome)?
    /// Called when a turn starts generating (not for headless benchmark turns).
    var onTurnStart: (() -> Void)?
    /// Headless voice test (launch environment TF_VOICE_TEST): true while an answer is still being spoken.
    var voiceBusy: (() -> Bool)?
    /// Lets the Caramel voice go and then calls back, when the next chat model needs its memory.
    var releaseVoice: ((@escaping @MainActor () -> Void) -> Void)?
    static let voiceTest = ProcessInfo.processInfo.environment["TF_VOICE_TEST"] != nil
    var onAssistantDone: (() -> Void)?

    init() {
        #if SENSORS_ENABLED
        AgentToolsCore.placeToolsOn = true
        #endif
        AgentToolsCore.moodsOn = CaramelVoice.installed
        // Headless test of a phone with less memory: this much is taken at the start and kept.
        if let mb = ProcessInfo.processInfo.environment["TF_TEST_HOLD_MB"].flatMap(Int.init), mb > 0 {
            let held = UnsafeMutableRawPointer.allocate(byteCount: mb << 20, alignment: 16384)
            for i in stride(from: 0, to: mb << 20, by: 16384) { held.storeBytes(of: UInt64(i) &* 0x9E3779B97F4A7C15, toByteOffset: i, as: UInt64.self) }
            print("TF test: holding \(mb) MB")
        }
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
            // Qwen4 when it is here, whatever the selector's order: nobody who updates finds another model loaded.
            initial = detected.contains(.qwen4) ? .qwen4 : detected.first ?? .qwen4
        }

        self.selectedModel = initial
        self.cacheMB = EngineMemory.effectiveCacheMB(for: initial)
        let built = Bundle.main.executablePath.flatMap { try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date }
        EventLog.add("app start, built \(built?.ISO8601Format() ?? "?"), model \(initial.rawValue)")
        SlackOutbox.shared.onNote = { [weak self] note in self?.agentRunner.onStatusNote?(note) }
        PendantHIDBridge.shared.onAvailabilityChanged = { [weak self] on in
            guard let self, self.agentToolsEnabled else { return }
            if self.phase == .ready || self.phase.isFailure {
                if self.phase == .ready { self.markFreshStart(on ? "Pendant connected." : "Pendant disconnected.") }
                self.reload()
            } else if self.phase == .loading {
                // Connected while initial model load was in flight; re-open once load finishes so system prompt gets phone_control.
                Task { @MainActor [weak self] in
                    for _ in 0..<40 {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        guard let self else { return }
                        if self.phase == .ready {
                            self.reload()
                            return
                        }
                    }
                }
            }
        }
        PendantHIDBridge.shared.startIfEnabled()
        self.agentRunner.onStatusNote = { [weak self] note in
            self?.messages.append(ChatMessage(role: .note, text: note))
            self?.onToolNote?(note)
            // What happened after a tool call (Saved / Not saved / Cancelled) reaches the model with the next message,
            // so it does not tell the user an event was added when it was not.
            self?.pendingStatus.append(note)
        }
        if autochatPrompt() == nil, let id = archive.currentID, let saved = archive.load(id) {
            chatID = id
            messages = saved.messages.map(Self.chatMessage)
            pendingRecap = ChatArchive.recap(saved.messages)
            if UserDefaults.standard.bool(forKey: Self.turnActiveKey) {
                messages.append(ChatMessage(role: .note, text: "The app was closed while it was answering (iOS can close "
                    + "it when memory runs low). Your chat is restored: send the question again to get the answer."))
                EventLog.add("previous run ended during an answer")
            }
        }
        UserDefaults.standard.set(false, forKey: Self.turnActiveKey)
        savedChats = archive.list()
    }

    // MARK: Saved chats

    private static func chatMessage(_ m: ChatArchive.Message) -> ChatMessage {
        ChatMessage(role: m.role == "user" ? .user : m.role == "assistant" ? .assistant : .note, text: m.text)
    }

    private var archivedMessages: [ChatArchive.Message] {
        messages.compactMap { m in
            if m.role == .assistant && m.text.isEmpty { return nil }   // an answer not yet written
            let role = m.role == .user ? "user" : m.role == .assistant ? "assistant" : "note"
            return ChatArchive.Message(role: role, text: (m.image != nil ? "[photo] " : "") + m.text)
        }
    }

    func saveChat() {
        guard autochatPrompt() == nil, messages.contains(where: { $0.role != .note }) else { return }
        let id = chatID ?? ChatArchive.newID()
        do {
            try archive.save(id: id, model: selectedModel.rawValue, messages: archivedMessages)
            chatID = id
        } catch {
            EventLog.add("chat save failed: \(error.localizedDescription)")
        }
        savedChats = archive.list()
    }

    /// The chat no longer fits in the model's memory: the model starts again and is given the newest part of the chat
    /// (about 900 tokens) with the next message. The chat on screen stays whole; a note says what happened.
    private func keepNewestContext(_ eng: TensorFoldEngine) {
        pendingRecap = ChatArchive.recap(archivedMessages, maxTokens: 900)
        contextUsed = 0
        messages.append(ChatMessage(role: .note, text: "This chat is longer than the model's memory, so from here it "
            + "remembers only the newest part of it. Start a new chat for a fresh topic."))
        EventLog.add("context full: model restarted with the newest part of the chat")
        queue.async {
            do {
                try eng.reset()
                self.primeNow(eng)
            } catch {
                DispatchQueue.main.async { self.phase = .failed(error.localizedDescription) }
            }
        }
    }

    /// Clears the screen for a new chat; the old one stays in the archive.
    private func startFreshChat() {
        saveChat()
        canvasPage = nil   // the page belonged to the chat that is closing
        messages = []
        chatID = nil
        pendingRecap = nil
        pendingStatus = []
        archive.currentID = nil
    }

    /// Opens a saved chat: it is shown again, and the model is given it as text with the next message.
    func openChat(_ id: String) {
        guard phase == .ready, let eng = engine, id != chatID, let saved = archive.load(id) else { return }
        saveChat()
        canvasPage = nil
        chatID = id
        archive.currentID = id
        messages = saved.messages.map(Self.chatMessage)
        pendingRecap = ChatArchive.recap(saved.messages)
        contextUsed = 0
        queue.async {
            do {
                try eng.reset()
                self.primeNow(eng)
            } catch {
                DispatchQueue.main.async { self.phase = .failed(error.localizedDescription) }
            }
        }
    }

    func deleteChat(_ id: String) {
        guard phase != .generating else { return }
        archive.delete(id)
        if id == chatID {
            messages = []
            chatID = nil
            pendingRecap = nil
            if phase == .ready { newChatEngineReset() }
        }
        savedChats = archive.list()
    }

    /// Headless run: whether the second question (TF_AUTOCHAT_NEXT) was already asked.
    private var autochatNextSent = false
    /// Headless run: the models still to switch to (TF_AUTOCHAT_SWITCH, comma-separated ids).
    private var autochatSwitches: [ModelFamily] = (ProcessInfo.processInfo.environment["TF_AUTOCHAT_SWITCH"] ?? "")
        .split(separator: ",").compactMap { ModelFamily(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) }

    /// Headless Canvas test (launch environment TF_AUTOCHAT_CANVAS with TF_AUTOCHAT): Canvas is on for the run, each
    /// page the model writes is printed, and after it has run for a few seconds its verdict is printed: the error
    /// the bar shows (if any) and how much of the canvas is lit, coloured and moving. While there is an error and
    /// TF_AUTOCHAT_FIX rounds are left, Fix it's message is sent, as a tap on the button would. Stops at thermal 3.
    static let canvasTest = ProcessInfo.processInfo.environment["TF_AUTOCHAT_CANVAS"] != nil
    private var canvasTestRound = 0
    private var canvasTestWaiting = false
    private var canvasTestError: (message: String, line: Int)?
    private var canvasTestObservers: [NSObjectProtocol] = []

    private func awaitCanvasVerdict() {
        canvasTestWaiting = true
        guard canvasTestObservers.isEmpty else { return }
        let center = NotificationCenter.default
        canvasTestObservers.append(center.addObserver(forName: .canvasTestError, object: nil, queue: .main) { [weak self] note in
            let message = note.userInfo?["message"] as? String, line = note.userInfo?["line"] as? Int ?? 0
            MainActor.assumeIsolated {
                guard let self, self.canvasTestError == nil, let message else { return }
                self.canvasTestError = (message, line)
            }
        })
        canvasTestObservers.append(center.addObserver(forName: .canvasTestMeasure, object: nil, queue: .main) { [weak self] note in
            let text = note.userInfo?["text"] as? String ?? "?"
            MainActor.assumeIsolated { self?.canvasVerdict(text) }
        })
    }

    private func canvasVerdict(_ measure: String) {
        guard canvasTestWaiting else { return }
        canvasTestWaiting = false
        let thermal = ProcessInfo.processInfo.thermalState.rawValue
        let found = canvasTestError.map { "bar \"\($0.message)\" line \($0.line)" } ?? "no bar"
        print("TF canvas verdict \(canvasTestRound): \(found) · \(measure) · thermal \(thermal)")
        let rounds = Int(ProcessInfo.processInfo.environment["TF_AUTOCHAT_FIX"] ?? "") ?? 0
        if let error = canvasTestError, canvasTestRound < rounds, thermal < 3, let page = canvasPage {
            canvasTestRound += 1
            canvasTestError = nil
            print("TF fix it \(canvasTestRound)")
            if send(CanvasCore.fixPrompt(html: page.html, error: error.message, line: error.line)) { return }
            print("TF fix it was not sent")
        }
        fflush(stdout)
        exit(0)
    }

    /// Voice test: waits until the voice is loaded and the last answer has been heard (each at most 60 s).
    private func afterVoice(_ now: Bool = false, _ work: @escaping () -> Void) {
        guard Self.voiceTest, !now else { work(); return }
        Task { @MainActor in
            for _ in 0..<240 {
                try? await Task.sleep(for: .milliseconds(250))
                if self.voiceBusy?() != true { break }
            }
            print("TF voice ready, available \(EngineMemory.formatGiB(EngineMemory.availableBytes()))")
            work()
        }
    }

    private static func testPicture() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900)).image { c in
            UIColor.white.setFill(); c.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
            UIColor.red.setFill(); c.cgContext.fillEllipse(in: CGRect(x: 380, y: 100, width: 440, height: 440))
            NSAttributedString(string: "HARBOUR", attributes: [.font: UIFont.boldSystemFont(ofSize: 170), .foregroundColor: UIColor.black])
                .draw(at: CGPoint(x: 180, y: 620))
        }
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
        if family.isPlain { attachedImage = nil }
        cacheMB = EngineMemory.wantedCacheMB(for: family)   // fitted to free memory by load, after the old engine closed
        startFreshChat()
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
            markFreshStart(on ? "Switched to Fast mode." : "Switched to Exact mode.")
            reload()
        }
    }

    /// The reload that follows starts the model with no memory of the chat, so the chat says so where it happens.
    private func markFreshStart(_ what: String) {
        guard messages.contains(where: { $0.role != .note }) else { return }
        pendingRecap = ChatArchive.recap(archivedMessages)
        messages.append(ChatMessage(role: .note,
            text: "\(what) The model restarted: it is given the chat above again with your next message."))
    }

    /// Saves the user's web search key, or removes one service's key. The model's instructions name the search tool
    /// only while a key is stored, so the model starts again with the chat given back to it.
    func setWebSearchKey(_ key: String) -> Bool { changeWebSearchKey { WebSearchKey.save(key) } }

    func removeWebSearchKey(_ service: WebSearchService) -> Bool {
        changeWebSearchKey { WebSearchKey.remove(service); return true }
    }

    private func changeWebSearchKey(_ change: () -> Bool) -> Bool {
        guard phase != .generating, phase != .loading else { return false }
        guard change() else { return false }
        let on = WebSearchKey.isSet
        guard on != webSearchOn else { return true }
        webSearchOn = on
        EventLog.add("web search \(on ? "on" : "off")")
        if agentToolsEnabled && (phase == .ready || phase.isFailure) {
            if phase == .ready { markFreshStart(on ? "Web search switched on." : "Web search switched off.") }
            reload()
        }
        return true
    }

    /// Connects one Google service (read-only PKCE OAuth, its scope added to the connected account).
    /// Returns an error string on failure, nil on success.
    func connectGoogle(_ service: GoogleService, clientId: String) async -> String? {
        await connectGoogle([service], clientId: clientId)
    }

    /// One Google sign-in for several services. Returns what went wrong, or what Google's page left unticked.
    func connectGoogle(_ services: [GoogleService], clientId: String) async -> String? {
        guard phase != .generating, phase != .loading else {
            return "Try again when the model is not answering."
        }
        do {
            _ = try await GmailAuthSession.shared.connect(clientId: clientId, services: services)
            let before = GoogleService.allCases.map(googleOn)
            readGoogle()
            let got = services.filter(googleOn), missed = services.filter { !googleOn($0) }
            if !got.isEmpty { Premium.shared.bridgeConnected() }
            EventLog.add("\(got.map(\.rawValue).joined(separator: ", ")) connected (read-only)")
            if before != GoogleService.allCases.map(googleOn) && agentToolsEnabled && (phase == .ready || phase.isFailure) {
                if phase == .ready { markFreshStart("\(GoogleScopes.names(got)) (read-only) connected.") }
                reload()
            }
            if !missed.isEmpty { return GmailCore.Failure.notGranted(GoogleScopes.names(missed)).description }
            return nil
        } catch let f as GmailCore.Failure {
            return f.description
        } catch {
            return error.localizedDescription
        }
    }

    /// Ends the whole Google connection: Gmail, Calendar and Drive (Google cannot take back one scope alone).
    func disconnectGoogle() async {
        await GmailAuthSession.shared.disconnect()
        let changed = gmailOn || calendarOn || driveOn
        readGoogle()
        EventLog.add("google disconnected")
        if changed && agentToolsEnabled && (phase == .ready || phase.isFailure) {
            if phase == .ready { markFreshStart("Google disconnected.") }
            reload()
        }
    }

    func connectOutlook(clientId: String) async -> String? {
        guard phase != .generating, phase != .loading else {
            return "Try again when the model is not answering."
        }
        do {
            let email = try await OutlookAuthSession.shared.connect(clientId: clientId)
            let changed = !outlookOn
            outlookOn = OutlookKeychain.isConnected
            outlookEmail = email
            Premium.shared.bridgeConnected()
            EventLog.add("outlook connected (read-only)")
            if changed && agentToolsEnabled && (phase == .ready || phase.isFailure) {
                if phase == .ready { markFreshStart("Outlook (read-only) connected.") }
                reload()
            }
            return nil
        } catch let f as OutlookCore.Failure {
            return f.description
        } catch {
            return error.localizedDescription
        }
    }

    func disconnectOutlook() async {
        await OutlookAuthSession.shared.disconnect()
        let changed = outlookOn
        outlookOn = false
        outlookEmail = nil
        EventLog.add("outlook disconnected")
        if changed && agentToolsEnabled && (phase == .ready || phase.isFailure) {
            if phase == .ready { markFreshStart("Outlook disconnected.") }
            reload()
        }
    }

    func setAgentToolsEnabled(_ on: Bool) {
        guard on != agentToolsEnabled, phase != .generating, phase != .loading else { return }
        AgentToolsCore.isEnabled = on
        agentToolsEnabled = on
        EventLog.add("agent tools \(on ? "on" : "off")")
        if phase == .ready || phase.isFailure {
            startFreshChat()
            reload()
        }
    }

    func updateCacheMB(_ newMB: Int) {
        UserDefaults.standard.set(newMB, forKey: selectedModel.cacheDefaultsKey)
        let wanted = newMB > 0 ? newMB : EngineMemory.wantedCacheMB(for: selectedModel)
        guard wanted != cacheMB || phase.isFailure else { return }   // the same cache: nothing to reload
        cacheMB = wanted   // fitted to free memory by load, after the old engine closed
        if phase == .ready || phase.isFailure {
            if phase == .ready { markFreshStart("Expert cache changed.") }
            reload()
        }
    }

    func reload() {
        guard phase != .generating, phase != .loading else { return }
        reprimeTask?.cancel()
        reprimeTask = nil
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
        // The loaded voice stays in the footprint: without its share every switch waited the full 5 s (17 Dec 2026).
        let floor: UInt64 = (EngineMemory.voiceLoaded || EngineMemory.voiceLoading ? 600 + 1640 : 600) << 20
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
            // A folder with config.json is not yet a model: every file this build's manifest lists must be there,
            // each at its size.
            if let (_, report) = ModelDiscovery.incompleteDirectory(for: family) {
                let bad = report.mainProblems
                phase = .failed("\(bad.count) of \(report.files.count) model files are missing or the wrong size "
                    + "(first: \(bad[0].path)). Tap Download to fetch them, or copy the whole folder again.")
            } else {
                phase = .failed(family.missingModelHint)
            }
            status = "limit \(EngineMemory.formatGiB(EngineMemory.availableBytes())) available"
            return
        }

        // The voice and the chat model never load at the same time, and the voice goes when this model needs its room.
        if EngineMemory.voiceLoading {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.load() }
            return
        }
        if EngineMemory.voiceLoaded, !EngineMemory.fitsBesideLoadedVoice(family), let releaseVoice {
            releaseVoice { [weak self] in self?.load() }
            return
        }

        // Ask for the setting's size every load (cacheMB holds the last fitted size, which only ever shrinks).
        let wanted = EngineMemory.wantedCacheMB(for: family)
        EngineMemory.voiceInstalled = CaramelVoice.installed
        let effectiveCache = EngineMemory.effectiveCacheMB(for: family, requestedMB: wanted)
        EngineMemory.willLoad(family, cacheMB: effectiveCache)
        EventLog.add("load, cache \(effectiveCache) MB of \(wanted) MB wanted")
        cacheMB = effectiveCache
        phase = .loading
        lastDecodeTokPerSec = nil
        status = "loading \(family.shortName)\(family.isSmall ? "" : " · cache \(EngineMemory.formatMB(effectiveCache))") · limit \(EngineMemory.formatGiB(EngineMemory.availableBytes()))"
        print("TF before load [\(family.rawValue)]: \(status), footprint \(EngineMemory.formatGiB(EngineMemory.footprint().now)), thermal \(ProcessInfo.processInfo.thermalState.rawValue)")

        let manifest = ActiveManifests.manifest(family)
        let head = manifest.map { ModelStore.draftHead(dir: dir, manifest: $0) }
        // The update downloads into the app's own model folder; a folder copied in by hand is not offered one.
        draftHeadUpdateBytes = (head?.ready ?? true) || draftHeadDismissed || dir.lastPathComponent != manifest?.folder
            ? nil : head?.updateBytes
        let config = EngineConfig(modelDir: dir, contextTokens: Self.contextTokens, cacheMB: effectiveCache,
                                  draftHead: head?.ready ?? true)
        let newEngine = EngineFactory.make(family)
        engineNote = ""
        // Fast mode's first load writes the 2-bit expert file (about 8 GB, 18 s on an iPhone 16 Pro Max): a progress
        // line from the size of the file being written, until the load ends.
        var progressTimer: Timer?
        if fastMode, family.isQwen4, ProcessInfo.processInfo.environment["TF_QWEN4_EXPERT_Q2"] == nil,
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
                // Before the engine reads the folder: the files it parses are the ones that were downloaded.
                let installed = manifest.map { InstalledModel.check(manifest: $0, dir: dir) } ?? .sideLoaded
                if case .changed(let path) = installed { throw EngineError.modelChanged(path) }
                let stats = try newEngine.load(config: config)
                self.primeLater(newEngine)
                DispatchQueue.main.async {
                    progressTimer?.invalidate()
                    self.engine = newEngine
                    self.loadedModelDir = dir
                    self.contextUsed = 0
                    self.phase = .ready
                    self.engineNote = stats.note
                    self.status = String(
                        format: "loaded %@ in %.1f s%@ · peak %@",
                        dir.lastPathComponent,
                        stats.loadSeconds,
                        family.isSmall ? "" : " · cache " + EngineMemory.formatMB(effectiveCache),
                        EngineMemory.formatGiB(stats.peakFootprintBytes)
                    ) + (stats.note.isEmpty ? "" : " · " + stats.note) + (installed == .sideLoaded ? " · copied in, not verified" : "")
                    print("TF " + self.status)
                    if let free = ModelStore.freeBytes(at: dir) { print("TF storage free: \(free / 1_000_000) MB") }
                    if let q = self.autochatPrompt() {
                        // Headless photo test: the first question is asked about a drawn picture with a word in it.
                        if ProcessInfo.processInfo.environment["TF_AUTOPHOTO"] != nil { self.attachedImage = Self.testPicture() }
                        self.afterVoice { self.send(q) }
                    }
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
        queue.async { self.primeNow(eng) }
    }

    /// The prime itself; call it only on `queue`.
    private func primeNow(_ eng: TensorFoldEngine) {
        do {
            let stats = eng.prime()
            guard stats.rc != 0 || stats.promptTokens > 0 || stats.contextTokens > 0 else { return }
            if stats.rc == 0 {
                let held = stats.contextTokens
                DispatchQueue.main.async { self.contextUsed = held }
            }
            EventLog.add("primed, rc \(stats.rc) \(stats.errorName), \(stats.promptTokens) tok" + String(format: " %.2f s", stats.prefillSeconds))
        }
    }

    /// Sends the message of an error note again (its Try again button) once the restarted engine is ready.
    func retry(_ note: ChatMessage) {
        guard phase == .ready, engine != nil, let prompt = note.retryPrompt,
              let i = messages.firstIndex(where: { $0.id == note.id }) else { return }
        messages[i].retryPrompt = nil
        runTurn(prompt: prompt, hiddenUserTurn: false, depth: 0)
    }

    /// Returns whether a turn started. When it did not (a document with no room left, not ready), the caller keeps
    /// the typed text so the user does not have to write it again.
    /// Sends with Canvas on or off for this one answer; the Canvas setting stays as it is.
    @discardableResult
    func send(_ rawText: String, canvas: Bool) -> Bool {
        canvasNext = canvas
        let started = send(rawText)
        if !started { canvasNext = nil }
        return started
    }

    // MARK: Room talk

    func addRoomLine(_ line: String) {
        pendingRoomLines.append(line)
        if pendingRoomLines.count > RoomPrompt.pendingCap {
            pendingRoomLines.removeFirst(pendingRoomLines.count - RoomPrompt.pendingCap)
        }
    }

    func clearRoomLines() { pendingRoomLines = [] }

    /// Most tokens of a room reply (asked for in 1 to 3 sentences).
    nonisolated static let roomReplyTokens = 200

    /// Answers one room line (or, with `faceToFace`, a Face to face line, with its own instruction): the room lines not yet given, that line and the room instruction go to the model as
    /// one turn. The line shows in the chat as `shown`; the reply streams into the chat but is not spoken while it
    /// is written (Room talk posts it first, then speaks it). Phone tools do not run in a room turn: a tool call in
    /// the reply is left out. `done` gets the reply text, or nil when the turn failed, was stopped or said nothing.
    /// Returns whether the turn started (the model must be ready). An empty `shown`: the line is in the chat already.
    @discardableResult
    func sendRoomTurn(line: String, shown: String, name: String, faceToFace: Bool = false, phoneLines: Int = 1,
                      talk: FaceTalk = .topic, other: String? = nil, figures: Bool = false, about: String? = nil,
                      done: @escaping (String?) -> Void) -> Bool {
        guard phase == .ready, engine != nil else { return false }
        #if SENSORS_ENABLED
        let lobster = UserDefaults.standard.string(forKey: "tf.stage.avatar") == "lobster"   // StageAvatar.key
        let identity = FaceToFacePrompt.asksAboutSelf(line)
            ? FaceToFacePrompt.identity(name: name, lobster: lobster, model: selectedModel.displayName) : nil
        // A talk at the table starts fresh after a relaunch: the saved chat took 10 s to read in again and brought
        // old subjects back (16 Dec 2026). Later restarts of the model in the same run do give the talk back.
        if faceToFace, !faceToFaceBegun {
            faceToFaceBegun = true
            pendingRecap = nil
        }
        let cannotLookUp = faceToFace && !webSearchOn && other != nil && line.hasPrefix("[Face to face] person:")
            && FaceToFacePrompt.needsLiveData(line) && talk != .answer
        let prompt = faceToFace ? FaceToFacePrompt.turn(lines: pendingRoomLines + [line], name: name, identity: identity, phoneLines: phoneLines,
                                                          talk: cannotLookUp ? .relay : talk, other: other, figures: figures, about: about)
            : RoomPrompt.turn(lines: pendingRoomLines + [line], name: name)
        #else
        let prompt = RoomPrompt.turn(lines: pendingRoomLines + [line], name: name)
        #endif
        pendingRoomLines = []
        #if SENSORS_ENABLED
        // A question only, a person's or the other phone's ("ask your friend about it"): another phone saying "weather
        // check" had this one read its position (16 Dec 2026). Not for the phone that only passes the question on.
        if faceToFace, talk != .relay || !line.hasPrefix("[Face to face] person:"),
           line.hasPrefix("[Face to face] person:") || FaceToFacePrompt.asks(line), EnvironmentQuestion.matches(line), let reading = environmentReading {
            // "How is your environment?": the phone's sensors are read first and the reading goes in front of the line.
            phase = .generating
            Task { @MainActor in
                let measured = await reading()
                self.phase = .ready
                self.runTurn(prompt: measured + "\n" + prompt + "\n" + FaceToFacePrompt.shortReading, shownText: shown, hiddenUserTurn: false, depth: 0,
                             room: done, faceToFace: true, faceLine: line)
            }
            return true
        }
        #endif
        runTurn(prompt: prompt, shownText: shown, hiddenUserTurn: false, depth: 0, room: done, faceToFace: faceToFace, faceLine: faceToFace ? line : nil)
        return true
    }

    /// Reads the phone's sensors for an environment question (set by the app in sensors builds).
    /// The next room turn writes a page: more tokens, and the page opens when it is done.
    private var roomPage = false

    /// Face to face: writes the program that draws the figures another phone sent, and opens it. `done` gets the whole
    /// reply; the caller speaks the words around the code. The model starts empty for it: with the chat in front it copied
    /// an older page, mistakes included (16 Dec 2026). The chat is given back with the next line.
    @discardableResult
    func sendGraphTurn(figures: String, from name: String, done: @escaping (String?) -> Void) -> Bool {
        guard phase == .ready, let eng = engine else { return false }
        roomPage = true
        runTurn(prompt: FaceToFacePrompt.graphPrompt(figures: ProgramCheck.summary(figures)), shownText: "\u{1F4C8} Figures from \(name), over Wi-Fi",
                hiddenUserTurn: false, depth: 0, room: { [weak self] reply in
                    guard let self else { return }
                    guard let reply, let html = CanvasCore.html(in: reply) else { self.forgetPage(eng); done(reply); return }
                    self.checkPage(ProgramCheck.page(html, figures: figures), tries: 0) { self.forgetPage(eng); done(reply) }
                }, faceToFace: true)
        return true
    }

    #if SENSORS_ENABLED
    /// Group mode, shared work: one step of a job (a plan, a part, a review, a fix). The model starts clean for it, as
    /// for a page, and is given back the chat afterwards; `maxTokens` replaces the page's reply room. The prompt shows
    /// in the chat as `shown`.
    @discardableResult
    func sendWorkTurn(prompt: String, shown: String, maxTokens: Int, done: @escaping (String?) -> Void) -> Bool {
        guard phase == .ready, let eng = engine else { return false }
        roomPage = true
        workTokens = maxTokens
        runTurn(prompt: prompt, shownText: shown, hiddenUserTurn: false, depth: 0, room: { [weak self] reply in
            self?.forgetPage(eng)
            done(reply)
        }, faceToFace: true)
        return true
    }

    /// Group mode, shared work: the joined page opens in Canvas. With `mend` (the phone that joined it) it is first run
    /// without a screen and mended like a drawn graph; `done` gets the page as it opened, for the other phones.
    func openWorkPage(_ html: String, mend: Bool, done: @escaping (String) -> Void) {
        let eng = engine
        checkPage(html, tries: mend ? 0 : 2) { [weak self] in
            guard let self else { return }
            if mend, let eng { self.forgetPage(eng) }
            done(self.canvasPage?.html ?? html)
        }
    }

    /// The reply room of the next work turn.
    private var workTokens: Int?
    #endif

    private func forgetPage(_ eng: TensorFoldEngine) {
        pendingRecap = ChatArchive.recap(archivedMessages.filter { !$0.text.contains("```") && !$0.text.contains("\u{1F527}") }, maxTokens: 400)
        contextUsed = 0
        queue.async {
            do {
                try eng.reset()
                self.primeNow(eng)
            } catch {
                DispatchQueue.main.async { self.phase = .failed(error.localizedDescription) }
            }
        }
    }

    /// Runs the page without a screen first. A left-out bracket is put in here; another mistake the model mends, twice at
    /// most, and then the page opens as it is.
    private func checkPage(_ page: String, tries: Int, done: @escaping () -> Void) {
        Task { @MainActor [weak self] in
            let began = Date()
            // A script that never ends must not hold the app: after five seconds the page opens unchecked.
            let checked = await withCheckedContinuation { (c: CheckedContinuation<(String, Int, ProgramCheck.Fault?)?, Never>) in
                let once = OnceFlag()
                DispatchQueue.global(qos: .userInitiated).async {
                    let (html, added) = ProgramCheck.closingBrackets(in: page)
                    let fault = ProgramCheck.fault(in: html)
                    if once.take() { c.resume(returning: (html, added, fault)) }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if once.take() { c.resume(returning: nil) } }
            }
            guard let self else { return }
            let (html, added, fault) = checked ?? (page, 0, nil)
            EventLog.add("face to face: page \(html.count) chars, " + (checked == nil ? "not checked in time" : fault.map { "line \($0.line): \($0.message)" } ?? "runs")
                + ", brackets added \(added), mended \(tries)" + String(format: ", %.2f s", Date().timeIntervalSince(began)))
            EventLog.add("face to face: page base64 " + Data(html.utf8).base64EncodedString())
            if let fault, tries < 2, self.phase == .ready, let line = ProgramCheck.line(fault.line, of: html) {
                self.runTurn(prompt: FaceToFacePrompt.mendPrompt(line: line, error: fault.message), shownText: "\u{1F527} Mending line \(fault.line)",
                             hiddenUserTurn: false, depth: 0, room: { [weak self] reply in
                                 guard let self else { return }
                                 let new = reply.flatMap(ProgramCheck.mended) ?? line
                                 self.checkPage(ProgramCheck.replacing(line: fault.line, of: html, with: new), tries: tries + 1, done: done)
                             }, faceToFace: true)
                return
            }
            self.canvasPage = CanvasPage(html: html, prompt: "Graph")
            done()
        }
    }

    private final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false
        func take() -> Bool { lock.lock(); defer { taken = true; lock.unlock() }; return !taken }
    }

    var prepareEnvironment: (@MainActor () async -> Void)?
    var environmentReading: (@MainActor () async -> String)?
    /// Reads battery/memory/thermal/model status for this phone and paired phones (set in sensors builds only).
    var phoneStatusReading: (@MainActor () async -> String)?
    /// Tools a face-to-face turn may run: reading prices and the web, and the notes (a tester's demo, 16 Dec 2026).
    /// Nothing that sends, books or changes anything: other phones' voices reach these turns too.
    /// No Gmail, Google Calendar or Google Drive either: anyone in the room could ask the phone to read the owner's
    /// mail, appointments or documents aloud.
    static let faceToFaceTools: Set<String> = ["where_am_i", "phone_status", "market_quote", "web_search", "save_note", "search_notes"]

    @discardableResult
    func send(_ rawText: String) -> Bool {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if attachedDocument != nil {
            return sendDocument(question: text)
        }
        let photo = attachedImage
        guard phase == .ready, (!text.isEmpty || photo != nil), engine != nil else { return false }
        // "Scroll up" with this chat in front: the chat scrolls. No line is added, since every new line brings the end
        // back into view.
        if photo == nil, canvasPage == nil, autochatPrompt() == nil, Self.fillsScreen, let way = ChatScroll.command(text) {
            EventLog.add("chat scroll: \(way)")
            onTurnStart?()
            scrollAsked.send(way)
            onAssistantDone?()   // nothing to say: a spoken conversation listens on
            return true
        }
        reprimeTask?.cancel()
        reprimeTask = nil
        attachedImage = nil
        let effectivePrompt = text.isEmpty ? "Describe what is in this photo concisely." : text
        #if SENSORS_ENABLED
        if photo == nil, EnvironmentQuestion.matches(text), let reading = environmentReading {
            phase = .generating
            Task { @MainActor in
                let measured = await reading()
                self.phase = .ready
                self.runTurn(prompt: measured + "\n" + effectivePrompt, shownText: text, hiddenUserTurn: false, depth: 0)
            }
            return true
        }
        #endif
        // "Open my calendar", "open chrome", "show me Slack": the app opens that app; no model turn.
        if photo == nil, autochatPrompt() == nil, let target = AgentToolsCore.openApp(text), let url = URL(string: target.url) {
            messages.append(ChatMessage(role: .user, text: text))
            EventLog.add("open app: \(target.name)")
            UIApplication.shared.open(url, options: [:]) { ok in
                EventLog.add("open app: \(target.name) \(ok ? "opened" : "not opened")")
                if !ok {
                    if PendantHIDBridge.isAvailable {
                        Task { @MainActor in
                            let note = await PendantHIDBridge.shared.openViaSpotlight(target.name)
                            self.messages.append(ChatMessage(role: .note, text: note))
                            self.saveChat()
                        }
                    } else {
                        let note = "\(target.name) could not be opened. Is it installed?"
                        self.messages.append(ChatMessage(role: .note, text: note))
                        self.onToolNote?(note)
                    }
                }
            }
            return true
        }
        // Any other "open <App>" while the ESP32 pendant is connected: launch via Spotlight over HID keyboard.
        if photo == nil, agentToolsEnabled, PendantHIDBridge.isAvailable, autochatPrompt() == nil,
           let appName = PendantHIDCore.directOpenAppName(for: text) {
            messages.append(ChatMessage(role: .user, text: text))
            EventLog.add("pendant open app: \(appName)")
            Task { @MainActor in
                let note = await PendantHIDBridge.shared.openViaSpotlight(appName)
                self.messages.append(ChatMessage(role: .note, text: note))
                self.saveChat()
            }
            return true
        }
        // Direct user voice/text commands ("scroll up", "move right", "click", "type …"): user explicitly spoke
        // or typed the command directly, so execute immediately on the connected ESP32 pendant without an LLM turn
        // or confirmation card, then re-open hands-free listening for the next command.
        if photo == nil, agentToolsEnabled, PendantHIDBridge.isAvailable, autochatPrompt() == nil,
           let call = PendantHIDCore.directCall(for: text) {
            messages.append(ChatMessage(role: .user, text: text))
            onTurnStart?()
            EventLog.add("pendant direct: \(call.arg("action"))")
            Task { @MainActor in
                let outcome = await PendantHIDBridge.shared.run(call)
                EventLog.add("pendant direct done: \(outcome.shown)")
                self.messages.append(ChatMessage(role: .note, text: outcome.shown))
                self.saveChat()
                self.onAssistantDone?()   // ends the turn for the voice, which then listens again
            }
            return true
        }
        // A plain "search gmail for …": the app runs the search and the model reads the result. Left to itself the
        // phone's model often answers from memory instead of calling the tool.
        if photo == nil, agentToolsEnabled, gmailOn, autochatPrompt() == nil, let words = AgentToolsCore.gmailAsk(text) {
            phase = .generating
            status = "Searching Gmail…"
            messages.append(ChatMessage(role: .user, text: text))
            onTurnStart?()            // while the voice still knows this question was spoken
            turnStartAnnounced = true
            EventLog.add("the request names a Gmail search: the app runs it")
            appSearchID += 1
            let id = appSearchID
            appSearching = true
            turnStartedAt = Date()
            Task { @MainActor in
                let outcome = AgentToolsCore.wantsNearest(text, query: words)
                    ? await self.agentRunner.gmailNext(query: words)
                    : await self.agentRunner.google(AgentToolsCore.Call(name: "gmail_search", args: ["query": words]))
                // Stop was tapped while the search ran: its result is dropped.
                guard id == self.appSearchID, self.appSearching else { return }
                self.appSearching = false
                self.messages.append(ChatMessage(role: .note, text: outcome.shown))
                self.phase = .ready
                self.status = ""
                self.appRanTool = true
                self.runTurn(prompt: effectivePrompt + "\n\n[The app ran gmail_search for this request]\n" + outcome.forModel
                                + "\n[If no email is listed, say that nothing was found. Never invent an email.]",
                             shownText: "", hiddenUserTurn: false, depth: 0)
            }
            return true
        }
        runTurn(prompt: effectivePrompt, image: photo, hiddenUserTurn: false, depth: 0)
        return true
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

    private func sendDocument(question rawQuestion: String) -> Bool {
        guard phase == .ready, engine != nil, let doc = attachedDocument else { return false }
        let question = rawQuestion.isEmpty ? AttachedDocument.defaultQuestion : rawQuestion
        let fit = doc.fitted(maxChars: documentBudgetChars(questionChars: question.count))
        guard !fit.text.isEmpty else {
            messages.append(ChatMessage(role: .note, text: "No room left in this chat for \(doc.name): start a new chat."))
            return false
        }
        attachedDocument = nil
        var prompt = "Document: \(doc.name)\n\n" + fit.text + "\n\n"
        if fit.truncated { prompt += "(The document continues; only this first part is included.)\n\n" }
        prompt += question
        let shown = "📄 " + Self.documentLabel(doc, fit) + "\n" + question
        EventLog.add("document turn, \(doc.pageCount) pages, \(fit.text.count) of \(doc.pages.reduce(0) { $0 + $1.count }) chars sent")
        runTurn(prompt: prompt, shownText: shown, hiddenUserTurn: false, depth: 0)
        status = "reading \(doc.name), about \(fit.approxTokens) tok..."
        return true
    }

    private func runTurn(prompt question: String, shownText: String? = nil, image: UIImage? = nil, hiddenUserTurn: Bool,
                         depth: Int, contextRetry: Bool = false, room: ((String?) -> Void)? = nil,
                         faceToFace: Bool = false, faceLine: String? = nil, repairing: Bool = false) {
        guard let eng = engine else { return }
        cancelIdleReprime()
        // Notes from memory (the save_note tool's notes.json): the ones that match this question go in front of it,
        // quoted, under notesCapTokens. Only for a question the user typed, with tools on; not with a document,
        // whose room was measured without them.
        var notesBlock = ""
        var notesIDs: [Int] = []
        if !hiddenUserTurn, depth == 0, shownText == nil || faceToFace, agentToolsEnabled, autochatPrompt() == nil {
            let saved = NotesStore.defaultStore().load()
            if !saved.isEmpty {
                let notes = saved.enumerated().map { NotesMemory.Note(id: $0.offset + 1, text: $0.element.t, told: $0.element.at) }
                let found = NotesMemory.lookup(question: question, notes: notes, cap: Self.notesCapTokens,
                                               exclude: notesGiven, cost: ChatArchive.tokens)
                if !found.ids.isEmpty {
                    notesBlock = found.block + "\n\n"
                    notesIDs = found.ids
                    EventLog.add("notes: \(found.ids.count) of \(notes.count) given, about \(found.tokens) tok, \(found.candidates) matched")
                }
            }
        }
        var wordsOnly = ""
        if depth == 0 {
            // A document question is answered in words; a starter or remix may ask for one page (or none) once.
            // The answer to the app's own Gmail search, or a request for Gmail, Calendar, Drive or Slack, is words, not a
            // page: with Canvas on it came back as HTML (a tester and codexmb, 21 Dec 2026).
            let serviceTurn = appRanTool || (!hiddenUserTurn && agentToolsEnabled
                && AgentToolsCore.serviceTool(question, gmail: gmailOn, calendar: calendarOn, drive: driveOn, slack: slackOn) != nil)
            // A model told the page rules earlier in this chat can still write a page: say this one is words.
            if serviceTurn && canvasMode { wordsOnly = "\n(Answer this one in words, without a code block or a page.)" }
            turnCanvas = serviceTurn ? false
                : (hiddenUserTurn ? canvasMode : (shownText == nil ? (canvasNext ?? canvasMode) : false))
            // A starter, a remix or Fix it asks for a page; for anything else the model decides.
            canvasAsked = turnCanvas && (canvasNext == true || CanvasCore.isFollowUp(question))
            canvasNext = nil
        }
        #if SENSORS_ENABLED
        let faceTokens = faceLine.map(FaceToFacePrompt.asksForCode) == true ? Self.replyTokens : FaceToFacePrompt.spokenTokens
        #else
        let faceTokens = Self.replyTokens
        #endif
        let pageTurn = roomPage
        roomPage = false
        #if SENSORS_ENABLED
        let workBudget = workTokens
        workTokens = nil
        #else
        let workBudget: Int? = nil
        #endif
        let replyBudget = workBudget ?? (pageTurn ? CanvasCore.replyTokens : faceToFace ? faceTokens
            : (room != nil ? Self.roomReplyTokens : (turnCanvas ? CanvasCore.replyTokens : Self.replyTokens)))
        if !hiddenUserTurn, depth == 0, contextUsed > 0,
           contextUsed + ChatArchive.tokens(notesBlock + question) + replyBudget + 64 > Self.contextTokens {
            // This question would not fit after the chat so far: start the model again with the newest part of the chat.
            keepNewestContext(eng)
        }
        if !hiddenUserTurn {
            // Empty: the caller has put the line on the screen already (Group mode, text only).
            if shownText != "" { messages.append(ChatMessage(role: .user, text: shownText ?? question, image: image)) }
            UserDefaults.standard.set(true, forKey: Self.turnActiveKey)
            saveChat()   // the question is kept even if the app is closed while answering
        }
        // The model restarted without this chat (reopened, relaunched or reloaded): give it back as text. Not with a
        // document, whose room was measured without it; the next plain message carries it. A failed turn gives it
        // back (see the turn end).
        // A tool result sent again after the chat was trimmed carries the recap too: without it the model has the result
        // but not the question (codexmb's review, 20 Dec 2026).
        let recapGiven: String? = ((!hiddenUserTurn && depth == 0 && (shownText == nil || room != nil))
            || (hiddenUserTurn && contextRetry)) ? pendingRecap : nil
        if let recapGiven, !pageTurn {
            pendingRecap = nil
            EventLog.add("chat recap given, \(recapGiven.count) chars")
        }
        if !hiddenUserTurn, depth == 0, !canvasMode, CanvasCore.ruleGiven {
            pendingStatus.append(CanvasCore.offStatus)
            CanvasCore.ruleGiven = false
        }
        var statusBlock = ""
        if !hiddenUserTurn && depth == 0 && !pendingStatus.isEmpty {
            statusBlock = "[App: " + pendingStatus.joined(separator: "; ") + "]\n"
            pendingStatus = []
        }
        // Room lines heard since the model's last turn go in front of a typed question (a room turn carries its own).
        var roomBlock = ""
        if !hiddenUserTurn && depth == 0 && shownText == nil && room == nil && !pendingRoomLines.isEmpty {
            roomBlock = RoomPrompt.block(pendingRoomLines)
            pendingRoomLines = []
        }
        var canvasAsk = ""
        if turnCanvas, !hiddenUserTurn, depth == 0 {
            if canvasAsked {
                canvasAsk = CanvasCore.turnSuffix
            } else if !selectedModel.isQwen4 || !CanvasCore.ruleGiven {
                canvasAsk = CanvasCore.choiceSuffix
                CanvasCore.ruleGiven = selectedModel.isQwen4
            }
        }
        let canvasTurn = turnCanvas   // a page is not read aloud, the words before it are
        var canvasSpoken = 0
        // A request for a service names its tool to the model before the first reply.
        if depth == 0 {
            askedPrompt = hiddenUserTurn ? "" : (shownText ?? question)
            askedTool = (!appRanTool && !hiddenUserTurn && agentToolsEnabled && autochatPrompt() == nil && !pageTurn
                         && room == nil && !faceToFace && image == nil)
                ? AgentToolsCore.serviceTool(question, gmail: gmailOn, calendar: calendarOn, drive: driveOn, slack: slackOn) : nil
            if let askedTool { EventLog.add("the request needs \(askedTool): the model is told before its reply") }
        }
        let toolHint = depth == 0 ? (askedTool.map { AgentToolsCore.toolHint($0) } ?? "") : ""
        let text = pageTurn ? question : notesBlock + statusBlock + (recapGiven ?? "") + roomBlock + question + canvasAsk + wordsOnly + toolHint
        messages.append(ChatMessage(role: .assistant, text: ""))
        let index = messages.count - 1
        phase = .generating
        turnStartedAt = Date()
        EventLog.add("turn start, prompt \(text.count) chars, photo \(image != nil), message \(index), depth \(depth)")
        if !hiddenUserTurn, room == nil, (autochatPrompt() == nil || Self.voiceTest) {
            if turnStartAnnounced { turnStartAnnounced = false } else { onTurnStart?() }
        }

        let flag = StopFlag()
        self.stopFlag = flag
        // Face to face always varies a little: the same words for the same kind of line stop a talk between phones.
        let temperature: Float = pageTurn ? 0 : repairing ? 0.9 : (sampling || faceToFace ? 0.7 : 0)
        let isAutochat = autochatPrompt() != nil
        let toolsOn = agentToolsEnabled && !isAutochat
        if depth == 0 {
            turnNeedsTool = !appRanTool && !hiddenUserTurn && toolsOn && !pageTurn && room == nil && !faceToFace && image == nil
                && AgentToolsCore.serviceTool(question, gmail: gmailOn, calendar: calendarOn, drive: driveOn, slack: slackOn) != nil
        }
        let appRan = depth == 0 && appRanTool   // this turn carries the result of the app's own search
        if depth == 0 { appRanTool = false }
        let guarded = turnNeedsTool && toolsOn && depth < 2 && (depth == 0 || chainCalls.isEmpty)
        if guarded { EventLog.add("the request needs a tool: the reply is held until one is called") }
        if depth == 0 { slackTurn = UUID(); SlackConnection.shared.clearSearch() }
        let preset = visionPreset
        let modelDir = loadedModelDir

        var preparedPhoto: PreparedPhoto? = nil
        if let photo = image {
            do {
                preparedPhoto = try VisionEncoder.prepareRGB(image: photo, preset: preset)
                status = "encoding photo (\(preparedPhoto!.width)×\(preparedPhoto!.height) · \(preparedPhoto!.visualTokens) tok)..."
            } catch {
                self.stopFlag = nil
                self.phase = .ready
                self.messages.append(ChatMessage(role: .note, text: "⚠️ \(error.localizedDescription)"))
                return
            }
        }

        let mayThink = selectedModel.isPlain   // see Thoughts
        var rawReply = ""
        var spokenPrefixLen = 0
        var guardCut = false
        var loopCut = false
        var loopChecked = 0

        queue.async {
            var vitSeconds: Double = 0
            let stats: TurnStats
            let tokenCallback: (String) -> Bool = { piece in
                DispatchQueue.main.async {
                    rawReply += piece
                    let seen = mayThink ? Thoughts.answer(rawReply, finished: false) : rawReply
                    let shown = toolsOn ? AgentToolsCore.visible(seen) : seen
                    if guarded {
                        // Only a tool call is expected here. Prose is neither shown nor spoken, and a long one is cut.
                        if shown.count > 240, !guardCut { guardCut = true; flag.isStopped = true }
                        return
                    }
                    // The model sometimes repeats the same lines until the reply limit: stop it there.
                    if !loopCut, !pageTurn, rawReply.count - loopChecked >= 40 {
                        loopChecked = rawReply.count
                        if LoopGuard.repeatStart(rawReply) != nil { loopCut = true; flag.isStopped = true }
                    }
                    if index < self.messages.count {
                        if self.messages[index].text.isEmpty && !shown.isEmpty {
                            EventLog.add(String(format: "first token %.2f s after turn start", Date().timeIntervalSince(self.turnStartedAt)))
                            if Self.voiceTest { print(String(format: "TF first token %.2f s", Date().timeIntervalSince(self.turnStartedAt))) }
                        }
                        self.messages[index].text = shown
                    }
                    if canvasTurn {
                        let words = CanvasCore.spoken(shown)
                        if words.count > canvasSpoken {
                            self.onAssistantPiece?(String(words.dropFirst(canvasSpoken)))
                            canvasSpoken = words.count
                        }
                    } else if mayThink {
                        let flow = Thoughts.flow(rawReply, finished: false)
                        let told = toolsOn ? AgentToolsCore.visible(flow) : flow
                        if told.count > spokenPrefixLen {
                            self.onAssistantPiece?(String(told.dropFirst(spokenPrefixLen)))
                            spokenPrefixLen = told.count
                        }
                    } else if toolsOn {
                        if shown.count > spokenPrefixLen {
                            let startIdx = shown.index(shown.startIndex, offsetBy: spokenPrefixLen)
                            let delta = String(shown[startIdx...])
                            spokenPrefixLen = shown.count
                            self.onAssistantPiece?(delta)
                        }
                    } else {
                        self.onAssistantPiece?(piece)
                    }
                }
                // The voice and the model share the graphics chip: while the voice is about to run out of sound, the model
                // waits (it writes several times faster than anyone speaks).
                let held = Date()
                while CaramelVoice.runningShort, !flag.isStopped, Date().timeIntervalSince(held) < 4 { usleep(15_000) }
                return flag.isStopped
            }

            if let prep = preparedPhoto, let dir = modelDir {
                do {
                    let encoded = try VisionEncoder.encode(modelDir: dir, prepared: prep)
                    vitSeconds = encoded.encodeSeconds
                    DispatchQueue.main.async {
                        self.status = String(format: "photo encoded in %.1f s (%d tok) · reading...", vitSeconds, encoded.visualTokens)
                    }
                    stats = eng.generateWithImage(
                        prompt: text,
                        imageRowsBF16: encoded.bf16Rows,
                        gridH: encoded.gridH,
                        gridW: encoded.gridW,
                        maxTokens: replyBudget,
                        temperature: temperature,
                        onToken: tokenCallback
                    )
                } catch {
                    stats = TurnStats(rc: -1, errorName: error.localizedDescription)
                }
            } else {
                if pageTurn {
                    Qwen4Engine.plainSystemPrompt = true
                    do { try eng.reset() } catch { EventLog.add("page: no clean start, \(error.localizedDescription)") }
                    Qwen4Engine.plainSystemPrompt = false
                }
                stats = eng.generate(prompt: text, maxTokens: replyBudget, temperature: temperature, onToken: tokenCallback)
            }
            // While the answer is still being read out: what the next turn starts with, whatever is said.
            if !isAutochat || Self.voiceTest, !pageTurn { self.primeLater(eng) }
            DispatchQueue.main.async {
                let stopped = flag.isStopped && !guardCut && !loopCut   // the app's own cuts are not the user's Stop
                if loopCut {
                    EventLog.add("reply repeated itself: cut after \(stats.generatedTokens) tokens")
                    rawReply = LoopGuard.trimmed(rawReply)
                }
                if mayThink {
                    rawReply = Thoughts.answer(rawReply, finished: true)
                    if !rawReply.isEmpty, !guarded, index < self.messages.count {
                        self.messages[index].text = toolsOn ? AgentToolsCore.visible(rawReply) : rawReply
                    }
                }
                self.stopFlag = nil
                EventLog.add("turn end, rc \(stats.rc) \(stats.errorName), prefill \(stats.promptTokens) tok" + String(format: " %.2f s, decode ", stats.prefillSeconds) + "\(stats.generatedTokens) tok" + String(format: " %.1f tok/s, stopped ", stats.decodeTokPerSec) + "\(stopped)")

                var followUpPrompt: String? = nil
                var modelFeedback: [String] = []
                var needsAnswer = false
                var webCalls: [AgentToolsCore.Call] = []
                var faceToFaceCalls: [AgentToolsCore.Call] = []
                if stats.rc == 0 { self.notesGiven.formUnion(notesIDs) }
                // Any engine error except a full context leaves the engine unusable (every later turn fails with
                // Qwen4EngineFailed), so it is loaded again after this turn; the chat stays on screen.
                let restartEngine = stats.rc != 0 && stats.errorName != "ContextFull" && !isAutochat
                if restartEngine && recapGiven == nil {
                    // The reload starts the model empty: it is given this chat (before the failed question) again.
                    self.pendingRecap = ChatArchive.recap(Array(self.archivedMessages.prefix(max(0, index - 1))))
                }
                if stats.rc != 0, let given = recapGiven {
                    // The model did not take the chat in: give it back with the next message, half as long when the
                    // context was full (the earlier turns, before this question).
                    let before = Array(self.archivedMessages.prefix(max(0, index - 1)))
                    self.pendingRecap = stats.errorName == "ContextFull"
                        ? ChatArchive.recap(before, maxTokens: ChatArchive.tokens(given) / 2) : given
                }

                var roomReply: String? = nil
                if room != nil {
                    // A room turn: the words only. Tool calls are dropped, so nothing said in the room runs a tool;
                    // face to face, the reading tools and the notes run (faceToFaceTools) and the answer comes after.
                    let parsedRoom = toolsOn ? AgentToolsCore.parse(rawReply) : nil
                    let words = parsedRoom?.text ?? rawReply
                    if faceToFace, !repairing, depth < 2, stats.rc == 0, !stopped {
                        faceToFaceCalls = (parsedRoom?.calls ?? []).filter { call in
                            Self.faceToFaceTools.contains(call.name)
                                // The notes and the place are a person's to ask for, never another phone's.
                                && (["market_quote", "web_search", "phone_status"].contains(call.name)
                                    || (call.name == "where_am_i" && faceLine.map(FaceToFacePrompt.asks) == true)
                                    || faceLine?.hasPrefix("[Face to face] person:") == true)
                                && (self.webSearchOn || !["market_quote", "web_search"].contains(call.name))
                                && (call.name != "where_am_i" || self.environmentReading != nil)
                                && (call.name != "phone_status" || self.phoneStatusReading != nil)
                        }
                    }
                    var trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
                    #if SENSORS_ENABLED
                    if faceToFace { trimmed = FaceToFacePrompt.wholeSentences(trimmed) }
                    #endif
                    if index < self.messages.count {
                        if trimmed.isEmpty && stats.rc == 0 { self.messages.remove(at: index) } else { self.messages[index].text = trimmed }
                    }
                    if stats.rc == 0 && !stopped && !trimmed.isEmpty && faceToFaceCalls.isEmpty { roomReply = trimmed }
                } else if stats.rc == 0 && !stopped && toolsOn {
                    let parsed = AgentToolsCore.parse(rawReply)
                    if index < self.messages.count {
                        if (parsed.text.isEmpty && !parsed.calls.isEmpty) || (guarded && parsed.calls.isEmpty) {
                            self.messages.remove(at: index)
                        } else {
                            self.messages[index].text = parsed.text
                        }
                    }
                    if depth == 0 { self.chainCalls = [] }
                    if !parsed.calls.isEmpty {
                        // Names only, never what they were called with.
                        EventLog.add("tool calls at depth \(depth): " + parsed.calls.map(\.name).joined(separator: ", "))
                    }
                    var repeated = false
                    if !parsed.calls.isEmpty {
                        for call in parsed.calls {
                            let key = call.name + "|" + call.args.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
                            if depth > 0 && self.chainCalls.contains(key) { repeated = true; continue }
                            self.chainCalls.append(key)
                            // Web search goes over the network: it runs after this turn's bookkeeping, below.
                            if (call.name == "web_search" || call.name == "market_quote"
                                || (room == nil && !faceToFace && SlackCore.handles(call.name) && call.name != "slack_send")
                                || GoogleScopes.toolNames.contains(call.name)
                                || call.name == "outlook_search" || call.name == "outlook_read" || call.name == "outlook_calendar"
                                || (AgentToolsCore.placeToolNames.contains(call.name) && self.onPlaceTool != nil)) && depth < 2 {
                                webCalls.append(call); continue
                            }
                            // slack_send goes nowhere from here: it puts the message on a card, and Slack gets it only
                            // when the user taps Send there. Private chat only.
                            let outcome: AgentToolsCore.ToolOutcome
                            if call.name == "change_setting" {
                                outcome = self.changeSetting(call)
                            } else if call.name == "slack_send" {
                                if room == nil && !faceToFace && self.slackOn {
                                    var sendCall = call
                                    if let named = SlackCore.channelNamed(in: self.askedPrompt),
                                       named != SlackCore.channel(call.arg("channel")) {
                                        var updated = call.args
                                        updated["channel"] = named
                                        sendCall = AgentToolsCore.Call(name: "slack_send", args: updated)
                                        EventLog.add("slack_send: the model picked another channel than the one the user named: the user's is used")
                                    }
                                    outcome = self.agentRunner.slackSend(sendCall)
                                } else {
                                    outcome = .refused(SlackCore.Failure.disabled.rawValue)
                                }
                            } else if PendantHIDCore.handles(call.name) {
                                outcome = (room == nil && !faceToFace && PendantHIDBridge.isAvailable)
                                    ? self.agentRunner.pendantControl(call)
                                    : .refused("Pendant is not connected in this chat.")
                            } else {
                                outcome = self.agentRunner.execute(call)
                            }
                            self.messages.append(ChatMessage(role: .note, text: outcome.shown))
                            modelFeedback.append("[\(call.name)] \(outcome.forModel)")
                            if outcome.needsAnswer { needsAnswer = true }
                        }
                        if needsAnswer && depth < 2 {
                            followUpPrompt = "[Tool result]\n" + modelFeedback.joined(separator: "\n")
                        }
                        if repeated && modelFeedback.isEmpty && webCalls.isEmpty && depth < 2 {
                            EventLog.add("tool call repeated after its result: told the model to answer")
                            followUpPrompt = AgentToolsCore.answerNow
                        }
                    } else if guarded {
                        if depth == 0, self.askedTool == "slack_send", room == nil, !faceToFace, self.slackOn,
                           let args = SlackCore.directArgs(from: shownText ?? question) {
                            EventLog.add("the request needs slack_send, the reply had none and the words name it: the app made the card")
                            let outcome = self.agentRunner.slackSend(AgentToolsCore.Call(name: "slack_send", args: args))
                            self.messages.append(ChatMessage(role: .note, text: outcome.shown))
                        } else if depth == 0 {
                            EventLog.add("the request needs a tool and the reply had none (\(guardCut ? "cut" : "ended")): told the model to call it")
                            followUpPrompt = AgentToolsCore.serviceNudge(tool: self.askedTool)
                        } else {
                            // A calendar request the model would not write as a call: the app makes the card from
                            // the chat's last answer that names a day and a time; the user confirms or cancels it.
                            if self.askedTool == "add_event",
                               let source = self.messages.last(where: { $0.role == .assistant && MailDates.eventArgs(from: $0.text, now: Date()) != nil }),
                               let args = MailDates.eventArgs(from: source.text, now: Date()) {
                                EventLog.add("the request needs add_event and the model wrote none twice: the app made the card from the chat")
                                let outcome = self.agentRunner.execute(AgentToolsCore.Call(name: "add_event", args: args))
                                self.messages.append(ChatMessage(role: .note, text: outcome.shown))
                            } else {
                                EventLog.add("the request needs a tool and the second reply had none: said so")
                                let sorry = "I could not do that this time. Please ask again."
                                self.messages.append(ChatMessage(role: .note, text: "⚠️ " + sorry))
                                self.onToolNote?(sorry)
                            }
                        }
                    } else if let shape = AgentToolsCore.callShape(rawReply) {
                        EventLog.add("reply shown as text though it looked like a tool call: " + shape)
                        if depth < 2 && AgentToolsCore.claimsAction(parsed.text) { followUpPrompt = AgentToolsCore.nudge }
                    } else if depth < 2 && !appRan && AgentToolsCore.claimsAction(parsed.text) {
                        followUpPrompt = AgentToolsCore.nudge
                    } else if depth < 2, !appRan, self.chainCalls.isEmpty, self.gmailOn || self.calendarOn || self.driveOn || self.slackOn,
                              AgentToolsCore.claimsLookup(parsed.text) {
                        // It said what a search gave, and no search ran since the user's message.
                        EventLog.add("reply claimed a search result with no tool call: told the model to search")
                        self.messages.append(ChatMessage(role: .note, text: "⚠️ No search ran for that answer. Searching now…"))
                        followUpPrompt = AgentToolsCore.lookupNudge
                    }
                }

                if canvasTurn, stats.rc == 0, index < self.messages.count,
                   let page = CanvasCore.html(in: self.messages[index].text) {
                    self.onAssistantPiece?("\n" + Self.pageReadyLine)
                    if CanvasCore.isCutOff(self.messages[index].text) {
                        self.messages.append(ChatMessage(role: .note, text: "The page was cut off at the reply limit, "
                            + "so it may not run. Ask for a simpler version."))
                    }
                    self.canvasPage = CanvasPage(html: page, prompt: self.pagePrompt(before: index))
                } else if canvasTurn, stats.rc == 0, index < self.messages.count {
                    // No page: a 3D scene opens in Canvas in 3D; one that cannot be read says so.
                    let reply = self.messages[index].text
                    if let scene = HologramCore.scene(in: reply) {
                        self.onAssistantPiece?("\n" + Self.sceneReadyLine)
                        self.canvasPage = CanvasPage(html: "", prompt: self.pagePrompt(before: index), threeD: .scene(scene))
                    } else if HologramCore.triedScene(reply) {
                        self.messages.append(ChatMessage(role: .note, text: "The 3D scene could not be read, so it was not "
                            + "shown. Ask again, perhaps for fewer shapes."))
                    }
                }
                // A stopped answer says so: a turn that ends after a word or two must not look like a hang.
                if stopped, stats.rc == 0 { self.messages.append(ChatMessage(role: .note, text: "Stopped.")) }
                if stats.rc != 0 {
                    if index < self.messages.count, self.messages[index].text.isEmpty {
                        self.messages.remove(at: index)
                    }
                    if restartEngine {
                        let retry = (hiddenUserTurn || image != nil) ? nil : (shownText == nil ? question : nil)
                        self.messages.append(ChatMessage(
                            role: .note,
                            text: "error: \(stats.errorName). The model restarts by itself and is given the earlier messages of this chat again with your next one.",
                            retryPrompt: retry))
                    } else if stats.errorName == "ContextFull", !contextRetry, !hiddenUserTurn, depth == 0,
                              shownText == nil || appRan, image == nil, index >= 1 {
                        // Full: keep the newest part of the chat and ask the same question again, once. After the
                        // app's own search the question is already on screen and the result goes along again.
                        if shownText == nil { self.messages.remove(at: index - 1) }
                        self.keepNewestContext(eng)
                        self.appRanTool = appRan
                        self.runTurn(prompt: question, shownText: shownText, hiddenUserTurn: false, depth: 0, contextRetry: true)
                        return
                    } else if stats.errorName == "ContextFull", !contextRetry, hiddenUserTurn, depth > 0, image == nil,
                              room == nil, !faceToFace, question.hasPrefix("[Tool result]") {
                        // Private chat only: the retry below does not carry a room or face-to-face turn's mode.
                        // A tool's result that no longer fits a long chat (Gmail on the Duo, 20 Dec 2026): keep the
                        // newest part of the chat (the question is in its recap) and hand the model the result again, once.
                        EventLog.add("tool result did not fit: chat trimmed, result sent again")
                        self.keepNewestContext(eng)
                        self.runTurn(prompt: question, hiddenUserTurn: true, depth: depth, contextRetry: true)
                        return
                    } else {
                        let why = stats.errorName == "ContextFull"
                            ? "This question does not fit in the model's memory (\(Self.contextTokens) tokens), even with "
                              + "the earlier chat left out: shorten it, or start a new chat."
                            : "error: \(stats.errorName)"
                        self.messages.append(ChatMessage(role: .note, text: why))
                    }
                }
                if stats.rc == 0 { self.contextUsed = stats.contextTokens }
                self.lastDecodeTokPerSec = stats.rc == 0 && stats.generatedTokens > 0 ? stats.decodeTokPerSec : nil
                self.status = String(
                    format: "prefill %d tok %.1f tok/s · decode %d tok %.1f tok/s · ctx %d · peak %@",
                    stats.promptTokens, stats.prefillTokPerSec,
                    stats.generatedTokens, stats.decodeTokPerSec,
                    stats.contextTokens, EngineMemory.formatGiB(stats.peakFootprintBytes)
                ) + (stopped ? " · stopped" : "") + (self.engineNote.hasPrefix("4-bit") ? " · 4-bit experts (no 2-bit file)" : "")

                #if SENSORS_ENABLED
                // Face-to-face speech is queued only after the full reply. Replace a repeated answer
                // before it is saved or spoken. A repair never runs a tool or retries itself.
                if faceToFace, let line = faceLine, let answer = roomReply, let room, index < self.messages.count {
                    let recent = self.messages[..<index].reversed().filter { $0.role == .assistant && $0.text != FaceToFacePrompt.clarification }.prefix(6).map(\.text)
                    // The same readings give the same answer; asked again for another one, it only takes twice as long.
                    if !EnvironmentQuestion.matches(line), FaceToFacePrompt.repeated(answer, recent: recent, request: line) {
                        let correction = FaceToFacePrompt.repair(line)
                        if !repairing, self.contextUsed + ChatArchive.tokens(correction) + replyBudget + 64 <= Self.contextTokens {
                            EventLog.add("face to face: duplicate answer, retrying once")
                            self.messages.remove(at: index)
                            self.runTurn(prompt: correction, hiddenUserTurn: true, depth: depth + 1,
                                         room: room, faceToFace: true, faceLine: line, repairing: true)
                            return
                        }
                        EventLog.add("face to face: duplicate answer suppressed")
                        if line.hasPrefix("[Face to face] person:") {
                            self.messages[index].text = FaceToFacePrompt.clarification
                            roomReply = FaceToFacePrompt.clarification
                        } else {
                            self.messages.remove(at: index)
                            roomReply = nil
                        }
                    }
                }
                #endif
                if !webCalls.isEmpty {
                    let slackRequest = self.slackTurn
                    let usesSlack = webCalls.contains(where: { SlackCore.handles($0.name) })
                    self.status = usesSlack ? "Reading Slack…" : "searching the web..."
                    Task { @MainActor in
                        var feedback = modelFeedback
                        for call in webCalls {
                            let outcome: AgentToolsCore.ToolOutcome
                            if call.name == "where_am_i", let reading = self.environmentReading {
                                outcome = AgentToolsCore.ToolOutcome(forModel: await reading(), shown: "📍 Sensors read", needsAnswer: true)
                            } else if AgentToolsCore.placeToolNames.contains(call.name), let place = self.onPlaceTool {
                                outcome = await place(call)
                            } else if call.name == "market_quote" {
                                outcome = await self.agentRunner.marketQuote(call)
                            } else if SlackCore.handles(call.name) {
                                guard self.slackTurn == slackRequest, room == nil, !faceToFace else { return }
                                outcome = await SlackConnection.shared.run(call)
                                guard self.slackTurn == slackRequest else { return }
                            } else if GoogleScopes.toolNames.contains(call.name) {
                                outcome = await self.agentRunner.google(call)
                            } else if call.name == "outlook_search" {
                                outcome = await self.agentRunner.outlookSearch(call)
                            } else if call.name == "outlook_read" {
                                outcome = await self.agentRunner.outlookRead(call)
                            } else if call.name == "outlook_calendar" {
                                outcome = await self.agentRunner.outlookCalendar(call)
                            } else {
                                outcome = await self.agentRunner.webSearch(call)
                            }
                            if usesSlack && self.slackTurn != slackRequest { return }
                            self.messages.append(ChatMessage(role: .note, text: outcome.shown))
                            feedback.append("[\(call.name)] \(outcome.forModel)")
                        }
                        self.runTurn(prompt: "[Tool result]\n" + feedback.joined(separator: "\n"),
                                     hiddenUserTurn: true, depth: depth + 1)
                    }
                    return
                }
                if !faceToFaceCalls.isEmpty, let room {
                    Task { @MainActor in
                        var feedback: [String] = []
                        for call in faceToFaceCalls {
                            let outcome: AgentToolsCore.ToolOutcome
                            switch call.name {
                            case "where_am_i":
                                outcome = AgentToolsCore.ToolOutcome(forModel: await self.environmentReading?() ?? "No sensors here.",
                                                                     shown: "📍 Sensors read", needsAnswer: true)
                            case "phone_status":
                                outcome = AgentToolsCore.ToolOutcome(forModel: await self.phoneStatusReading?() ?? "No phone status available.",
                                                                     shown: "🔋 Phone status read", needsAnswer: true)
                            case "market_quote": outcome = await self.agentRunner.marketQuote(call)
                            case "web_search": outcome = await self.agentRunner.webSearch(call)
                            case "gmail_search": outcome = await self.agentRunner.gmailSearch(call)
                            case "gmail_read": outcome = await self.agentRunner.gmailRead(call)
                            default: outcome = self.agentRunner.execute(call)
                            }
                            EventLog.add("face to face: tool \(call.name)")
                            self.messages.append(ChatMessage(role: .note, text: outcome.shown))
                            feedback.append("[\(call.name)] \(outcome.forModel)")
                        }
                        self.runTurn(prompt: "[Tool result]\n" + feedback.joined(separator: "\n")
                                        + "\n[Now say your answer out loud in 1 to 3 short spoken sentences.]",
                                     hiddenUserTurn: true, depth: depth + 1, room: room, faceToFace: true, faceLine: faceLine)
                    }
                    return
                }
                if let nextPrompt = followUpPrompt {
                    self.runTurn(prompt: nextPrompt, hiddenUserTurn: true, depth: depth + 1)
                    return
                }

                self.phase = .ready
                self.onAssistantDone?()
                room?(roomReply)
                if restartEngine {
                    EventLog.add("engine error \(stats.errorName): loading the model again")
                    self.reload()
                    return
                }
                if isAutochat {
                    print("TF reply: " + (index < self.messages.count ? self.messages[index].text : ""))
                    print("TF rc \(stats.rc)\(stats.rc != 0 ? " " + stats.errorName : "") " + self.status + " · thermal \(ProcessInfo.processInfo.thermalState.rawValue)")
                    print("TF after turn: footprint \(EngineMemory.formatGiB(stats.currentFootprintBytes)), available \(EngineMemory.formatGiB(EngineMemory.availableBytes()))")
                    if Self.canvasTest, stats.rc == 0, let page = self.canvasPage {
                        print("TF canvas page \(self.canvasTestRound):\n" + page.html + "\nTF canvas page end")
                        self.awaitCanvasVerdict()
                        return
                    }
                    // Headless two-question run (TF_AUTOCHAT_NEXT): the second question goes into the same chat, so it
                    // is read as a short follow-up on top of the kept context, the case a single question never reaches.
                    if !self.autochatNextSent, let next = ProcessInfo.processInfo.environment["TF_AUTOCHAT_NEXT"],
                       !next.isEmpty {
                        self.autochatNextSent = true
                        // TF_VOICE_BARGE: the next question interrupts the answer that is still being spoken.
                        self.afterVoice(ProcessInfo.processInfo.environment["TF_VOICE_BARGE"] != nil) {
                            print("TF next turn")
                            self.send(next)
                        }
                        return
                    }
                    // Headless model switch (TF_AUTOCHAT_SWITCH="qwen4,inkling2-exl3"): after each reply the next
                    // model in the list is chosen as the menu would, inside this running app, and asked the same question;
                    // "TF before load" then shows what the previous engine left in memory.
                    if let next = self.autochatSwitches.first {
                        self.autochatSwitches.removeFirst()
                        print("TF switch to \(next.rawValue)")
                        self.switchModel(to: next)
                        return
                    }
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
        if appSearching {
            appSearching = false
            appSearchID += 1
            phase = .ready
            status = ""
            turnStartAnnounced = false
            EventLog.add("stop tapped while the app searched Gmail")
            return true
        }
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

    /// The first-run answers changed: an empty chat starts the model again now so its system message carries them;
    /// a chat in progress gets them at the model's next start (new chat, reload).
    func personalChanged() {
        guard phase == .ready, engine != nil, messages.isEmpty else { return }
        newChatEngineReset()
    }

    func cancelIdleReprime() {
        reprimeTask?.cancel()
        reprimeTask = nil
    }

    func newChat() {
        guard phase == .ready, engine != nil else { return }
        reprimeTask?.cancel()
        reprimeTask = nil
        startFreshChat()
        newChatEngineReset()
    }

    private func newChatEngineReset() {
        guard let eng = engine else { return }
        cancelIdleReprime()
        contextUsed = 0
        queue.async {
            do {
                try eng.reset()
                // Prime in this same block: queued separately, it ran after a message sent right after New chat.
                self.primeNow(eng)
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

        let manifest = ActiveManifests.manifest(family)
        queue.async {
            old?.close()
            // Fitted to free memory only now that the old engine is closed.
            let config = EngineConfig(modelDir: dir, contextTokens: Self.contextTokens,
                                      cacheMB: EngineMemory.effectiveCacheMB(for: family, requestedMB: wanted))
            EngineMemory.willLoad(family, cacheMB: config.cacheMB)
            let checker = EngineFactory.make(family)
            let result: GreedyCheckResult
            if let manifest, case .changed(let path) = InstalledModel.check(manifest: manifest, dir: dir) {
                result = GreedyCheckResult(lines: [EngineError.modelChanged(path).localizedDescription], matched: false)
            } else {
                result = checker.greedyCheck(config: config)
            }
            print(result.lines.joined(separator: "\n"))
            DispatchQueue.main.async {
                self.checkLines = result.lines
                self.checkMatched = result.matched
                self.checking = false
                self.startFreshChat()
                self.phase = .idle
                self.load()
            }
        }
    }
}

// MARK: Local API

extension ChatSession {
    enum APIRefusal: Error { case busy, notReady }

    /// One local-API request as one turn on a fresh model context (the engine keeps one chat's history, and a caller's
    /// conversation is not the one on screen). The chat on screen stays as it is and is given back to the model, as with
    /// a long chat, with the next chat message. `onPiece` returns true to stop (the caller went away); Stop in the app
    /// also stops it. `done` runs on the engine queue.
    func serveAPI(prompt: String, systemPrompt: String? = nil, fallbackPrompt: String? = nil,
                  maxTokens: Int, temperature: Float,
                  onPiece: @escaping (String) -> Bool,
                  done: @escaping (TurnStats, Bool) -> Void) -> APIRefusal? {
        guard let eng = engine, phase == .ready else { return phase == .generating ? .busy : .notReady }
        reprimeTask?.cancel()
        reprimeTask = nil
        servingLocalAPI = true
        phase = .generating
        let shownBefore = status
        status = "answering a local API request..."
        let flag = StopFlag()
        stopFlag = flag
        let useSystemPrompt = eng.supportsSystemPrompt
        let effectivePrompt = useSystemPrompt ? prompt : (fallbackPrompt ?? prompt)
        EventLog.add("local API request, \(effectivePrompt.count) chars, max \(maxTokens) tok")
        queue.async {
            var stats: TurnStats
            do {
                if useSystemPrompt {
                    Qwen4Engine.plainSystemPrompt = true   // no phone tools for a caller on the network
                    Qwen4Engine.apiSystemPrompt = systemPrompt
                    try eng.reset()
                    let primeStats = eng.prime()
                    Qwen4Engine.apiSystemPrompt = nil
                    Qwen4Engine.plainSystemPrompt = false
                    stats = eng.generate(prompt: effectivePrompt, maxTokens: maxTokens, temperature: temperature) { piece in
                        onPiece(piece) || flag.isStopped
                    }
                    if primeStats.rc == 0 && primeStats.contextTokens > 0 {
                        stats = TurnStats(
                            rc: stats.rc, loadSeconds: stats.loadSeconds,
                            prefillSeconds: primeStats.prefillSeconds + stats.prefillSeconds,
                            decodeSeconds: stats.decodeSeconds,
                            prefillTokPerSec: stats.prefillTokPerSec, decodeTokPerSec: stats.decodeTokPerSec,
                            promptTokens: primeStats.contextTokens + stats.promptTokens,
                            generatedTokens: stats.generatedTokens, contextTokens: stats.contextTokens,
                            peakFootprintBytes: stats.peakFootprintBytes,
                            currentFootprintBytes: stats.currentFootprintBytes, errorName: stats.errorName
                        )
                    }
                } else {
                    try eng.reset()
                    stats = eng.generate(prompt: effectivePrompt, maxTokens: maxTokens, temperature: temperature) { piece in
                        onPiece(piece) || flag.isStopped
                    }
                }
            } catch {
                Qwen4Engine.apiSystemPrompt = nil
                Qwen4Engine.plainSystemPrompt = false
                stats = TurnStats(rc: -1, errorName: error.localizedDescription)
            }
            // Reset without re-priming phone tools so the cached API prefix snapshot stays warm for the next request.
            let resetOK = (try? eng.reset()) != nil
            let result = stats
            let endedCleanly = (result.rc == 0 && !flag.isStopped)
            DispatchQueue.main.async {
                if !self.messages.isEmpty { self.pendingRecap = ChatArchive.recap(self.archivedMessages, maxTokens: 900) }
                self.contextUsed = 0
                self.stopFlag = nil
                self.servingLocalAPI = false
                self.phase = resetOK ? .ready : .failed("The engine did not restart after a local API request.")
                self.status = shownBefore
                EventLog.add("local API reply, rc \(result.rc) \(result.errorName), \(result.generatedTokens) tok"
                    + String(format: " %.1f tok/s", result.decodeTokPerSec))
                if resetOK && useSystemPrompt {
                    self.reprimeTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(60))
                        guard !Task.isCancelled, let self, self.phase == .ready, let eng = self.engine else { return }
                        self.queue.async { if (try? eng.reset()) != nil { self.primeNow(eng) } }
                    }
                }
            }
            done(result, endedCleanly)
        }
        return nil
    }
}

// MARK: Canvas

struct CanvasPage: Identifiable {
    let id = UUID()
    let html: String
    /// The question that started the page (Share names the file after it); empty when not known.
    var prompt: String = ""
    /// 3D content instead of a page (a scene the model wrote, a sample or an opened file): Canvas shows it in 3D.
    var threeD: Canvas3D? = nil
}

extension ChatSession {
    /// The question behind the reply at `index`: the nearest user message before it that asked for a page, past remix
    /// chips and Fix it messages (the nearest user message when every one is such a follow-up).
    func pagePrompt(before index: Int) -> String {
        let asked = messages.prefix(max(0, min(index, messages.count))).reversed().filter { $0.role == .user }
        return (asked.first { !CanvasCore.isFollowUp($0.text) } ?? asked.first)?.text ?? ""
    }

    /// The model's `change_setting` tool: Canvas and sampling here, the voice ones in VoiceChat.
    private func changeSetting(_ call: AgentToolsCore.Call) -> AgentToolsCore.ToolOutcome {
        switch AgentToolsCore.validate(call) {
        case .failure(let error):
            return .refused(error.message)
        case .success(.changeSetting(let name, let value)):
            EventLog.add("change_setting \(name) = \(value)")
            let on = AgentToolsCore.onOff(value) ?? false
            switch name {
            case "canvas":
                setCanvasMode(on)
                return AgentToolsCore.ToolOutcome(forModel: "Canvas is \(on ? "on" : "off") now.",
                                                  shown: "⚙️ Canvas \(on ? "on" : "off")", needsAnswer: false)
            case "sampling":
                sampling = on
                return AgentToolsCore.ToolOutcome(forModel: "Sampling is \(on ? "on" : "off") now.",
                                                  shown: "⚙️ Sampling \(on ? "on" : "off")", needsAnswer: false)
            default:
                return onVoiceSetting?(name, value) ?? .refused("voice settings are not ready")
            }
        case .success:
            return .refused("not a setting")
        }
    }

    func setCanvasMode(_ on: Bool) {
        canvasMode = on
        // Off also closes an open page or 3D scene (20 Dec 2026: "turn canvas off does not work, cannot get
        // rid of cat animation": half folded, the 3D scene covers the window and only this button was in reach).
        if !on, canvasPage != nil {
            canvasPage = nil
            EventLog.add("canvas: open page closed")
        }
        UserDefaults.standard.set(on, forKey: Self.canvasKey)
        EventLog.add("canvas \(on ? "on" : "off")")
    }
}
