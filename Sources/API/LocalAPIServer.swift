import Foundation
import Network
import Security
import UIKit

/// Opt-in, off by default: an OpenAI-compatible API on this iPhone's Wi-Fi, for other devices on the same network.
/// GET /v1/models and POST /v1/chat/completions (streamed or not), each with `Authorization: Bearer <key>`.
/// Only callers with a local address are answered (LocalAPICore.mayCall), cellular is never used, one request runs at
/// a time, and the app has to be open: iOS stops the listener when the app goes to the background.
@MainActor
final class LocalAPIServer: ObservableObject {
    static let port: UInt16 = 8080
    private static let enabledKey = "tf.localAPI.enabled"
    private static let serverModeKey = "tf.localAPI.serverMode"
    private static let tailscaleKey = "tf.localAPI.tailscale"

    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: LocalAPIServer.enabledKey)
    @Published private(set) var listening = false
    @Published private(set) var problem: String?
    @Published private(set) var key: String = KeychainKey.load() ?? ""
    @Published private(set) var served = 0
    @Published private(set) var lastCaller: String?
    /// Server mode: while the API is on and the iPhone is charging, the screen stays awake so iOS keeps the app (and the
    /// listener) running. iOS stops a listener in the background, so the app has to stay open on the charger.
    @Published private(set) var serverMode = UserDefaults.standard.bool(forKey: LocalAPIServer.serverModeKey)
    /// Also answer the user's own devices on Tailscale, away from home (off by default; the key is still needed).
    @Published private(set) var allowTailscale = UserDefaults.standard.bool(forKey: LocalAPIServer.tailscaleKey)
    @Published private(set) var charging = false
    @Published private(set) var lastTokensPerSecond: Double = 0
    private var active = false
    private var batteryObserver: NSObjectProtocol?

    weak var chat: ChatSession?
    /// The name callers see: the model that answers.
    var modelID: String {
        let family = chat?.selectedModel ?? .qwen4
        return family == .qwen4 ? "qwen4-35b-a3b" : family.rawValue
    }
    var ownerBusy: (() -> Bool)?
    @Published private var owner = LocalAPICore.OwnerLine()
    /// The owner's message waits for the end of another device's answer.
    var ownerIsNext: Bool { owner.isNext }
    private var lastAPIFinish: Date = .distantPast
    private var pendingDrainTask: Task<Void, Never>?
    private var listener: NWListener?
    private let net = DispatchQueue(label: "tensorfold.localapi")
    private var pendingQueue = LocalAPICore.RequestQueue<QueuedCall>(maxDepth: 8)
    private let metrics = LocalAPICore.MetricsCounters(startedAtUptime: ProcessInfo.processInfo.systemUptime)
    private static let queueTimeout: TimeInterval = 60
    private static let busyMessage = "The model is answering another question. Try again in a moment."
    private static let keyChangedMessage = "The API key changed. Send the new key from LocalFrontier > Connect."

    func setEnabled(_ on: Bool) {
        let changed = enabled != on
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { start() } else { stop() }
        updateIdleTimer()
        if changed, PrefixCache.isSupported, let chat,
           chat.selectedModel.isQwen4, chat.phase == .ready, chat.messages.isEmpty {
            chat.reload()
        }
    }

    func setAllowTailscale(_ on: Bool) {
        allowTailscale = on
        UserDefaults.standard.set(on, forKey: Self.tailscaleKey)
    }

    func setServerMode(_ on: Bool) {
        serverMode = on
        UserDefaults.standard.set(on, forKey: Self.serverModeKey)
        updateIdleTimer()
    }

    /// The thermal state at which the API stops answering until the phone cools down (3, critical: our iPhone rule).
    static var tooHot: Bool { ProcessInfo.processInfo.thermalState == .critical }
    private static var hotMessage: String { "The \(ThisDevice.name) is too hot. Try again when it has cooled down." }

    private func watchBattery() {
        guard batteryObserver == nil else { return }
        UIDevice.current.isBatteryMonitoringEnabled = true
        batteryObserver = NotificationCenter.default.addObserver(forName: UIDevice.batteryStateDidChangeNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateIdleTimer() }
        }
    }

    /// The one that decides about the screen, for a view that needed it on for a while.
    static weak var current: LocalAPIServer?

    /// Keeps the screen awake only while Server mode and the API are on, the app is in front and the phone charges.
    /// Also called by the pendant's live view when it no longer needs the screen.
    func updateIdleTimer() {
        Self.current = self
        watchBattery()
        let state = UIDevice.current.batteryState
        charging = state == .charging || state == .full
        UIApplication.shared.isIdleTimerDisabled = enabled && serverMode && active && charging
    }

    /// A new key; callers using the old one are refused from now on.
    func newKey() {
        key = LocalAPICore.newKey()
        KeychainKey.save(key)
        for item in pendingQueue.drainAll() {
            if item.call.gone.isSet {
                metrics.recordRequest(outcome: .cancelled)
            } else {
                metrics.recordRequest(outcome: .error)
                item.call.finish(LocalAPICore.error(status: 401, Self.keyChangedMessage, type: "authentication_error"))
            }
        }
    }

    /// Called when the app becomes active or goes to the background.
    func sceneActive(_ active: Bool) {
        self.active = active
        if active && enabled {
            start()
        } else if !active {
            chat?.cancelIdleReprime()
            stop()
        }
        updateIdleTimer()
    }

    var address: String? { WiFiAddress.current().map { "http://\($0):\(Self.port)/v1" } }
    /// The address for devices on Tailscale, or nil when Tailscale is not running on this phone.
    var tailscaleAddress: String? { TailscaleAddress.current().first.map { "http://\($0):\(Self.port)/v1" } }

    func start() {
        guard listener == nil else { return }
        if key.isEmpty {
            // Started while the phone was locked, the app could not read its key: that one stays.
            key = KeychainKey.load() ?? ""
            if key.isEmpty {
                guard KeychainKey.isMissing else { return }
                newKey()
            }
        }
        bindReadyHook()
        problem = nil
        do {
            let params = NWParameters.tcp
            params.prohibitedInterfaceTypes = [.cellular]
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.port)!)
            l.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in self?.listenerState(state) }
            }
            l.newConnectionHandler = { [weak self] conn in
                Task { @MainActor in self?.accept(conn) }
            }
            l.start(queue: net)
            listener = l
        } catch {
            problem = "Could not open port \(Self.port): \(error.localizedDescription)"
        }
    }

    func stop() {
        pendingDrainTask?.cancel()
        pendingDrainTask = nil
        listener?.cancel()
        listener = nil
        listening = false
        for item in pendingQueue.drainAll() {
            if item.call.gone.isSet {
                metrics.recordRequest(outcome: .cancelled)
            } else {
                metrics.recordRequest(outcome: .error)
                item.call.finish(LocalAPICore.error(status: 503, "The Local API stopped.", type: "server_error"))
            }
        }
    }

    private static var now: TimeInterval { Date().timeIntervalSinceReferenceDate }

    func noteOwnerTyping(_ hasText: Bool) {
        owner.typed(hasText: hasText, now: Self.now)
        if hasText && !pendingQueue.isEmpty { scheduleDrain(delay: LocalAPICore.OwnerLine.typingHold) }
    }

    /// Send was tapped while another device is answered. `ownerSent` when it was sent, or cannot be.
    func ownerSendsNext() { owner.sendNext() }
    func ownerSent() { owner.sentOrDropped() }

    private var ownerHolding: Bool { owner.holds(now: Self.now, talking: ownerBusy?() == true) }

    private func bindReadyHook() {
        chat?.onLocalAPIReady = { [weak self] in
            guard let self else { return }
            self.scheduleDrain(delay: self.owner.turnEnded(now: Self.now))
        }
        chat?.onLocalAPIStopped = { [weak self] in
            guard let self else { return }
            self.scheduleDrain(delay: self.owner.stopTapped(now: Self.now))
        }
    }

    private func scheduleDrain(delay: TimeInterval) {
        pendingDrainTask?.cancel()
        pendingDrainTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.drainQueue()
        }
    }

    private func drainQueue() {
        switch LocalAPICore.lineStep(failed: chat?.phase.isFailure ?? true, ready: chat?.phase == .ready,
                                     tooHot: Self.tooHot ? Self.hotMessage : nil, ownerHolds: ownerHolding) {
        case .refuse(let why):
            for item in pendingQueue.drainAll() {
                if item.call.gone.isSet {
                    metrics.recordRequest(outcome: .cancelled)
                } else {
                    metrics.recordRequest(outcome: .error)
                    item.call.finish(LocalAPICore.error(status: 503, why, type: "server_error"))
                }
            }
            return
        case .wait(let seconds):
            expireQueued()
            if !pendingQueue.isEmpty { scheduleDrain(delay: seconds) }
            return
        case .answerNext: break
        }
        guard let chat else { return }
        let now = Self.now
        while let next = pendingQueue.popNext(
            now: now,
            maxWait: Self.queueTimeout,
            isCancelled: { $0.call.gone.isSet },
            onExpired: {
                $0.call.inQueue = false
                self.metrics.recordRequest(outcome: .error)
                $0.call.finish(LocalAPICore.error(status: 503, Self.busyMessage, type: "server_error"))
            },
            onCancelled: {
                $0.call.inQueue = false
                self.metrics.recordRequest(outcome: .cancelled)
            }
        ) {
            next.call.inQueue = false
            if next.authKey != key {
                metrics.recordRequest(outcome: .error)
                next.call.finish(LocalAPICore.error(status: 401, Self.keyChangedMessage, type: "authentication_error"))
                continue
            }
            // Asked again: a model that was loading when the request came is known only now.
            if let problem = LocalAPICore.toolsProblem(next.parsed, blocked: chat.callerToolsBlocked) {
                metrics.recordRequest(outcome: .error)
                next.call.finish(LocalAPICore.error(status: 400, problem))
                continue
            }
            let refusal = startCompletion(next.parsed, next.call, created: next.created, chat: chat)
            if refusal == .busy {
                next.call.inQueue = true
                if !pendingQueue.enqueue(
                    next,
                    now: now,
                    isCancelled: { $0.call.gone.isSet },
                    onCancelled: {
                        $0.call.inQueue = false
                        self.metrics.recordRequest(outcome: .cancelled)
                    }
                ) {
                    next.call.inQueue = false
                    metrics.recordRequest(outcome: .error)
                    next.call.finish(LocalAPICore.error(status: 503, Self.busyMessage, type: "server_error"))
                }
                break
            } else if refusal == .notReady {
                metrics.recordRequest(outcome: .error)
                next.call.finish(LocalAPICore.error(status: 503, LocalAPICore.notReadyMessage,
                                                    type: "server_error"))
                continue
            }
            break
        }
    }

    private func expireQueued() {
        pendingQueue.expireStale(
            now: Date().timeIntervalSinceReferenceDate,
            maxWait: Self.queueTimeout,
            isCancelled: { $0.call.gone.isSet },
            onExpired: {
                $0.call.inQueue = false
                self.metrics.recordRequest(outcome: .error)
                $0.call.finish(LocalAPICore.error(status: 503, Self.busyMessage, type: "server_error"))
            },
            onCancelled: {
                $0.call.inQueue = false
                self.metrics.recordRequest(outcome: .cancelled)
            }
        )
    }

    private func listenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            listening = true
            problem = nil
            EventLog.add("local API listening on port \(Self.port)")
        case .failed(let error):
            listening = false
            problem = "Stopped: \(error.localizedDescription)"
            listener?.cancel()
            listener = nil
        case .waiting(let error):
            problem = "Waiting: \(error.localizedDescription)"
        case .cancelled:
            listening = false
        default:
            break
        }
    }

    // MARK: One connection, one request

    private func accept(_ conn: NWConnection) {
        let host = Self.host(of: conn.endpoint)
        // A Tailscale caller only with Allow Tailscale on and Tailscale running on this phone: a carrier's 100.64
        // address on mobile data is not the user's own device.
        let tailnet = host.map { allowTailscale && LocalAPICore.isTailscale($0) && !TailscaleAddress.current().isEmpty } ?? false
        guard let host, LocalAPICore.mayCall(host, tailnet: tailnet) else {
            EventLog.add("local API refused a caller that is not on the local network or Tailscale")
            conn.cancel()
            return
        }
        let call = APICall(conn: conn, host: host)
        conn.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled: call.gone.set()
            default: break
            }
        }
        conn.start(queue: net)
        net.asyncAfter(deadline: .now() + 15) { if !call.started { conn.cancel() } }
        receive(call, buffer: Data())
    }

    private nonisolated func receive(_ call: APICall, buffer: Data) {
        call.conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            switch LocalAPICore.parse(buf) {
            case .incomplete:
                if isComplete || error != nil { call.conn.cancel() } else { self.receive(call, buffer: buf) }
            case .bad(let why):
                call.started = true
                call.finish(LocalAPICore.error(status: why == "body too large" ? 413 : 400, why))
            case .request(let req):
                call.started = true
                call.requestComplete = isComplete
                Task { @MainActor in self.handle(req, call) }
            }
        }
    }

    /// Notices a caller that hangs up, waiting in the queue or while the answer is written. Not one that had already closed
    /// its sending side with the request: it still reads the answer.
    private func watch(_ call: APICall) {
        guard !call.requestComplete, !call.watched else { return }
        call.watched = true
        call.watchForHangUp { [weak self] in Task { @MainActor in self?.expireQueued() } }
    }

    private func handle(_ req: LocalAPICore.Request, _ call: APICall) {
        if req.path == "/" || req.path == "/health" {
            return call.finish(LocalAPICore.response(status: 200, json: ["status": "ok"]))
        }
        if req.path == "/metrics" {
            return call.finish(LocalAPICore.metricsResponse(method: req.method) {
                let fp = EngineMemory.footprint()
                let avail = EngineMemory.availableBytes()
                let phase = chat?.phase
                let loaded = phase == .ready || phase == .generating
                let running = phase == .generating ? 1 : 0
                return metrics.snapshot(
                    modelID: chat == nil ? nil : modelID,
                    modelLoaded: loaded,
                    requestsRunning: running,
                    requestsWaiting: pendingQueue.liveCount(isCancelled: { $0.call.gone.isSet }),
                    uptimeNow: ProcessInfo.processInfo.systemUptime,
                    deviceMemoryBytes: fp.now > 0 ? fp.now : nil,
                    deviceMemoryPeakBytes: fp.peak > 0 ? fp.peak : nil,
                    memoryAvailableBytes: avail > 0 ? avail : nil,
                    thermalState: ProcessInfo.processInfo.thermalState.rawValue
                )
            })
        }
        guard LocalAPICore.authorized(req, key: key) else {
            return call.finish(LocalAPICore.error(status: 401, "Send the key from LocalFrontier > Connect as Authorization: Bearer <key>.",
                                                  type: "authentication_error"))
        }
        let created = Int(Date().timeIntervalSince1970)
        switch (req.method, req.path) {
        case ("GET", "/v1/models"):
            call.finish(LocalAPICore.response(status: 200, json: LocalAPICore.models(
                created: created, model: modelID, contextWindow: chat?.activeContextTokens ?? ChatSession.contextTokens,
                tools: chat?.callerToolsBlocked != true)))
        case ("POST", "/v1/chat/completions"):
            chatCompletion(req, call, created: created)
        case (_, "/v1/models"), (_, "/v1/chat/completions"):
            call.finish(LocalAPICore.error(status: 405, "Method not allowed."))
        default:
            call.finish(LocalAPICore.error(status: 404, "Not found. This API has GET /v1/models and POST /v1/chat/completions."))
        }
    }

    private func chatCompletion(_ req: LocalAPICore.Request, _ call: APICall, created: Int) {
        let parsed: LocalAPICore.ChatRequest
        switch LocalAPICore.chatRequest(req.body) {
        case .failure(let e): return call.finish(LocalAPICore.error(status: 400, e.message))
        case .success(let r): parsed = r
        }
        guard let chat else {
            metrics.recordRequest(outcome: .error)
            return call.finish(LocalAPICore.error(status: 503, "The model is not loaded.", type: "server_error"))
        }
        bindReadyHook()
        if let problem = LocalAPICore.toolsProblem(parsed, blocked: chat.callerToolsBlocked) {
            return call.finish(LocalAPICore.error(status: 400, problem))
        }
        if Self.tooHot {
            metrics.recordRequest(outcome: .error)
            return call.finish(LocalAPICore.error(status: 503, Self.hotMessage, type: "server_error"))
        }
        let now = Date().timeIntervalSinceReferenceDate
        let sinceLastFinish = Date().timeIntervalSince(lastAPIFinish)
        let turnYield = LocalAPICore.OwnerLine.turnYield
        let inYieldWindow = sinceLastFinish < turnYield
        if pendingQueue.isEmpty && !ownerHolding && !inYieldWindow {
            let refusal = startCompletion(parsed, call, created: created, chat: chat)
            guard let refusal else { return }
            if refusal == .notReady {
                metrics.recordRequest(outcome: .error)
                return call.finish(LocalAPICore.error(status: 503, LocalAPICore.notReadyMessage,
                                               type: "server_error"))
            }
        } else if chat.phase.isFailure {
            metrics.recordRequest(outcome: .error)
            return call.finish(LocalAPICore.error(status: 503, LocalAPICore.notReadyMessage,
                                           type: "server_error"))
        }
        call.inQueue = true
        guard pendingQueue.enqueue(
            QueuedCall(parsed: parsed, call: call, created: created, authKey: key),
            now: now,
            isCancelled: { $0.call.gone.isSet },
            onCancelled: {
                $0.call.inQueue = false
                self.metrics.recordRequest(outcome: .cancelled)
            }
        ) else {
            call.inQueue = false
            metrics.recordRequest(outcome: .error)
            return call.finish(LocalAPICore.error(status: 503, Self.busyMessage, type: "server_error"))
        }
        watch(call)
        if ownerHolding {
            scheduleDrain(delay: 0.5)
        } else if inYieldWindow {
            scheduleDrain(delay: max(0.01, turnYield - sinceLastFinish))
        } else {
            scheduleDrain(delay: 1)   // the end of the running turn comes sooner; this is for the ends that say nothing
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.queueTimeout))
            self?.expireQueued()
        }
    }

    private func startCompletion(_ parsed: LocalAPICore.ChatRequest, _ call: APICall, created: Int,
                                 chat: ChatSession) -> ChatSession.APIRefusal? {
        let id = "chatcmpl-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(24)
        let stream = parsed.stream
        let streamSender = StreamSender(call: call)
        let model = modelID
        let roleSent = Latch()
        let stoppedForToolResult = Latch()
        let streamFilter = StreamFilterBox(tools: parsed.tools, toolChoice: parsed.toolChoice)
        let trackTools = !parsed.tools.isEmpty && parsed.toolChoice != .none
        let contextWindow = chat.activeContextTokens   // 16K when extended context is on
        let split = LocalAPICore.splitPrompt(for: parsed.messages, tools: parsed.tools, toolChoice: parsed.toolChoice)
        let fallback = LocalAPICore.prompt(for: parsed.messages, tools: parsed.tools, toolChoice: parsed.toolChoice)
        let metrics = self.metrics
        let refusal = chat.serveAPI(
            prompt: split.userPrompt,
            systemPrompt: split.systemPrefix,
            fallbackPrompt: fallback,
            maxTokens: parsed.maxTokens,
            temperature: parsed.temperature,
            onPiece: { piece in
                if stream || trackTools {
                    let events = streamFilter.push(piece)
                    if stream && events.isEmpty {
                        streamSender.send(LocalAPICore.keepAlive)   // a failed send is how a caller who left is noticed
                    } else if stream {
                        var payload = Data()
                        if !roleSent.isSet {
                            roleSent.set()
                            payload += LocalAPICore.event(LocalAPICore.roleChunk(id: String(id), created: created, model: model))
                        }
                        payload += LocalAPICore.sseData(for: events, id: String(id), created: created, model: model)
                        streamSender.send(payload)
                    }
                    if streamFilter.shouldStopGeneration {
                        stoppedForToolResult.set()
                        return true
                    }
                }
                return call.gone.isSet
            },
            done: { stats, text, stopped in
                Task { @MainActor [weak self] in self?.lastAPIFinish = Date() }
                guard !call.gone.isSet else {
                    metrics.recordRequest(
                        outcome: .cancelled,
                        promptTokens: stats.promptTokens,
                        generatedTokens: stats.generatedTokens,
                        decodeTokPerSec: stats.decodeTokPerSec,
                        prefillTokPerSec: stats.prefillTokPerSec
                    )
                    return call.conn.cancel()   // nobody is left to answer
                }
                switch LocalAPICore.ending(rc: stats.rc, stopped: stopped, tokens: stats.generatedTokens, maxTokens: parsed.maxTokens,
                                            contextTokens: stats.contextTokens, contextWindow: contextWindow) {
                case .failed:
                    metrics.recordRequest(
                        outcome: .error,
                        promptTokens: stats.promptTokens,
                        generatedTokens: stats.generatedTokens,
                        decodeTokPerSec: stats.decodeTokPerSec,
                        prefillTokPerSec: stats.prefillTokPerSec
                    )
                    let body = LocalAPICore.error(status: 500, "The model stopped with an error: \(stats.errorName)", type: "server_error")
                    if stream { streamSender.finish(LocalAPICore.event(["error": ["message": stats.errorName, "type": "server_error"]]) + LocalAPICore.doneEvent) }
                    else { call.finish(body) }
                    return
                case .cut:
                    metrics.recordRequest(
                        outcome: .cancelled,
                        promptTokens: stats.promptTokens,
                        generatedTokens: stats.generatedTokens,
                        decodeTokPerSec: stats.decodeTokPerSec,
                        prefillTokPerSec: stats.prefillTokPerSec
                    )
                    let message = "The answer was interrupted on the phone. Try again."
                    if stream { streamSender.finish(LocalAPICore.event(["error": ["message": message, "type": "server_error"]]) + LocalAPICore.doneEvent) }
                    else { call.finish(LocalAPICore.error(status: 503, message, type: "server_error")) }
                    return
                case .finished(let finish):
                    metrics.recordRequest(
                        outcome: .ok,
                        promptTokens: stats.promptTokens,
                        generatedTokens: stats.generatedTokens,
                        decodeTokPerSec: stats.decodeTokPerSec,
                        prefillTokPerSec: stats.prefillTokPerSec
                    )
                    let allowRepair = finish == "stop" && !stopped && !stoppedForToolResult.isSet   // a reply that was cut is not completed for the model
                    if stream {
                        let tail = streamFilter.finish(defaultFinish: finish, allowRepair: allowRepair)
                        var payload = Data()
                        if !roleSent.isSet {
                            roleSent.set()
                            payload += LocalAPICore.event(LocalAPICore.roleChunk(id: String(id), created: created, model: model))
                        }
                        payload += LocalAPICore.sseData(for: tail, id: String(id), created: created, model: model) + LocalAPICore.doneEvent
                        streamSender.finish(payload)
                    } else {
                        let parsedReply = LocalAPICore.parseToolCalls(from: text, tools: parsed.tools,
                                                                      toolChoice: parsed.toolChoice, allowRepair: allowRepair)
                        let safeText = (trackTools && parsedReply.toolCalls.isEmpty)
                            ? LocalAPICore.stripLeakedToolMarkup(parsedReply.text)
                            : parsedReply.text
                        call.finish(LocalAPICore.response(status: 200, json: LocalAPICore.completion(
                            id: String(id), created: created, model: model, text: safeText, toolCalls: parsedReply.toolCalls,
                            finish: finish, promptTokens: stats.promptTokens, completionTokens: stats.generatedTokens)))
                    }
                }
                Task { @MainActor [weak self] in
                    self?.served += 1
                    self?.lastCaller = call.host
                    if stats.decodeTokPerSec.isFinite && stats.decodeTokPerSec > 0 { self?.lastTokensPerSecond = stats.decodeTokPerSec }
                }
            })
        if refusal == nil {
            if stream { streamSender.sendHeadIfNeeded() }
            watch(call)
        }
        return refusal
    }

    private static func host(of endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let a): return "\(a)"
        case .ipv6(let a): return "\(a)"
        case .name(let n, _): return n
        @unknown default: return nil
        }
    }
}

private struct QueuedCall {
    let parsed: LocalAPICore.ChatRequest
    let call: APICall
    let created: Int
    let authKey: String
}

/// Ensures SSE HTTP response headers are emitted once and strictly ordered before any chunk or terminal frame.
private final class StreamSender: @unchecked Sendable {
    private let lock = NSLock()
    private let call: APICall
    private var headSent = false

    init(call: APICall) { self.call = call }

    func sendHeadIfNeeded() {
        lock.lock(); defer { lock.unlock() }
        guard !headSent else { return }
        headSent = true
        call.send(LocalAPICore.streamHead)
    }

    func send(_ payload: Data) {
        lock.lock(); defer { lock.unlock() }
        if !headSent {
            headSent = true
            call.send(LocalAPICore.streamHead + payload)
        } else {
            call.send(payload)
        }
    }

    func finish(_ payload: Data) {
        lock.lock(); defer { lock.unlock() }
        if !headSent {
            headSent = true
            call.finish(LocalAPICore.streamHead + payload)
        } else {
            call.finish(payload)
        }
    }
}

/// One caller's connection. `send` and `finish` may be called from any queue.
private final class APICall: @unchecked Sendable {
    let conn: NWConnection
    let host: String
    let gone = Latch()
    var started = false
    var requestComplete = false
    var watched = false   // main actor only
    private let qLock = NSLock()
    private var _inQueue = false
    var inQueue: Bool {
        get { qLock.lock(); defer { qLock.unlock() }; return _inQueue }
        set { qLock.lock(); _inQueue = newValue; qLock.unlock() }
    }

    init(conn: NWConnection, host: String) {
        self.conn = conn
        self.host = host
    }

    func send(_ data: Data) {
        guard !gone.isSet else { return }
        conn.send(content: data, completion: .contentProcessed { error in if error != nil { self.gone.set() } })
    }

    /// Keeps reading while the caller waits and while the answer is written: a caller that hangs up shows only there, not
    /// in the connection's state, and the phone would write the rest for nobody.
    func watchForHangUp(_ left: @escaping @Sendable () -> Void) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { _, _, isComplete, error in
            guard isComplete || error != nil else { return self.watchForHangUp(left) }
            self.gone.set()
            if self.inQueue { self.conn.cancel() }   // else the end of its answer closes it
            left()
        }
    }

    func finish(_ data: Data) {
        guard !gone.isSet else { return conn.cancel() }
        conn.send(content: data, isComplete: true, completion: .contentProcessed { _ in self.conn.cancel() })
    }
}

private final class Latch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

private final class StreamFilterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var filter: LocalAPICore.ToolStreamFilter

    init(tools: [LocalAPICore.ToolDefinition], toolChoice: LocalAPICore.ToolChoice) {
        self.filter = LocalAPICore.ToolStreamFilter(tools: tools, toolChoice: toolChoice)
    }

    var shouldStopGeneration: Bool {
        lock.lock(); defer { lock.unlock() }
        return filter.shouldStopGeneration
    }

    func push(_ piece: String) -> [LocalAPICore.ToolStreamFilter.StreamEvent] {
        lock.lock(); defer { lock.unlock() }
        return filter.push(piece)
    }

    func finish(defaultFinish: String, allowRepair: Bool) -> [LocalAPICore.ToolStreamFilter.StreamEvent] {
        lock.lock(); defer { lock.unlock() }
        return filter.finish(defaultFinish: defaultFinish, allowRepair: allowRepair)
    }
}

/// The API key, kept in the Keychain on this iPhone only (not in backups or iCloud).
private enum KeychainKey {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.localfrontier.localapi",
        kSecAttrAccount as String: "key",
    ]

    static func load() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// There is no key at all. `load` also returns nil while the phone is locked.
    static var isMissing: Bool { SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound }

    static func save(_ key: String) {
        SecItemDelete(query as CFDictionary)
        var q = query
        q[kSecValueData as String] = Data(key.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}

/// This iPhone's own Tailscale IPv4 addresses (on a VPN interface, utun), empty when Tailscale is not running.
enum TailscaleAddress {
    static func current() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var out: [String] = []
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = p {
            defer { p = ifa.pointee.ifa_next }
            guard let addr = ifa.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  String(cString: ifa.pointee.ifa_name).hasPrefix("utun") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let a = String(cString: host)
                if LocalAPICore.isTailscale(a) { out.append(a) }
            }
        }
        return out
    }
}

/// This iPhone's Wi-Fi IPv4 address (en0), for the address shown in Local API.
enum WiFiAddress {
    static func current() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = p {
            defer { p = ifa.pointee.ifa_next }
            guard let addr = ifa.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  String(cString: ifa.pointee.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }
}
