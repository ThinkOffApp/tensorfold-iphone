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
    /// With it: whether that message asked for a page (a starter, a remix, Fix it); nil follows the Canvas setting.
    var retryCanvas: Bool? = nil
}

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isStopped: Bool {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
    /// The engine works on this turn (false while it waits its turn on the queue).
    var begun: Bool {
        get { lock.lock(); defer { lock.unlock() }; return started }
        set { lock.lock(); started = newValue; lock.unlock() }
    }
    private var started = false
    /// Stopped because the app left the screen (main thread only).
    var leftApp = false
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
    /// Active engine context window (opt-in 16K on 10+ GiB RAM devices for Qwen4).
    @Published private(set) var activeContextTokens = ChatSession.contextTokens
    /// True when Local API callers cannot bring tools of their own (see `Qwen4Engine.resetReadsSystemMessage`).
    var callerToolsBlocked: Bool { engine?.callerToolsBlocked ?? false }
    /// Qwen4 fast mode (4-bit always-loaded weights, a larger cache; faster and less exact). See `FastMode`.
    @Published var fastMode = FastMode.isOn
    /// Opt-in 16K Qwen4 context on 10+ GiB RAM devices (default off -> 4096). See `ExtendedContext`.
    @Published var extendedContext = ExtendedContext.isOn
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
    /// Private mail, events, files or messages were read for this answer: no web search runs after them.
    private var turnReadPrivate = false
    /// The app's own Gmail search is running (no model turn yet); Stop ends it.
    private var appSearching = false
    private var appSearchID = 0
    /// The model's own online tools are running (its turn is over, the next has not begun); Stop ends the wait and drops
    /// what they bring. `room`: who waits for the answer of a face-to-face turn.
    private struct ToolsRun {
        let id = UUID()
        var room: ((String?) -> Void)? = nil
    }
    private var toolsRun: ToolsRun?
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
    /// The user has a search key of their own: the only web search that rooms, Group mode and other phones can lead to.
    @Published var webSearchOn = WebSearchKey.isSet
    /// The private chat here can search the web: with that key, or with the built-in search (BuiltInSearch).
    var canSearch: Bool { webSearchOn || BuiltInSearchStore.isOn }
    @Published var slackOn = SlackVault.read() != nil
    @Published var pendantOn = PendantHIDBridge.isTold
    private var slackTurn = UUID()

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
    /// The next Group mode line is the first of such a fresh talk: no clean start gives it the saved chat either.
    private var freshTalk = false
    /// Tool outcomes the user saw after the last turn, given to the model in front of the next question.
    private var pendingStatus: [String] = []
    /// Room talk: room lines (`[Room] author: text`) the model has not been given yet. They go in front of the next
    /// turn, a room reply or a typed question, newest `RoomPrompt.pendingCap` only.
    private(set) var pendingRoomLines: [String] = []
    /// The same lines for the model's next answer in the room: the room and the private chat each get them once.
    private var linesForRoom: [String] = []
    /// The room whose talk is in the model's memory; nil: the private chat. The two never share it. A room turn read
    /// the whole private chat before, and its answer is posted for everyone (review, 23 Dec 2026).
    private var contextRoom: String?
    @Published var status = ""
    /// True while answering a network Local API request so the UI keeps its layout steady instead of flashing.
    @Published private(set) var servingLocalAPI = false
    private var reprimeTask: Task<Void, Never>?
    /// The last reply's measured decode speed (tokens a second), for the stats line's plain-words part; nil until a
    /// reply has been written since the model loaded.
    @Published private(set) var lastDecodeTokPerSec: Double?
    /// The last load's note for the stats line (fast mode's expert source; empty in exact mode).
    private var engineNote = ""
    /// The load that the last run did not outlive (LoadGuard), until the first load of this run has looked at it.
    private var closedLoad = LoadGuard.takeLast(build: ChatSession.build, in: .standard)
    private static let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    private var loadCount = 0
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
    private var stopFlag: StopFlag? {
        didSet { if stopFlag == nil { endLeaveTask() } }
    }
    /// The app is in the background. iOS refuses it the graphics chip there, and the engine is unusable after an error,
    /// so an answer being written is stopped and other engine work waits until the app is in front again.
    private nonisolated(unsafe) var away = false
    /// Engines about to close for the voice remote: what is queued for them does not wait for the app to be in front.
    private nonisolated let closing = ModelRest.Closing()
    private var leaveTask = UIBackgroundTaskIdentifier.invalid
    private var turnStartedAt = Date.distantPast

    /// Streaming hooks (used by VoiceChat). Called on the main actor.
    var onAssistantPiece: ((String) -> Void)?
    /// The answer was cut because it repeated itself: so many Unicode scalars at the end of what was handed over are gone.
    var onAssistantTakenBack: ((Int) -> Void)?
    /// Runs a location tool (where_am_i, save_place, find_place, remind_at_place); set by the sensors build only.
    var onPlaceTool: ((AgentToolsCore.Call) async -> AgentToolsCore.ToolOutcome)?
    /// Changes a voice setting ("voice" or "speak") for the model's `change_setting` tool; set by VoiceChat.
    var onVoiceSetting: ((_ name: String, _ value: String) -> AgentToolsCore.ToolOutcome)?
    /// Called when a turn starts generating (not for headless benchmark turns).
    var onTurnStart: (() -> Void)?
    /// This turn's answer is not read aloud and the microphone stays closed.
    var onQuietTurn: (() -> Void)?
    /// Headless voice test (launch environment TF_VOICE_TEST): true while an answer is still being spoken.
    var voiceBusy: (() -> Bool)?
    /// Lets the Caramel voice go and then calls back, when the next chat model needs its memory.
    var releaseVoice: ((@escaping @MainActor () -> Void) -> Void)?
    static let voiceTest = ProcessInfo.processInfo.environment["TF_VOICE_TEST"] != nil
    var onAssistantDone: (() -> Void)?
    var onLocalAPIReady: (() -> Void)?
    var onLocalAPIStopped: (() -> Void)?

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
                  detected.contains(family) || (detected.isEmpty && ModelFamily.offered.contains(family)) {
            // With no model on the phone yet, the one the user chose: it may be on its way.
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
            guard let self else { return }
            self.pendantOn = on
            guard self.agentToolsEnabled else { return }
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
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.leftApp() }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.away = false
                #if VOICE_REMOTE
                self?.backInFront()
                #endif
            }
        }
        self.agentRunner.onCallWords = { [weak self] e, words in self?.writeCallWords(e, words) }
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

    // MARK: Leaving the app

    /// Stops the answer being written. A short background task lets it end and be saved before iOS suspends the app.
    private func leftApp() {
        away = true
        LoadGuard.end(in: .standard)   // iOS may close an app in the background; that says nothing about the cache
        #if VOICE_REMOTE
        restModelBehindOtherApps()
        #endif
        guard let flag = stopFlag, flag.begun, !flag.isStopped else { return }
        EventLog.add("left the app during an answer: stopped")
        flag.leftApp = true
        flag.isStopped = true
        endLeaveTask()
        leaveTask = UIApplication.shared.beginBackgroundTask(withName: "end-of-answer") { [weak self] in
            MainActor.assumeIsolated { self?.endLeaveTask() }
        }
    }

    /// The app was closed soon after this model loaded: the next smaller cache, before it loads again.
    private func useSmallerCacheAfterCrash(_ family: ModelFamily) {
        guard let last = closedLoad else { return }
        closedLoad = nil
        guard last.family == family.rawValue,
              let mb = LoadGuard.smaller(than: min(last.cacheMB, EngineMemory.wantedCacheMB(for: family)), choices: family.cacheChoicesMB) else { return }
        UserDefaults.standard.set(mb, forKey: family.cacheDefaultsKey)
        EventLog.add("the last run ended soon after loading with a \(last.cacheMB) MB cache: now \(mb) MB")
        messages.append(ChatMessage(role: .note, text: "The app closed soon after \(family.shortName) had loaded, perhaps because "
            + "memory ran low. Its cache is now smaller, \(EngineMemory.formatMB(mb)). You can change it in Settings > Expert cache."))
    }

    /// The app has run on for a while after the load, and no answer is being written: this cache size works.
    private func endLoadGuardWhenCalm(load: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + LoadGuard.calmSeconds) { [weak self] in
            guard let self, load == self.loadCount, !self.away else { return }
            if self.phase == .generating { return self.endLoadGuardWhenCalm(load: load) }
            LoadGuard.end(in: .standard)
        }
    }

    private func endLeaveTask() {
        guard leaveTask != .invalid else { return }
        let task = leaveTask
        leaveTask = .invalid
        // After the end of the turn, which runs on the main thread now.
        DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(task) }
    }

    /// Before the engine works, on its queue. False: this engine closes next and has nothing more to do.
    @discardableResult
    private nonisolated func waitUntilBack(_ eng: TensorFoldEngine? = nil) -> Bool {
        while away {
            if let eng, closing.contains(eng) { return false }
            usleep(50_000)
        }
        return eng.map { !closing.contains($0) } ?? true
    }

    #if VOICE_REMOTE
    // MARK: The voice remote behind other apps

    /// The voice remote listens on behind other apps and does not need the chat model there. With its 7 GB in memory the
    /// app was gone a minute later, when Chrome was opened (iPhone with 12 GB, 27 Dec 2026; no report names the cause).
    /// See ModelRest.
    private var modelRest = ModelRest.Turnstile()
    private var restWatch: Task<Void, Never>?
    /// Who else needs the model while the app is behind (the Local API, Group mode); set by the main view.
    var othersNeedModel: (() -> (localAPI: Bool, groupMode: Bool))?

    /// The microphone keeps the app running, so it can look again until nothing needs the model any more.
    private func restModelBehindOtherApps() {
        restWatch?.cancel()
        guard VoiceRemote.shared.on else { return }
        let left = ProcessInfo.processInfo.systemUptime
        restWatch = Task { [weak self] in
            var wait = ModelRest.delay, told = ""
            while true {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self else { return }
                var f = ModelRest.Facts()
                f.remoteOn = VoiceRemote.shared.on
                f.behind = self.away
                f.loaded = self.engine != nil
                f.secondsBehind = ProcessInfo.processInfo.systemUptime - left
                f.busy = self.phase == .generating || self.phase == .loading
                f.voiceLoading = EngineMemory.voiceLoading
                if let others = self.othersNeedModel?() { (f.localAPI, f.groupMode) = others }
                f.phoneCall = CallTalk.shared.isOpen
                switch ModelRest.decide(f) {
                case .done: return
                case .free: self.letModelGo(); return
                case .wait(let why):
                    if why != told { EventLog.add("voice remote: the model stays loaded behind other apps (\(why))") }
                    told = why
                    wait = ModelRest.again
                }
            }
        }
    }

    /// Closing the engine gives the graphics chip no work, so it may happen behind another app. The chat stays; the
    /// model is given it again with the next message, as after every reload.
    private func letModelGo() {
        guard phase == .ready, let old = engine else { return }
        if messages.contains(where: { $0.role != .note }) {
            // With the page only when all of it fits: a part of a page is worse than none.
            let fits = messages.last { $0.role == .assistant }.map { ChatArchive.tokens($0.text) < 1100 } ?? true
            pendingRecap = ChatArchive.recap(fits ? archivedMessages : archivedMessages.filter { !$0.text.contains("```") })
        }
        modelRest.letGo()
        closing.begin(old)
        engine = nil
        phase = .idle
        contextUsed = 0
        status = "loading \(selectedModel.shortName)"   // seen for a moment when the app is back
        let before = EngineMemory.footprint().now >> 20
        let close = {
            self.queue.async {
                old.close()
                self.closing.end(old)
                Self.waitForRelease(log: false)
                Self.logFreed(before)
                DispatchQueue.main.async { if self.modelRest.gone(inFront: !self.away) { self.load() } }
            }
        }
        // The Caramel voice too (1.6 GB); it loads again after the chat model.
        if EngineMemory.voiceLoaded, let releaseVoice { releaseVoice(close) } else { close() }
    }

    private nonisolated static func logFreed(_ before: UInt64) {
        EventLog.add("voice remote: model freed behind other apps, \(before) MB before, \(EngineMemory.footprint().now >> 20) MB after")
    }

    private func backInFront() {
        restWatch?.cancel()
        if modelRest.back() { load() }
    }
    #endif

    // MARK: Saved chats

    private static func chatMessage(_ m: ChatArchive.Message) -> ChatMessage {
        ChatMessage(role: m.role == "user" ? .user : m.role == "assistant" ? .assistant : .note, text: m.text)
    }

    /// What the chat file and the recap get: the lines on screen. A tool's result (the passages of a web search, a mail's
    /// text) goes only into the model's memory, as the hidden turn after the call, and is never among `messages`: a built-in
    /// search leaves its line and the model's answer here, nothing of the pages (Brave's terms).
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
    /// `pages` false: without the pages in it. A page without its beginning is worse than none.
    private func keepNewestContext(_ eng: TensorFoldEngine, pages: Bool = true) {
        pendingRecap = ChatArchive.recap(pages ? archivedMessages : archivedMessages.filter { !$0.text.contains("```") }, maxTokens: 900)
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
        messageTo = nil
        saveChat()
        canvasPage = nil   // the page belonged to the chat that is closing
        messages = []
        chatID = nil
        pendingRecap = nil
        pendingStatus = []
        archive.currentID = nil
    }

    /// Opens a saved chat: it is shown again, and the model is given it as text with the next message. Reading it needs
    /// no model.
    func openChat(_ id: String) {
        guard phase != .generating, id != chatID, let saved = archive.load(id) else { return }
        saveChat()
        canvasPage = nil
        messageTo = nil      // both belong to the chat that is closing
        pendingStatus = []
        chatID = id
        archive.currentID = id
        messages = saved.messages.map(Self.chatMessage)
        pendingRecap = ChatArchive.recap(saved.messages)
        if phase == .ready { newChatEngineReset() }
    }

    func deleteChat(_ id: String) {
        guard phase != .generating else { return }
        archive.delete(id)
        if id == chatID {
            messageTo = nil
            pendingStatus = []
            canvasPage = nil   // the page belonged to the chat that is deleted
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

    /// `keepChat`: the chat on the screen goes on with the new model instead of a new one.
    func switchModel(to family: ModelFamily, keepChat: Bool = false) {
        guard family != selectedModel, phase != .generating, phase != .loading else { return }
        UserDefaults.standard.set(family.rawValue, forKey: "tf.selectedModel")
        selectedModel = family
        if family.isPlain { attachedImage = nil }
        cacheMB = EngineMemory.wantedCacheMB(for: family)   // fitted to free memory by load, after the old engine closed
        if keepChat { pendingRecap = ChatArchive.recap(archivedMessages) } else { startFreshChat() }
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

    /// Turns opt-in 16K Qwen4 context on or off and reloads the model.
    func setExtendedContext(_ on: Bool) {
        guard on != extendedContext, phase != .generating, phase != .loading else { return }
        UserDefaults.standard.set(on, forKey: ExtendedContext.key)
        extendedContext = on
        EventLog.add("extended context (16K) \(on ? "on" : "off")")
        if phase == .ready || phase.isFailure {
            markFreshStart(on ? "Extended context (16K) switched on." : "Switched to 4K context.")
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
    /// only while a search can run, so the model starts again with the chat given back to it.
    func setWebSearchKey(_ key: String) -> Bool { changeWebSearchKey { WebSearchKey.save(key) } }

    func removeWebSearchKey(_ service: WebSearchService) -> Bool {
        changeWebSearchKey { WebSearchKey.remove(service); return true }
    }

    /// The built-in search, on or off. A saved key still comes first.
    func setBuiltInSearch(_ on: Bool) -> Bool { changeWebSearchKey { BuiltInSearchStore.switchedOn = on; return true } }

    private func changeWebSearchKey(_ change: () -> Bool) -> Bool {
        guard phase != .generating, phase != .loading else { return false }
        let before = canSearch
        guard change() else { return false }
        webSearchOn = WebSearchKey.isSet   // published, so the views read canSearch again too
        let on = canSearch
        guard on != before else { return true }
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
            if !got.isEmpty, GmailKeychain.builtInClientId { Premium.shared.bridgeConnected() }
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
            if OutlookKeychain.builtInClientId { Premium.shared.bridgeConnected() }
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
        #if VOICE_REMOTE
        // Also behind another app, or left in a moment: the first words to the model, still queued, would hold up the
        // closing until the app is back.
        let remote = VoiceRemote.shared.on, before = EngineMemory.footprint().now >> 20
        if remote, let old { closing.begin(old) }
        #endif
        engine = nil
        phase = .idle
        contextUsed = 0
        queue.async {
            old?.close()
            #if VOICE_REMOTE
            if let old { self.closing.end(old) }
            #endif
            if old != nil { Self.waitForRelease() }
            #if VOICE_REMOTE
            if remote, old != nil, self.away { Self.logFreed(before) }
            #endif
            DispatchQueue.main.async { self.load() }
        }
    }

    /// A closed engine's memory can leave the app's footprint after close returns (iPhone Duo, 14 Dec 2026: Qwen4
    /// still showed 4.31 GiB when the next load measured, so Inkling got a 1.8 GB cache instead of 3.8 and wrote at
    /// 12.7 tok/s instead of 14.6). The next load sizes its cache from the memory left, so wait until the footprint
    /// is down near the app's own (at most 5 s).
    private static func waitForRelease(log: Bool = true) {
        let start = Date()
        // The loaded voice stays in the footprint: without its share every switch waited the full 5 s (17 Dec 2026).
        let floor: UInt64 = (EngineMemory.voiceLoaded || EngineMemory.voiceLoading ? 600 + 1640 : 600) << 20
        while EngineMemory.footprint().now > floor, Date().timeIntervalSince(start) < 5 {
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard log else { return }
        let waited = Date().timeIntervalSince(start)
        EventLog.add(String(format: "engine release waited %.1f s, footprint %@", waited,
                            EngineMemory.formatGiB(EngineMemory.footprint().now)))
        print(String(format: "TF released after %.1f s, footprint %@", waited, EngineMemory.formatGiB(EngineMemory.footprint().now)))
    }

    func load() {
        guard phase == .idle || phase.isFailure else { return }
        #if VOICE_REMOTE
        guard modelRest.mayLoad(inFront: !away, remoteOn: VoiceRemote.shared.on) else {
            // Closed by a reload behind another app: the voice goes too, as in letModelGo.
            if away, EngineMemory.voiceLoaded { releaseVoice?({}) }
            return
        }
        #endif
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
            status = "Model not downloaded yet"
            onLocalAPIReady?()
            return
        }

        // The voice and the chat model never load at the same time, and the voice goes when this model needs its room.
        if EngineMemory.voiceLoading {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.load() }
            return
        }
        let ctxTokens = EngineMemory.contextTokens(for: family)
        if EngineMemory.voiceLoaded, !EngineMemory.fitsBesideLoadedVoice(family, contextTokens: ctxTokens), let releaseVoice {
            releaseVoice { [weak self] in self?.load() }
            return
        }

        // Ask for the setting's size every load (cacheMB holds the last fitted size, which only ever shrinks).
        useSmallerCacheAfterCrash(family)
        let wanted = EngineMemory.wantedCacheMB(for: family)
        // TF_NO_VOICE: a measuring run gives the chat model the voice's memory too (then voiceFits keeps the voice out).
        EngineMemory.voiceInstalled = CaramelVoice.installed && ProcessInfo.processInfo.environment["TF_NO_VOICE"] == nil
        let effectiveCache = EngineMemory.effectiveCacheMB(for: family, requestedMB: wanted, contextTokens: ctxTokens)
        EngineMemory.willLoad(family, cacheMB: effectiveCache + EngineMemory.extraKVMB(for: family, contextTokens: ctxTokens))
        // Not in a measuring run: its script closes the app in the middle.
        if autochatPrompt() == nil { LoadGuard.begin(family.rawValue, cacheMB: effectiveCache, build: Self.build, in: .standard) }
        loadCount += 1
        EventLog.add("load, ctx \(ctxTokens), cache \(effectiveCache) MB of \(wanted) MB wanted")
        activeContextTokens = ctxTokens
        cacheMB = effectiveCache
        phase = .loading
        lastDecodeTokPerSec = nil
        let ctxNote = ctxTokens > Self.contextTokens ? " · ctx \(ctxTokens)" : ""
        status = "loading \(family.shortName)\(family.isSmall ? "" : " · cache \(EngineMemory.formatMB(effectiveCache))")\(ctxNote) · limit \(EngineMemory.formatGiB(EngineMemory.availableBytes()))"
        print("TF before load [\(family.rawValue)]: \(status), footprint \(EngineMemory.formatGiB(EngineMemory.footprint().now)), thermal \(ProcessInfo.processInfo.thermalState.rawValue)")

        let manifest = ActiveManifests.manifest(family)
        let head = manifest.map { ModelStore.draftHead(dir: dir, manifest: $0) }
        // The update downloads into the app's own model folder; a folder copied in by hand is not offered one.
        draftHeadUpdateBytes = (head?.ready ?? true) || draftHeadDismissed || dir.lastPathComponent != manifest?.folder
            ? nil : head?.updateBytes
        let config = EngineConfig(modelDir: dir, contextTokens: ctxTokens, cacheMB: effectiveCache,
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
            self.waitUntilBack()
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
                    self.endLoadGuardWhenCalm(load: self.loadCount)
                    self.engineNote = stats.note
                    self.status = String(
                        format: "loaded %@ in %.1f s%@ · peak %@",
                        dir.lastPathComponent,
                        stats.loadSeconds,
                        family.isSmall ? "" : " · cache " + EngineMemory.formatMB(effectiveCache),
                        EngineMemory.formatGiB(stats.peakFootprintBytes)
                    ) + (stats.note.isEmpty ? "" : " · " + stats.note) + (installed == .sideLoaded ? " · copied in, not verified" : "")
                    self.onLocalAPIReady?()
                    print("TF " + self.status)
                    if let free = ModelStore.freeBytes(at: dir) { print("TF storage free: \(free / 1_000_000) MB") }
                    if let q = self.autochatPrompt() {
                        // Headless photo test: the first question is asked about a drawn picture with a word in it.
                        if ProcessInfo.processInfo.environment["TF_AUTOPHOTO"] != nil { self.attachedImage = Self.testPicture() }
                        self.afterVoice { self.send(q) }
                    }
                }
            } catch {
                let left = self.away
                self.waitUntilBack()
                let fp = EngineMemory.footprint()
                let msg = error.localizedDescription
                print("TF load failed [\(family.rawValue)]: \(msg), peak \(EngineMemory.formatGiB(fp.peak)), now \(EngineMemory.formatGiB(fp.now)), available \(EngineMemory.formatGiB(EngineMemory.availableBytes())), cache \(effectiveCache) MB")
                DispatchQueue.main.async {
                    progressTimer?.invalidate()
                    self.phase = .failed(msg)
                    LoadGuard.end(in: .standard)
                    if left { self.load() } else { self.onLocalAPIReady?() }   // left: the app was left while the model loaded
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
            guard waitUntilBack(eng) else { return }
            let stats = eng.prime()
            if stats.rc != 0, away {
                // Left in the middle of it: the engine has to start again, with the chat.
                guard waitUntilBack(eng) else { return }
                DispatchQueue.main.async {
                    guard self.phase == .ready, self.engine === eng else { return }
                    if self.pendingRecap == nil { self.pendingRecap = ChatArchive.recap(self.archivedMessages) }
                    self.reload()
                }
            }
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
        canvasNext = note.retryCanvas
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

    func addRoomLine(_ line: String, ofRoom: Bool = false) {
        if ofRoom { linesForRoom = Array((linesForRoom + [line]).suffix(RoomPrompt.pendingCap)) }
        pendingRoomLines.append(line)
        if pendingRoomLines.count > RoomPrompt.pendingCap {
            pendingRoomLines.removeFirst(pendingRoomLines.count - RoomPrompt.pendingCap)
        }
    }

    func clearRoomLines() { pendingRoomLines = []; linesForRoom = [] }

    /// Most tokens of a room reply (asked for in 1 to 3 sentences).
    nonisolated static let roomReplyTokens = 200

    /// Answers one room line (or, with `faceToFace`, a Face to face line, with its own instruction): the room lines not yet given, that line and the room instruction go to the model as
    /// one turn. The line shows in the chat as `shown`; the reply streams into the chat but is not spoken while it
    /// is written (Room talk posts it first, then speaks it). Phone tools do not run in a room turn: a tool call in
    /// the reply is left out. `done` gets the reply text, or nil when the turn failed, was stopped or said nothing.
    /// Returns whether the turn started (the model must be ready). An empty `shown`: the line is in the chat already.
    @discardableResult
    func sendRoomTurn(line: String, shown: String, name: String, faceToFace: Bool = false, phoneLines: Int = 1,
                      talk: FaceTalk = .topic, other: String? = nil, figures: Bool = false, about: String? = nil, room: String? = nil,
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
            freshTalk = pendingRecap != nil
            pendingRecap = nil
        }
        let cannotLookUp = faceToFace && !webSearchOn && other != nil && line.hasPrefix("[Face to face] person:")
            && FaceToFacePrompt.needsLiveData(line) && talk != .answer
        let prompt = faceToFace ? FaceToFacePrompt.turn(lines: pendingRoomLines + [line], name: name, identity: identity, phoneLines: phoneLines,
                                                          talk: cannotLookUp ? .relay : talk, other: other, figures: figures, about: about)
            : RoomPrompt.turn(lines: linesForRoom + [line], name: name, room: room)
        #else
        let prompt = RoomPrompt.turn(lines: linesForRoom + [line], name: name, room: room)
        #endif
        if faceToFace { pendingRoomLines = [] } else { linesForRoom = [] }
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
        runTurn(prompt: prompt, shownText: shown, hiddenUserTurn: false, depth: 0, room: done, roomPlace: faceToFace ? nil : room ?? "",
                faceToFace: faceToFace, faceLine: faceToFace ? line : nil)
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

    /// The page a remix or Fix it is about.
    private func pageToChange(_ change: String) -> String? {
        CanvasCore.pageToChange(open: canvasPage?.html, chat: messages.filter { $0.role != .note }.map { ($0.role == .user, $0.text) },
                                change: change)
    }

    /// After a page was changed on a clean start: the chat goes back to the model with the next message, with the new
    /// page when there is room for all of it. A part of a page is worse than none.
    private func givePageBack(_ eng: TensorFoldEngine) {
        let whole = messages.last { $0.role == .assistant }.map { ChatArchive.tokens($0.text) < 1100 } ?? false
        forgetPage(eng, recap: whole ? ChatArchive.recap(archivedMessages, maxTokens: 1200) : nil)
    }

    private func forgetPage(_ eng: TensorFoldEngine, recap: String? = nil) {
        pendingRecap = recap
            ?? ChatArchive.recap(archivedMessages.filter { !$0.text.contains("```") && !$0.text.contains("\u{1F527}") }, maxTokens: 400)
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
    /// Runs once when the current turn is over: the model's answer, or nil when it was stopped or failed.
    private var afterTurn: ((String?) -> Void)?
    /// Stop was tapped while the words for a call were on their way: no call, also when the turn itself runs on.
    private var callStopped = false

    /// "…and tell her I'm late": the model writes what is said, the chat shows it, and then the call starts.
    private func writeCallWords(_ e: CallCore.Entry, _ words: String) {
        guard phase == .ready, engine != nil else { agentRunner.onStatusNote?("⚠️ The model is busy. No call was made."); return }
        let first = e.id.isEmpty ? "the person you phone" : e.name.split(separator: " ").first.map(String.init) ?? e.name
        EventLog.add("call: writing the words first")
        appRanTool = true       // words, not a page, and no second look for a tool
        callStopped = false
        afterTurn = { [weak self] answer in
            guard let self else { return }
            guard let answer, !self.callStopped else { self.agentRunner.onStatusNote?("📞 No call was made."); return }
            self.agentRunner.placeCall(e, say: CallWords.clean(answer))
        }
        runTurn(prompt: CallWords.prompt(words, to: first, owner: CallTalk.shared.owner), shownText: "", hiddenUserTurn: false, depth: 0)
    }

    /// `byMail`: the answer goes to the mail app, not to Messages.
    private struct Receiver { let name: String; let byMail: Bool }

    /// Who the message is for while "What should I write to Margit?" waits for its answer, and since when.
    private var messageTo: Receiver?
    private var messageAsked = Date.distantPast

    /// The user went to Rooms: what is typed next in this chat is not the answer any more.
    func dropMessageQuestion() { messageTo = nil }

    /// "Send a message to Margit", "Email Margit": asks what to write; the next line is the text. True: taken here, no model turn.
    private func messageOrder(_ text: String, _ waiting: Receiver?) -> Bool {
        func say(_ note: String, aloud: Bool, icon: String = "💬 ") {
            messages.append(ChatMessage(role: .user, text: text))
            if turnStartAnnounced { turnStartAnnounced = false } else { onTurnStart?() }
            messages.append(ChatMessage(role: .note, text: icon + note))
            if aloud { onToolNote?(note) }
            saveChat()
            onAssistantDone?()
        }
        if let to = MessageCore.bareTo(text).map({ Receiver(name: $0, byMail: false) })
            ?? MessageCore.bareEmail(text).map({ Receiver(name: $0, byMail: true) }) {
            messageTo = to
            messageAsked = Date()
            say("What should I write to \(to.name)?", aloud: true)
            return true
        }
        // Another order instead of an answer ("set a timer", "open Slack") is that order.
        guard let waiting else { return false }
        let said = waiting.byMail ? MessageCore.mailAnswer(text, to: waiting.name) : text
        guard !MessageCore.otherOrder(said, to: waiting.name), AgentToolsCore.openApp(text) == nil else { return false }
        let to = waiting.name, thing = waiting.byMail ? "email" : "message"
        // No model turn ran, so the model is told with the next question: "make it twenty minutes" needs the text.
        if MessageCore.cancelled(said) {
            pendingStatus.append("the user called off the \(thing) to \(to); nothing was sent")
            say("OK, no \(thing).", aloud: true)
            return true
        }
        let words = MessageCore.text(said, to: to)
        let call = AgentToolsCore.Call(name: "send_message", args: ["to": to, "text": words])
        let done = waiting.byMail ? agentRunner.email(call) : agentRunner.execute(call)
        let app = waiting.byMail ? "the mail app" : "Messages"
        pendingStatus.append("the user asked for \(waiting.byMail ? "an email" : "a message") to \(to); "
            + (done.forModel.hasPrefix("Not done") ? "\(app) could not be opened and nothing was sent. The text was: "
                : "the app opened \(app), where the user taps Send, with the text: ")
            + (words.count > 1500 ? words.prefix(1500) + "…" : words))
        say(done.shown.replacingOccurrences(of: "💬 ", with: ""), aloud: false, icon: waiting.byMail ? "" : "💬 ")
        return true
    }

    /// Never a text the model made up, and never a message where a call was asked for. "Email Anna that…" opens a mail
    /// draft instead of a message.
    private func messageRefusal(_ call: AgentToolsCore.Call) -> AgentToolsCore.ToolOutcome? {
        guard call.name == "send_message" else { return nil }
        if CallCore.asked(askedPrompt) != nil { return .refused("the user asked for a phone call, not a message") }
        if MessageCore.bareTo(askedPrompt) != nil || MessageCore.bareEmail(askedPrompt) != nil { return .refused("the user has not said what to write; ask that first") }
        return MessageCore.asksEmail(askedPrompt) ? agentRunner.email(call) : nil
    }

    /// `waiting`: "What should I write to Tom?" was open, so "Call Mum" may be the text for Tom. The app then never calls
    /// without a card, and a line that fits no contact is the text.
    private func callOrder(_ ask: CallCore.Ask, _ text: String, words: String? = nil, waiting: Receiver? = nil) {
        phase = .generating
        let mine = ChatMessage(role: .user, text: text)
        messages.append(mine)
        onTurnStart?()            // while the voice still knows this line was spoken
        appSearchID += 1
        let id = appSearchID
        appSearching = true
        turnStartedAt = Date()
        Task { @MainActor in
            var found = CallCore.Found.nobody
            var access = PhoneBook.Access.open
            if let number = ask.number {
                found = .call(CallCore.Entry(id: "", name: number, number: number))
            } else {
                access = await self.agentRunner.contactsAccess()
                if access == .open || access == .some { found = CallCore.find(ask, in: await PhoneBook.entries()) }
            }
            // Stop was tapped during the lookup: no call.
            guard id == self.appSearchID, self.appSearching else { return }
            self.appSearching = false
            EventLog.add("call: \(found.count) found")
            self.phase = .ready
            if waiting != nil, case .call(let e) = found { found = .ask([e]) }
            switch found {
            case .call(let e):
                self.saveChat()
                self.agentRunner.startCall(e, words: words)
                if self.phase != .ready { return }   // the words are being written
            case .ask(let choices):
                self.messages.append(ChatMessage(role: .note, text: "📞 " + CallCore.question(choices)))
                self.agentRunner.askCall(choices, words: words)
            case .nobody where waiting == nil && (ask.certain || access == .refused):
                let note = PhoneBook.nobody(ask.who, access)
                self.messages.append(ChatMessage(role: .note, text: "📞 " + note))
                self.onToolNote?(note)
            case .nobody:
                // "Call customer support": perhaps not a contact at all, so the model answers.
                self.messages.removeAll { $0.id == mine.id }
                self.turnStartAnnounced = true
                if waiting != nil, self.messageOrder(text, waiting) { return }
                if !self.send(text) { self.turnStartAnnounced = false }
                return
            }
            self.saveChat()
            self.onAssistantDone?()
        }
    }

    /// Tools a face-to-face turn may run: reading prices and the web, and the notes (a tester's demo, 16 Dec 2026).
    /// Nothing that sends, books or changes anything: other phones' voices reach these turns too.
    /// No Gmail, Google Calendar or Google Drive either: anyone in the room could ask the phone to read the owner's
    /// mail, appointments or documents aloud.
    static let faceToFaceTools: Set<String> = ["where_am_i", "phone_status", "market_quote", "web_search", "save_note", "search_notes"]

    /// `byUser`: the composer's Send or the microphone. Only then may a line start a phone call by itself; starters,
    /// sensor events and pages never can.
    @discardableResult
    func send(_ rawText: String, byUser: Bool = false) -> Bool {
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
        Premium.shared.newQuestion()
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
        // "Call Margit": the app finds the number and calls; no model turn.
        let waitingTo = byUser && Date().timeIntervalSince(messageAsked) < 180 ? messageTo : nil
        messageTo = nil
        let errand = CallWords.split(text), contactsOpen = PhoneBook.access == .open || PhoneBook.access == .some
        // While "What should I write to Tom?" waits, only a plain "Call Mum" is a call: "Phone died" is the text.
        if byUser, photo == nil, autochatPrompt() == nil, PhoneBook.canCall, let ask = CallCore.asked(errand?.call ?? text),
           waitingTo == nil ? ask.likely || contactsOpen : ask.sure && (ask.certain || contactsOpen) {
            callOrder(ask, text, words: errand?.words, waiting: waitingTo)
            return true
        }
        if byUser, photo == nil, autochatPrompt() == nil, messageOrder(text, waitingTo) { return true }
        // "Open my calendar", "open chrome", "show me Slack": the app opens that app; no model turn.
        if photo == nil, autochatPrompt() == nil, let target = AgentToolsCore.openApp(text), let url = URL(string: target.url) {
            messages.append(ChatMessage(role: .user, text: text))
            onTurnStart?()
            EventLog.add("open app: \(target.name)")
            UIApplication.shared.open(url, options: [:]) { ok in
                EventLog.add("open app: \(target.name) \(ok ? "opened" : "not opened")")
                Task { @MainActor in
                    if !ok, PendantHIDBridge.isAvailable {
                        let note = await PendantHIDBridge.shared.openViaSpotlight(target.name)
                        self.messages.append(ChatMessage(role: .note, text: note))
                        self.saveChat()
                    } else if !ok {
                        let note = "\(target.name) could not be opened. Is it installed?"
                        self.messages.append(ChatMessage(role: .note, text: note))
                        self.onToolNote?(note)
                    }
                    // Ends the turn for the voice: still in this app, a conversation listens on. Without it the conversation
                    // stayed open with nobody listening, and requests to Connect waited for its end.
                    self.onAssistantDone?()
                }
            }
            return true
        }
        // Any other "open <App>" while the ESP32 pendant is connected: launch via Spotlight over HID keyboard.
        if photo == nil, agentToolsEnabled, PendantHIDBridge.isAvailable, autochatPrompt() == nil,
           let appName = PendantHIDCore.directOpenAppName(for: text) {
            messages.append(ChatMessage(role: .user, text: text))
            onTurnStart?()
            EventLog.add("pendant open app: \(appName)")
            Task { @MainActor in
                let note = await PendantHIDBridge.shared.openViaSpotlight(appName)
                EventLog.add("pendant open app done")
                self.messages.append(ChatMessage(role: .note, text: note))
                self.saveChat()
                self.onAssistantDone?()   // as above: the app may not have opened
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

    /// Room kept for the system message before the engine has reported what it holds.
    nonisolated static let systemReserveTokens = 256

    /// How many tokens of a document (as ChatArchive.tokens counts) fit this chat now, next to the question and a
    /// full-length reply. The engine refuses a turn whose prompt plus `replyTokens` would pass `contextTokens`.
    private func documentRoom(_ doc: AttachedDocument, question: String) -> Int {
        let held = contextUsed > 0 ? contextUsed : Self.systemReserveTokens
        let frame = ChatArchive.tokens(Self.documentPrompt(doc, text: "", truncated: true, question: question))
        return max(0, activeContextTokens - held - Self.replyTokens - 96 - frame)
    }

    private static func documentPrompt(_ doc: AttachedDocument, text: String, truncated: Bool, question: String) -> String {
        "Document: \(doc.name)\n\n" + text + "\n\n"
            + (truncated ? "(The document continues; only this first part is included.)\n\n" : "") + question
    }

    /// The fit the chip shows: what would be sent with a short question.
    var attachedDocumentFit: AttachedDocument.Fit? {
        attachedDocument.map { $0.fitted(maxTokens: documentRoom($0, question: AttachedDocument.defaultQuestion)) }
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
        let room = documentRoom(doc, question: question)
        guard !doc.fitted(maxTokens: room).text.isEmpty else {
            messages.append(ChatMessage(role: .note, text: "No room left in this chat for \(doc.name): start a new chat."))
            return false
        }
        attachedDocument = nil
        runDocumentTurn(DocumentTurn(doc: doc, question: question, maxTokens: room))
        return true
    }

    /// A question about a document, and how much of the document goes with it. The size is an estimate: when the engine
    /// finds it too long, the turn runs again with three quarters of it.
    private struct DocumentTurn {
        let doc: AttachedDocument
        let question: String
        let maxTokens: Int
    }

    private func runDocumentTurn(_ turn: DocumentTurn) {
        let doc = turn.doc, fit = doc.fitted(maxTokens: turn.maxTokens)
        let shown = "📄 " + Self.documentLabel(doc, fit) + "\n" + turn.question
        EventLog.add("document turn, \(doc.pageCount) pages, \(fit.text.count) of \(doc.pages.reduce(0) { $0 + $1.count }) chars sent")
        runTurn(prompt: Self.documentPrompt(doc, text: fit.text, truncated: fit.truncated, question: turn.question),
                shownText: shown, hiddenUserTurn: false, depth: 0, document: turn)
        status = "reading \(doc.name), about \(fit.approxTokens) tok..."
    }

    private func runTurn(prompt question: String, shownText: String? = nil, image: UIImage? = nil, hiddenUserTurn: Bool,
                         depth: Int, contextRetry: Bool = false, room: ((String?) -> Void)? = nil, roomPlace: String? = nil,
                         faceToFace: Bool = false, faceLine: String? = nil, repairing: Bool = false,
                         document: DocumentTurn? = nil) {
        guard let eng = engine else { return }
        // A question about a document or the surroundings, or Try again: the next line is not the text of a message any
        // more. A reply in a room leaves the question open.
        if !hiddenUserTurn, depth == 0, roomPlace == nil { messageTo = nil }
        // Not for a turn that goes on with a question: after the app's own search, or the same words a second time.
        if !hiddenUserTurn, depth == 0, !appRanTool, !contextRetry { Premium.shared.newQuestion() }
        cancelIdleReprime()
        // Notes from memory (the save_note tool's notes.json): the ones that match this question go in front of it,
        // quoted, under NotesMemory.capTokens. Only for a question the user typed, with tools on; not with a document,
        // whose room was measured without them.
        var notesBlock = ""
        var notesIDs: [Int] = []
        if !hiddenUserTurn, depth == 0, shownText == nil || faceToFace, agentToolsEnabled, autochatPrompt() == nil {
            let saved = NotesStore.defaultStore().load()
            if !saved.isEmpty {
                let notes = saved.enumerated().map { NotesMemory.Note(id: $0.offset + 1, text: $0.element.t, told: $0.element.at) }
                let found = NotesMemory.lookup(question: question, notes: notes, cap: NotesMemory.capTokens,
                                               exclude: notesGiven, cost: ChatArchive.tokens)
                if !found.ids.isEmpty {
                    notesBlock = found.block + "\n\n"
                    notesIDs = found.ids
                    EventLog.add("notes: \(found.ids.count) of \(notes.count) given, about \(found.tokens) tok, \(found.candidates) matched")
                }
            }
        }
        var wordsOnly = ""
        let canvasChoice = canvasNext   // for Try again
        if depth == 0 {
            // A document question is answered in words; a starter or remix may ask for one page (or none) once.
            // The answer to the app's own Gmail search, or a request for Gmail, Calendar, Drive or Slack, is words, not a
            // page: with Canvas on it came back as HTML (two testers, 21 Dec 2026).
            let serviceTurn = appRanTool || (!hiddenUserTurn && agentToolsEnabled
                && AgentToolsCore.serviceTool(question, gmail: gmailOn, calendar: calendarOn, drive: driveOn, slack: slackOn, outlook: outlookOn) != nil)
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
        // TF_REPLY_TOKENS: a measuring run's answer length (with TF_AUTOCHAT), so two runs can be compared.
        let measured = autochatPrompt() == nil ? nil : ProcessInfo.processInfo.environment["TF_REPLY_TOKENS"].flatMap(Int.init)
        let replyBudget = measured ?? workBudget ?? (pageTurn ? CanvasCore.replyTokens : faceToFace ? faceTokens
            : (room != nil ? Self.roomReplyTokens : (turnCanvas ? CanvasCore.replyTokens : Self.replyTokens)))
        // From the private chat to a room, or back: the model starts empty. The private chat is given back as text; a
        // room gets only its own lines, also when its talk has filled the memory.
        let roomFull = roomPlace != nil && contextUsed + ChatArchive.tokens(question) + replyBudget + 64 > activeContextTokens
        // Group mode talks in the private chat's memory, but like a room it has no built-in search. Where that changes what
        // the model has been told, it starts empty too and is given the chat back.
        let others = roomPlace != nil || faceToFace
        let otherSearch = !pageTurn && agentToolsEnabled && !selectedModel.isPlain && others != Qwen4Engine.roomSystemPrompt
            && BuiltInSearchStore.source(privateChat: !others) != BuiltInSearchStore.source(privateChat: others)
        let newPlace = roomPlace != contextRoom || roomFull || otherSearch
        let cleanStart = !pageTurn && newPlace
        if newPlace {
            if roomPlace == nil {
                pendingRecap = faceToFace && freshTalk ? nil : ChatArchive.recap(archivedMessages, maxTokens: 900)
                CanvasCore.ruleGiven = false
            }
            contextRoom = roomPlace
            contextUsed = 0
            EventLog.add("context: clean start for the \(roomPlace == nil ? "chat" : "room")")
        }
        if faceToFace { freshTalk = false }
        let told = roomPlace == nil ? pendingStatus.joined(separator: "; ") : ""   // a room gets none of it, see statusBlock
        let tooLong = contextUsed > 0
            && contextUsed + ChatArchive.tokens(notesBlock + told + question) + replyBudget + 64 > activeContextTokens
        // A remix or Fix it when the model no longer has the whole page, or has no room left for the new one: the model
        // starts clean with the page, its question and the change, and is given the chat back afterwards.
        var pageChange: String? = nil
        // The page is read once and written once: what the first leaves is the room for the second, up to the usual reply.
        var pageRoom = replyBudget, pageTooLong = false
        let roomFor = { (page: String, asked: String) -> Int in
            let code = max(ChatArchive.tokens(page), page.count * 2 / 5)   // code splits finer: about two tokens for five characters
            let words = max(0, ChatArchive.tokens(asked) - ChatArchive.tokens(page))
            let left = min(replyBudget, self.activeContextTokens - 64 - 100 - words - code)   // 100: a page turn's short system message
            return left >= code + 40 ? left : 0
        }
        if !hiddenUserTurn, depth == 0, turnCanvas, image == nil, !pageTurn, CanvasCore.isFollowUp(question),
           tooLong || pendingRecap != nil, let page = pageToChange(question) {
            let asked = canvasPage.flatMap { $0.html == page ? $0.prompt : nil } ?? pagePrompt(before: messages.count)
            let whole = CanvasCore.changePrompt(page: page, asked: asked, change: question)
            pageChange = whole
            let left = roomFor(page, whole)
            if left > 0 { pageRoom = left }   // else the engine says that it does not fit
            contextUsed = 0
            EventLog.add("canvas: clean start with the whole page, \(page.count) chars")
        }
        // The same for a typed change ("make it bigger"): the page goes with the request when what is left of the chat
        // would not hold all of it. Not for a timer or a note, which need the tools.
        if pageChange == nil, !hiddenUserTurn, depth == 0, turnCanvas, !canvasAsked, image == nil, document == nil, shownText == nil,
           room == nil, roomPlace == nil, !faceToFace, !pageTurn, tooLong || pendingRecap != nil,
           !agentToolsEnabled || !AgentToolsCore.mayAskTool(question), let page = canvasPage?.html, !page.isEmpty,
           (tooLong ? ChatArchive.recap(archivedMessages, maxTokens: 900) : pendingRecap)?.contains(page) != true {
            let asked = CanvasCore.typedPrompt(page: page, request: question)
            let left = roomFor(page, asked)
            if left > 0 {
                pageChange = asked
                pageRoom = left
                contextUsed = 0
                EventLog.add("canvas: the open page is sent again with the request, \(page.count) chars, room \(left)")
            } else {
                messages.append(ChatMessage(role: .note, text: "This page is too long for the model to change. Ask for a simpler version."))
                pageTooLong = true
                EventLog.add("canvas: the open page is too long to be sent again, \(page.count) chars")
            }
        }
        if !hiddenUserTurn, depth == 0, tooLong, document == nil, pageChange == nil {   // a document was cut to the room left
            // This question would not fit after the chat so far: start the model again with the newest part of the chat.
            keepNewestContext(eng, pages: !pageTooLong)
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
        // but not the question (a review, 20 Dec 2026).
        let recapGiven: String? = roomPlace == nil && pageChange == nil && ((!hiddenUserTurn && depth == 0 && (shownText == nil || room != nil || afterTurn != nil))
            || (hiddenUserTurn && (contextRetry || cleanStart))) ? pendingRecap : nil
        if let recapGiven, !pageTurn {
            pendingRecap = nil
            EventLog.add("chat recap given, \(recapGiven.count) chars")
        }
        if !hiddenUserTurn, depth == 0, roomPlace == nil, !canvasMode, CanvasCore.ruleGiven {
            pendingStatus.append(CanvasCore.offStatus)
            CanvasCore.ruleGiven = false
        }
        var statusBlock = ""
        // Not with the words for a phone call (the text of a message to someone else does not belong there), nor with a
        // page turn, which leaves it out: it waits for the next question.
        if !hiddenUserTurn && depth == 0 && roomPlace == nil && pageChange == nil && !pageTurn && afterTurn == nil && !pendingStatus.isEmpty {
            statusBlock = "[App: " + pendingStatus.joined(separator: "; ") + "]\n"
            pendingStatus = []
        }
        // Room lines heard since the model's last turn go in front of a typed question (a room turn carries its own).
        var roomBlock = ""
        if !hiddenUserTurn && depth == 0 && shownText == nil && room == nil && pageChange == nil && !pendingRoomLines.isEmpty {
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
        var handed = HandedOver()   // what the voice has of this reply
        // A request for a service names its tool to the model before the first reply.
        if depth == 0 {
            askedPrompt = hiddenUserTurn ? "" : (shownText ?? question)
            askedTool = (!appRanTool && !hiddenUserTurn && agentToolsEnabled && autochatPrompt() == nil && !pageTurn
                         && room == nil && !faceToFace && image == nil)
                ? AgentToolsCore.serviceTool(question, gmail: gmailOn, calendar: calendarOn, drive: driveOn, slack: slackOn, outlook: outlookOn) : nil
            if let askedTool { EventLog.add("the request needs \(askedTool): the model is told before its reply") }
        }
        var toolHint = depth == 0 ? (askedTool.map { AgentToolsCore.toolHint($0) } ?? "") : ""
        // The phone's own tools (timer, alarm, note, event, message): the form of a call goes with the request.
        if depth == 0, askedTool == nil, !appRanTool, !hiddenUserTurn, agentToolsEnabled, autochatPrompt() == nil, !pageTurn, pageChange == nil,
           room == nil, !faceToFace, image == nil, AgentToolsCore.mayAskTool(question) {
            toolHint = AgentToolsCore.hint(for: question)
            EventLog.add("the request may need one of the phone's tools: the form of a call goes with it")
        }
        // The system message holds the day and time it was written; a chat goes on for days. Also with a document or the
        // phone's own measurements in front of the question.
        let nowLine = depth == 0 && !hiddenUserTurn && agentToolsEnabled && autochatPrompt() == nil && room == nil && !faceToFace
            && selectedModel.isQwen4 ? AgentToolsCore.nowLine() : ""
        let text = pageTurn ? question : pageChange ?? nowLine + notesBlock + statusBlock + (recapGiven ?? "") + roomBlock + question + canvasAsk + wordsOnly + toolHint
        messages.append(ChatMessage(role: .assistant, text: ""))
        let index = messages.count - 1
        let replyID = messages[index].id
        phase = .generating
        turnStartedAt = Date()
        EventLog.add("turn start, prompt \(text.count) chars, photo \(image != nil), message \(index), depth \(depth)")
        if !hiddenUserTurn, room == nil, (autochatPrompt() == nil || Self.voiceTest) {
            if turnStartAnnounced { turnStartAnnounced = false } else { onTurnStart?() }
            if afterTurn != nil { onQuietTurn?() }   // words for a call are not read out in the room
        }

        let flag = StopFlag()
        self.stopFlag = flag
        // Face to face always varies a little: the same words for the same kind of line stop a talk between phones.
        let temperature: Float = pageTurn ? 0 : repairing ? 0.9 : (sampling || faceToFace ? 0.7 : 0)
        let isAutochat = autochatPrompt() != nil
        let toolsOn = agentToolsEnabled && !isAutochat && pageChange == nil
        if depth == 0 {
            turnNeedsTool = !appRanTool && !hiddenUserTurn && toolsOn && !pageTurn && room == nil && !faceToFace && image == nil
                && AgentToolsCore.serviceTool(question, gmail: gmailOn, calendar: calendarOn, drive: driveOn, slack: slackOn, outlook: outlookOn) != nil
        }
        let appRan = depth == 0 && appRanTool   // this turn carries the result of the app's own search
        if depth == 0 { appRanTool = false; turnReadPrivate = appRan }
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
                self.onLocalAPIReady?()
                return
            }
        }

        let mayThink = selectedModel.isPlain   // see Thoughts
        var rawReply = ""
        var guardCut = false
        var loopCut = false
        var loopChecked = 0

        queue.async {
            self.waitUntilBack()
            flag.begun = true
            var vitSeconds: Double = 0
            let stats: TurnStats
            let tokenCallback: (String) -> Bool = { piece in
                DispatchQueue.main.async {
                    if loopCut { return }   // written before the model stopped: part of the loop
                    rawReply += piece
                    let seen = mayThink ? Thoughts.answer(rawReply, finished: false) : rawReply
                    let written = toolsOn ? AgentToolsCore.visible(seen) : seen
                    if guarded {
                        // Only a tool call is expected here. Prose is neither shown nor spoken, and a long one is cut.
                        if written.count > 240, !guardCut { guardCut = true; flag.isStopped = true }
                        return
                    }
                    // Thoughts written in front of the answer ("The user just said hello...") are neither shown nor spoken.
                    // Before a tool call the words are complete: nothing of them is held back any more.
                    let called = toolsOn && AgentToolsCore.callBegun(seen)
                    let shown = toolsOn ? Musing.strip(written, finished: called) : seen
                    // The model sometimes repeats the same lines until the reply limit: stop it there. Not in a page or a
                    // 3D scene being written, which repeat lines for good reasons (LoopGuard leaves open code blocks alone).
                    if !loopCut, !pageTurn, rawReply.count - loopChecked >= 40, !(canvasTurn && CanvasCore.isOpen(rawReply)) {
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
                    // The voice waits while the end repeats: it may be a loop. It reads the rest when the reply goes on
                    // differently, or below when it ends.
                    if LoopGuard.repeating(rawReply) { return }
                    if canvasTurn {
                        if let more = handed.next(CanvasCore.spoken(shown)) { self.onAssistantPiece?(more) }
                    } else if mayThink {
                        let flow = Thoughts.flow(rawReply, finished: false)
                        let told = toolsOn ? Musing.strip(AgentToolsCore.visible(flow), finished: called) : flow
                        if let more = handed.next(told) { self.onAssistantPiece?(more) }
                    } else if let more = handed.next(shown) {
                        self.onAssistantPiece?(more)
                    }
                }
                // The voice and the model share the graphics chip: while the voice is about to run out of sound, the model
                // waits (it writes several times faster than anyone speaks).
                let held = Date()
                while CaramelVoice.runningShort, !flag.isStopped, Date().timeIntervalSince(held) < 4 { usleep(15_000) }
                return flag.isStopped
            }

            if cleanStart {
                Qwen4Engine.roomSystemPrompt = others
                do { try eng.reset() } catch { EventLog.add("context: no clean start, \(error.localizedDescription)") }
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
                if pageTurn || pageChange != nil {
                    Qwen4Engine.plainSystemPrompt = true
                    do { try eng.reset() } catch { EventLog.add("page: no clean start, \(error.localizedDescription)") }
                    Qwen4Engine.plainSystemPrompt = false
                }
                stats = eng.generate(prompt: text, maxTokens: pageChange == nil ? replyBudget : pageRoom, temperature: temperature, onToken: tokenCallback)
            }
            // While the answer is still being read out: what the next turn starts with, whatever is said.
            if !isAutochat || Self.voiceTest, !pageTurn, pageChange == nil { self.primeLater(eng) }
            DispatchQueue.main.async {
                let stopped = flag.isStopped && !guardCut && !loopCut   // the app's own cuts are not the user's Stop
                if loopCut {
                    EventLog.add("reply repeated itself: cut after \(stats.generatedTokens) tokens")
                    rawReply = LoopGuard.trimmed(rawReply)
                } else if room != nil, !pageTurn, !stopped, replyBudget <= Self.roomReplyTokens, stats.generatedTokens >= replyBudget, !AgentToolsCore.callBegun(rawReply) {
                    // A short reply reaches its limit before the guard above sees a loop: the copies are not posted or spoken.
                    // One that ended by itself is left whole: three equal lines are an answer.
                    let kept = LoopGuard.trimmed(rawReply, atLimit: true)
                    if kept != rawReply {
                        EventLog.add("room reply repeated itself: \(rawReply.count - kept.count) characters left out")
                        rawReply = kept
                    }
                }
                // The finished reply without its thoughts, or as written when it was nothing else. A page in it stays whole.
                let withoutThoughts = { (text: String) -> String in
                    let answer = Musing.orWhole(text)
                    return answer == text || CanvasCore.html(in: answer) == CanvasCore.html(in: text) ? answer : text
                }
                if !guarded, !stopped, stats.rc == 0 {
                    // The voice gets what was held back while it might still have been thoughts ("The user is logged in.") or
                    // a loop.
                    let flow = !mayThink ? rawReply
                        : canvasTurn ? Thoughts.answer(rawReply, finished: false) : Thoughts.flow(rawReply, finished: true)
                    // A reply that was only thoughts is shown as written, so it is said as well; before a tool call neither.
                    let whole = handed.count == 0 && AgentToolsCore.parse(mayThink ? Thoughts.answer(rawReply, finished: true) : rawReply).calls.isEmpty
                    let told = !toolsOn ? flow
                        : whole ? withoutThoughts(AgentToolsCore.visible(flow, finished: true)) : Musing.strip(AgentToolsCore.visible(flow, finished: true), finished: true)
                    let words = canvasTurn ? CanvasCore.spoken(told) : told
                    if let more = handed.next(words) {
                        self.onAssistantPiece?(more)
                    } else if loopCut, handed.gone(from: words) > 0 {
                        self.onAssistantTakenBack?(handed.gone(from: words))
                    }
                }
                if mayThink { rawReply = Thoughts.answer(rawReply, finished: true) }
                if mayThink || toolsOn || loopCut, !rawReply.isEmpty, !guarded, index < self.messages.count {
                    self.messages[index].text = toolsOn ? withoutThoughts(AgentToolsCore.visible(rawReply, finished: true)) : rawReply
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
                    let words = parsedRoom.map { $0.calls.isEmpty ? withoutThoughts($0.text) : Musing.strip($0.text, finished: true) } ?? rawReply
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
                    // A thought before a call is not shown either.
                    let words = parsed.calls.isEmpty ? withoutThoughts(parsed.text) : Musing.strip(parsed.text, finished: true)
                    if index < self.messages.count {
                        if (words.isEmpty && !parsed.calls.isEmpty) || (guarded && parsed.calls.isEmpty) {
                            self.messages.remove(at: index)
                        } else {
                            self.messages[index].text = words
                        }
                    }
                    if depth == 0 { self.chainCalls = [] }
                    if !parsed.calls.isEmpty {
                        // Names only, never what they were called with.
                        EventLog.add("tool calls at depth \(depth): " + parsed.calls.map(\.name).joined(separator: ", "))
                    }
                    // It says it did what the user asked for, and nothing but look-ups ran.
                    let claimed = depth < 2 && !AgentToolsCore.anyAction(self.chainCalls)
                        && AgentToolsCore.claimsAction(request: self.askedPrompt, reply: parsed.text, lookedUp: appRan || !self.chainCalls.isEmpty)
                    var repeated = false
                    if !parsed.calls.isEmpty {
                        for call in parsed.calls {
                            let key = call.name + "|" + call.args.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
                            if depth > 0 && self.chainCalls.contains(key) { repeated = true; continue }
                            self.chainCalls.append(key)
                            if self.turnReadPrivate, let outcome = AgentToolsCore.searchAfterPrivate(call.name) {
                                self.messages.append(ChatMessage(role: .note, text: outcome.shown))
                                modelFeedback.append("[\(call.name)] \(outcome.forModel)")
                                needsAnswer = true
                                continue
                            }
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
                                    let picked = call.arg("channel")
                                    if let channel = SlackCore.sendChannel(picked: picked, in: self.askedPrompt) {
                                        var updated = call.args
                                        updated["channel"] = channel
                                        if channel != picked, channel != SlackCore.channel(picked) {
                                            EventLog.add("slack_send: the model picked another channel than the one the user named: the user's is used")
                                        }
                                        outcome = self.agentRunner.slackSend(AgentToolsCore.Call(name: "slack_send", args: updated))
                                    } else {
                                        let named = SlackCore.channelChoices(in: self.askedPrompt)
                                        EventLog.add("slack_send: the user named several channels and the model picked another: asked which one")
                                        let choice = named.joined(separator: " or ")
                                        outcome = AgentToolsCore.ToolOutcome(
                                            forModel: "Not done: no message was sent. Ask the user which channel it goes to: \(choice).",
                                            shown: "💬 Not sent. Which Slack channel: \(choice)?", needsAnswer: true)
                                    }
                                } else {
                                    outcome = .refused(SlackCore.Failure.disabled.rawValue)
                                }
                            } else if call.name == CallCore.tool, room == nil, !faceToFace {
                                outcome = self.afterTurn != nil ? .refused("the app makes the call; write only the words to say")
                                    : self.agentRunner.proposeCall(call, userText: self.askedPrompt)
                            } else if PendantHIDCore.handles(call.name) {
                                outcome = (room == nil && !faceToFace && PendantHIDBridge.isAvailable)
                                    ? self.agentRunner.pendantControl(call)
                                    : .refused("Pendant is not connected in this chat.")
                            } else {
                                outcome = self.messageRefusal(call) ?? AgentToolsCore.addedBefore(call, request: self.askedPrompt, notes: self.messages.filter { $0.role == .note }.map(\.text)) ?? self.agentRunner.execute(call)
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
                            // A calendar request the model would not write as a call: the app adds the event from
                            // the chat's last answer that names a day and a time, when the request means that one.
                            if self.askedTool == "add_event",
                               let args = MailDates.chatEvent(for: self.askedPrompt, answers: self.messages.reversed().filter { $0.role == .assistant }.map(\.text), now: Date()) {
                                EventLog.add("the request needs add_event and the model wrote none twice: the app took the event from the chat")
                                let call = AgentToolsCore.Call(name: "add_event", args: args)
                                let outcome = AgentToolsCore.addedBefore(call, request: self.askedPrompt, notes: self.messages.filter { $0.role == .note }.map(\.text)) ?? self.agentRunner.execute(call)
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
                        if claimed { followUpPrompt = AgentToolsCore.nudge }
                    } else if claimed {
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
                    let cutOff = CanvasCore.isCutOff(self.messages[index].text)
                    // Stopped in the middle, the half stays in the chat and the page that was open stays open.
                    if !(stopped && cutOff) {
                        self.onAssistantPiece?("\n" + Self.pageReadyLine)
                        if cutOff {
                            self.messages.append(ChatMessage(role: .note, text: "The page was cut off at the reply limit, "
                                + "so it may not run. Ask for a simpler version."))
                        }
                        self.canvasPage = CanvasPage(html: page, prompt: self.pagePrompt(before: index))
                    }
                } else if HologramCore.offered, canvasTurn, stats.rc == 0, index < self.messages.count {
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
                let retry = (hiddenUserTurn || image != nil) ? nil : (shownText == nil ? question : nil)
                let leftNote = flag.leftApp ? ChatMessage(role: .note, text: "Stopped because you left the app.", retryPrompt: retry, retryCanvas: canvasChoice) : nil
                if stopped, stats.rc == 0 { self.messages.append(leftNote ?? ChatMessage(role: .note, text: "Stopped.")) }
                if loopCut, stats.rc == 0, room == nil, webCalls.isEmpty, followUpPrompt == nil {
                    self.messages.append(ChatMessage(role: .note, text: "⚠️ The answer started to repeat itself, so it was stopped."))
                }
                if stats.rc != 0 {
                    if index < self.messages.count, self.messages[index].text.isEmpty {
                        self.messages.remove(at: index)
                    }
                    if let turn = document, stats.errorName == "ContextFull", turn.maxTokens >= 256, index >= 1 {
                        // More tokens than estimated: the same question with less of the document. The engine says so
                        // before it reads anything, so another try costs no time.
                        EventLog.add("document did not fit: sent again with three quarters of it")
                        self.messages.remove(at: index - 1)
                        self.turnStartAnnounced = true
                        self.runDocumentTurn(DocumentTurn(doc: turn.doc, question: turn.question, maxTokens: turn.maxTokens * 3 / 4))
                        return
                    }
                    if restartEngine {
                        self.messages.append(leftNote ?? ChatMessage(
                            role: .note,
                            text: "error: \(stats.errorName). The model restarts by itself and is given the earlier messages of this chat again with your next one.",
                            retryPrompt: retry, retryCanvas: canvasChoice))
                    } else if stats.errorName == "ContextFull", !contextRetry, !hiddenUserTurn, depth == 0, pageChange == nil,
                              shownText == nil || appRan, image == nil, index >= 1 {
                        // Full: keep the newest part of the chat and ask the same question again, once. After the
                        // app's own search the question is already on screen and the result goes along again.
                        if shownText == nil { self.messages.remove(at: index - 1) }
                        self.keepNewestContext(eng)
                        self.appRanTool = appRan
                        self.canvasNext = canvasChoice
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
                            ? pageChange != nil ? "This page is too long for the model to change. Ask for a simpler version." : "This question does not fit in the model's memory (\(self.activeContextTokens) tokens), even with "
                              + "the earlier chat left out: shorten it, or start a new chat."
                            : "error: \(stats.errorName)"
                        self.messages.append(ChatMessage(role: .note, text: why))
                    }
                }
                // The document goes back to the message box, to be sent again.
                if stats.rc != 0 || leftNote != nil, let turn = document, self.attachedDocument == nil, self.attachedImage == nil {
                    self.attachedDocument = turn.doc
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
                        if !repairing, self.contextUsed + ChatArchive.tokens(correction) + replyBudget + 64 <= self.activeContextTokens {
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
                    let run = ToolsRun()
                    self.toolsRun = run
                    Task { @MainActor in
                        var feedback = modelFeedback
                        for call in webCalls {
                            if AgentToolsCore.readsPrivate(call.name) { self.turnReadPrivate = true }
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
                                outcome = await self.agentRunner.webSearch(call, privateChat: room == nil && !faceToFace)
                            }
                            if usesSlack && self.slackTurn != slackRequest { return }
                            guard self.toolsRun?.id == run.id else { return }   // Stop was tapped meanwhile
                            self.messages.append(ChatMessage(role: .note, text: outcome.shown))
                            feedback.append("[\(call.name)] \(outcome.forModel)")
                        }
                        self.toolsRun = nil
                        self.runTurn(prompt: "[Tool result]\n" + feedback.joined(separator: "\n"),
                                     hiddenUserTurn: true, depth: depth + 1)
                    }
                    return
                }
                if !faceToFaceCalls.isEmpty, let room {
                    let run = ToolsRun(room: room)
                    self.toolsRun = run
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
                            guard self.toolsRun?.id == run.id else { return }   // Stop was tapped meanwhile
                            EventLog.add("face to face: tool \(call.name)")
                            self.messages.append(ChatMessage(role: .note, text: outcome.shown))
                            feedback.append("[\(call.name)] \(outcome.forModel)")
                        }
                        self.toolsRun = nil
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

                if pageChange != nil, !restartEngine { self.givePageBack(eng) }
                self.phase = .ready
                self.onAssistantDone?()
                // By its id: a reply that was only a tool call is gone, and a tool's note stands in its place.
                let answer = stats.rc == 0 && !stopped ? self.messages.last(where: { $0.id == replyID })?.text : nil
                if let after = self.afterTurn {
                    self.afterTurn = nil
                    after(answer.flatMap { CallWords.clean($0).isEmpty ? nil : $0 })
                } else if let answer, room == nil, !faceToFace {
                    CallTalk.shared.offer(answer)   // only while a call from here is on; said on a tap
                }
                room?(roomReply)
                if restartEngine {
                    EventLog.add("engine error \(stats.errorName): loading the model again")
                    self.reload()
                    return
                }
                self.onLocalAPIReady?()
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
            EventLog.add("stop tapped while the app looked something up")
            onLocalAPIStopped?()
            // After the tap is done with, as at the end of a turn: the voice and Room talk wait for this.
            DispatchQueue.main.async { self.onAssistantDone?() }
            return true
        }
        if afterTurn != nil { callStopped = true }
        if let run = toolsRun {
            toolsRun = nil
            messages.append(ChatMessage(role: .note, text: "Stopped."))
            phase = .ready
            status = ""
            EventLog.add("stop tapped while the model's tools ran")
            onLocalAPIStopped?()
            // After the tap is done with, as at the end of a turn: the voice and Room talk wait for these.
            DispatchQueue.main.async {
                self.onAssistantDone?()
                let after = self.afterTurn
                self.afterTurn = nil
                after?(nil)
                run.room?(nil)
            }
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
        onLocalAPIStopped?()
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
    /// also stops it. `done` gets the answer and whether it was stopped on this phone, and runs on the main thread, once the next request can start.
    func serveAPI(prompt: String, systemPrompt: String? = nil, fallbackPrompt: String? = nil,
                  maxTokens: Int, temperature: Float,
                  onPiece: @escaping (String) -> Bool,
                  done: @escaping (TurnStats, String, Bool) -> Void) -> APIRefusal? {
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
        let mayThink = selectedModel.isPlain   // see Thoughts
        queue.async {
            self.waitUntilBack()
            flag.begun = true
            var raw = "", growth = Thoughts.Growth()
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
                        raw += piece
                        return onPiece(mayThink ? growth.add(piece) : piece) || flag.isStopped
                    }
                    if mayThink { _ = onPiece(growth.end()) }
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
                        raw += piece
                        return onPiece(mayThink ? growth.add(piece) : piece) || flag.isStopped
                    }
                    if mayThink { _ = onPiece(growth.end()) }
                }
            } catch {
                Qwen4Engine.apiSystemPrompt = nil
                Qwen4Engine.plainSystemPrompt = false
                stats = TurnStats(rc: -1, errorName: error.localizedDescription)
            }
            let stopped = flag.isStopped
            // Reset without re-priming phone tools so the cached API prefix snapshot stays warm for the next request.
            let resetOK = (try? eng.reset()) != nil
            let result = stats, text = mayThink ? Thoughts.answer(raw, finished: true) : raw
            let endedCleanly = (result.rc == 0 && !stopped)
            DispatchQueue.main.async {
                if !self.messages.isEmpty { self.pendingRecap = ChatArchive.recap(self.archivedMessages, maxTokens: 900) }
                self.contextUsed = 0
                self.stopFlag = nil
                self.servingLocalAPI = false
                self.phase = resetOK ? .ready : .failed("The engine did not restart after a local API request.")
                self.status = shownBefore
                EventLog.add("local API reply, rc \(result.rc) \(result.errorName), \(result.generatedTokens) tok"
                    + String(format: " %.1f tok/s", result.decodeTokPerSec))
                done(result, text, stopped)
                self.onLocalAPIReady?()
                if resetOK && useSystemPrompt {
                    self.reprimeTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(60))
                        guard !Task.isCancelled, let self, self.phase == .ready, let eng = self.engine else { return }
                        self.queue.async { if (try? eng.reset()) != nil { self.primeNow(eng) } }
                    }
                }
            }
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
