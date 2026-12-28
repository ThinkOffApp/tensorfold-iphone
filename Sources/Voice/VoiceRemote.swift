#if os(iOS) && VOICE_REMOTE
import AVFoundation
import Combine
import Foundation
import Speech
import UIKit

/// Voice control of the whole phone through the ESP32 board: listens while other apps are in front and sends spoken
/// commands to the board. Test builds only (VOICE_REMOTE=1 in scripts/build_ios.sh): it needs the audio background mode.
///
/// iOS does not let an app switch the microphone on from the background, so the engine starts here, in front, and runs
/// until the end; between two commands only the recognition request is replaced. Nothing that was heard is saved,
/// shown or logged, and what is not a command is dropped.
@MainActor
final class VoiceRemote: ObservableObject {
    static let shared = VoiceRemote()

    @Published private(set) var on = false
    @Published private(set) var note: String?

    /// The chat's own words while the app is in front: "scroll up" there scrolls the chat.
    var onChatCommand: ((String) -> Void)?
    /// Something that is no command, said with the app in front in a conversation that began at the chat's microphone.
    var onTalk: ((String) -> Void)?
    /// The guide that sets up Remote (RemoteSetupGuide): something was said that is no command. Never the words.
    var onOther: (() -> Void)?
    /// How loud the microphone was just now.
    var level: Float { feed.level }
    private var fromChat = false
    private let tick = VoiceTick()
    private let voice = RemoteVoice()
    private var speaking = false              // our own voice is on: nothing reaches the recognizer

    private static let idleSeconds = 600.0    // off after this long without a command

    /// The request the audio thread feeds; replaced between two commands.
    private final class Feed: @unchecked Sendable {
        private let lock = NSLock()
        private var request: SFSpeechAudioBufferRecognitionRequest?
        func set(_ r: SFSpeechAudioBufferRecognitionRequest?) {
            lock.lock(); let old = request; request = r; lock.unlock()
            old?.endAudio()
        }
        private var buffers = 0, fed = 0, peak: Float = 0, last: Float = 0
        func append(_ b: AVAudioPCMBuffer) {
            var sum: Float = 0
            let n = Int(b.frameLength)
            if let c = b.floatChannelData?[0], n > 0 { for i in 0..<n { sum += c[i] * c[i] } }
            let level = n > 0 ? (sum / Float(n)).squareRoot() : 0
            lock.lock()
            buffers += 1
            if request != nil { fed += 1 }
            peak = max(peak, level)
            last = level
            request?.append(b)
            lock.unlock()
        }
        /// What came from the microphone since the last call: counts and loudness only.
        func take() -> (buffers: Int, fed: Int, peak: Float, last: Float) {
            lock.lock(); defer { buffers = 0; fed = 0; peak = 0; lock.unlock() }
            return (buffers, fed, peak, last)
        }
        var level: Float { lock.lock(); defer { lock.unlock() }; return last }
        /// Built here, outside the main actor: the audio thread runs this block.
        var tap: AVAudioNodeTapBlock { { buffer, _ in self.append(buffer) } }
    }

    private let feed = Feed()
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var round = 0                     // invalidates callbacks of earlier requests
    private var heard = ""
    private var timer: Task<Void, Never>?
    private var idle: Task<Void, Never>?
    private var failures = 0                  // recognitions in a row that ended at once with an error
    private var orders: Task<Void, Never>?    // commands run one after another
    private var session = 0                   // counted up at the end: what was said before "stop listening" is not done after it
    private var opened = PendantHIDCore.RemoteFront()   // the app opened last: a browser gets text into its address bar
    private var watch: [NSObjectProtocol] = []
    private var pulse: Task<Void, Never>?
    private var words = 0                     // new texts from the recognizer since the last pulse
    private var deaf = 0                      // pulses in a row with sound but no words
    private var asked = Date()                // when the running request began

    /// Every 5 seconds: is sound coming in, and does the recognizer answer? One that went silent gets a new request;
    /// a stopped microphone is opened again (a tester's Duo, 22 Dec 2026: nothing heard for 63 seconds behind Settings).
    private func beat() {
        guard on else { return }
        let m = feed.take()
        let db = m.peak > 0 ? Int(20 * log10(m.peak)) : -99
        let state = task.map { "\($0.state.rawValue)" } ?? "none"
        let front = UIApplication.shared.applicationState == .active
        EventLog.add("voice remote: 5 s, \(m.buffers) buffers, \(m.fed) fed, peak \(db) dB, \(words) texts, task \(state), round \(round), \(front ? "front" : "behind"), engine \(engine?.isRunning == true ? "on" : "off")")
        defer { words = 0 }
        if m.buffers == 0 {
            engine?.stop()
            reopen()
            return
        }
        guard heard.isEmpty, !speaking else { return }
        deaf = db > -45 && words == 0 ? deaf + 1 : 0
        let quietNow = m.last < 0.006
        let old = Date().timeIntervalSince(asked)
        if (deaf >= 2 && quietNow) || deaf >= 3 || (old > 40 && quietNow) {
            EventLog.add("voice remote: new request, \(deaf > 0 ? "sound but no words" : "the old one was \(Int(old)) s old")")
            deaf = 0
            listen()
        }
    }

    /// A command spoken at the chat's microphone: carried out, and from here on this listens, so the next command is
    /// also heard when another app is in front (a tester, Duo, 22 Dec 2026: "it stopped listening after it went to settings").
    func takeOver(_ order: PendantHIDCore.RemoteOrder) async {
        await start()
        fromChat = on
        run(order)
    }

    private func run(_ order: PendantHIDCore.RemoteOrder) {
        let before = orders, asked = session
        orders = Task { [weak self] in
            await before?.value
            await self?.carryOut(order, asked)
        }
    }

    func start() async {
        guard !on else { return }
        fromChat = false
        note = nil
        opened.left()
        guard let r = RemoteEnglish.recognizer() ?? SpeechCapture.onDeviceRecognizer(chosen: false) else {
            note = "On-device speech recognition is not installed for your language."
            return
        }
        if let problem = await SpeechCapture.requestPermissions() { note = problem; return }
        guard !on else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers, .allowBluetoothA2DP])
            try session.setActive(true)
            try openMicrophone()
        } catch {
            closeMicrophone()
            note = "The microphone did not start: \(error.localizedDescription)"
            EventLog.add("voice remote: did not start")
            return
        }
        recognizer = r
        on = true
        UIDevice.current.isBatteryMonitoringEnabled = true
        failures = 0
        let center = NotificationCenter.default
        watch = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
                let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                Task { @MainActor in
                    if raw == AVAudioSession.InterruptionType.began.rawValue { self?.stop("another app took the microphone") }
                }
            },
            // Headphones in or out, or another app changing the sound: the engine stops and has to be opened again.
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.reopen() }
            },
            // This app is in front again, so the one opened before is not.
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.opened.left() }
            },
        ]
        EventLog.add("voice remote: on, \(r.locale.identifier)")
        listen()
        armIdle()
        _ = feed.take()
        pulse?.cancel()
        pulse = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.beat()
            }
        }
    }

    func stop(_ why: String) {
        guard on else { return }
        on = false
        session += 1
        speaking = false
        voice.cut()
        EventLog.add("voice remote: off (\(why))")
        note = "Off: \(why)."
        round += 1
        timer?.cancel()
        idle?.cancel()
        pulse?.cancel()
        task?.cancel()
        task = nil
        watch.forEach(NotificationCenter.default.removeObserver)
        watch = []
        closeMicrophone()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func openMicrophone() throws {
        let e = AVAudioEngine()
        let format = e.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "VoiceRemote", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone input is available."])
        }
        e.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format, block: feed.tap)
        engine = e
        e.prepare()
        try e.start()
    }

    private func closeMicrophone() {
        feed.set(nil)
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private func reopen() {
        guard on, let e = engine, !e.isRunning else { return }
        do {
            // The same engine, so the observer stays right; the input's format may have changed.
            e.inputNode.removeTap(onBus: 0)
            // Without an input (a call has it) the format is empty, and installTap then ends the app instead of throwing.
            let format = e.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw NSError(domain: "VoiceRemote", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone input is available."])
            }
            e.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format, block: feed.tap)
            e.prepare()
            try e.start()
            EventLog.add("voice remote: microphone opened again")
            listen()
        } catch {
            stop("the microphone was lost")
        }
    }

    /// A fresh request for the next command.
    private func listen() {
        guard on, !speaking, let recognizer else { return }
        round += 1
        let id = round
        heard = ""
        asked = Date()
        timer?.cancel()
        task?.cancel()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.contextualStrings = RemoteTap.hints + ["go home", "scroll down", "scroll up", "swipe left", "swipe right", "press enter",
                                     "open Notes", "open Settings", "open Safari", "open Chrome", "click", "type", "search for",
                                     "open Chrome and search for", "swipe up", "swipe down", "app switcher", "open notifications",
                                     "open Control Center", "go back", "open a new tab", "close tab", "reload the page", "delete that",
                                     "clear the text", "next field", "double click", "long press", "stop listening", "what time is it",
                                     "what is the date", "battery level", "volume up", "volume down", "mute", "unmute", "next song", "previous song"]
        feed.set(request)
        task = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let ended = error != nil || result?.isFinal == true
            let code = error.map { "\(($0 as NSError).domain) \(($0 as NSError).code)" }
            Task { @MainActor in self?.update(text, ended: ended, code: code, id: id) }
        }
    }

    private func update(_ text: String?, ended: Bool, code: String?, id: Int) {
        guard on, id == round else { return }
        let failed = code != nil
        if let code { EventLog.add("voice remote: recognizer ended, \(code)") }
        if let text, !text.isEmpty, text != heard {
            heard = text
            words += 1
            failures = 0
            timer?.cancel()
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(RemoteHearing.pause(after: text)))
                guard !Task.isCancelled else { return }
                self?.finish(id)
            }
        }
        guard ended else { return }
        if !heard.isEmpty { finish(id); return }
        // The recognizer gives up after a long silence: start the next one, a little later each time it fails.
        if failed { failures += 1 }
        if failures == 20 { stop("speech recognition does not answer"); return }
        round += 1
        let next = round
        let wait = min(2.0, 0.1 * Double(failures))
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, self.on, self.round == next else { return }
            self.listen()
        }
    }

    private func finish(_ id: Int) {
        guard on, id == round else { return }
        let text = heard
        listen()   // the microphone is already on the next command while this one runs
        let inFront = UIApplication.shared.applicationState == .active
        if inFront, ChatScroll.command(text) != nil, let onChatCommand { armIdle(); onChatCommand(text); return }
        let order = PendantHIDCore.remoteOrder(for: text) ?? PendantHIDCore.otherOrder(for: text, atChat: inFront && fromChat && onTalk != nil)
            ?? RemoteTapper.order(for: text, inFront: inFront, atChat: fromChat && onTalk != nil)
        // "Search for …" said to the chat is a question for it, as at its microphone. With a browser named it is not.
        if inFront, fromChat, order?.isForTheChat == true, let onTalk { onTalk(text); return }
        guard var order else {
            if inFront, fromChat, let onTalk { onTalk(text); return }
            onOther?()
            // Which command it resembled, from this fixed list, and how long it was; never the words.
            let plain = text.lowercased(), n = text.split(separator: " ").count
            let like = ["scroll", "home", "switcher", "open", "swipe", "type", "click", "enter", "pointer", "search", "stop"].first(where: plain.contains) ?? "none"
            EventLog.add("voice remote: not a command, \(n) words, like \(like)")
            if RemoteHearing.isAttempt(text) { tick.failed() }
            return
        }
        if case .answer = order, let what = RemoteSwitch.order(for: text), RemoteSwitcher.file() != nil { order = .flip(what) }
        if case .tap = order {} else { armIdle() }   // "press" and a word may be talk: it counts when a button was pressed
        tick.heard()
        if order == .stop { stop("you said stop"); return }
        run(order)
    }

    private func carryOut(_ order: PendantHIDCore.RemoteOrder, _ asked: Int) async {
        guard asked == session else { return }
        let began = Date()
        var order = order
        // In the list of open apps "tap Chrome" means the app: no app can see that list, but iOS opens one by its name.
        if case .tap(let button) = order, button.isClear, UIApplication.shared.applicationState != .active, opened.inAppList() { order = .open(button.name) }
        var outcome = "", name: String
        switch order {
        case .tool(let call), .bare(let call), .inText(let call): name = call.arg("action")
        case .open: name = "open"
        case .tap: name = "tap by name"
        case .search: name = "search"
        case .typeAndEnter: name = "type"
        case .back: name = "back"
        case .page: name = "browser key"
        case .erase: name = "delete"
        case .answer(let what):
            await say(what, asked)
            return
        case .flip(let what):
            guard let shown = await RemoteSwitcher.run(what) else {
                EventLog.add("voice remote: the shortcut is missing or did not answer")
                await say(.shortcut, asked)
                return
            }
            if shown.hasPrefix("🖱") { opened.left() } else { tick.failed() }
            note = shown
            EventLog.add("voice remote: shortcut \(shown.hasPrefix("🖱") ? "done" : "failed") in \(Int(Date().timeIntervalSince(began) * 1000)) ms")
            return
        case .stop: return
        }
        // With this app in front iOS opens Chrome with the search in its address: nothing has to be typed.
        if case .tap(let button) = order {
            guard let shown = await RemoteTapper.press(button) else { return }
            outcome = shown
            if outcome.hasPrefix("🖱") { armIdle(); opened.did(AgentToolsCore.Call(name: PendantHIDCore.toolName, args: ["action": "click"])) }
        } else if case .search(let what, let app?) = order, let shown = await openDirectly("\(app) and search for \(what)") {
            opened.opened(app)
            outcome = shown
            name += " directly"
        } else {
            let steps = opened.steps(for: order)
            if name == "type", steps.contains(.wait(PendantHIDCore.RemoteFront.barWait)) { name += " in the address bar" }
            if steps.isEmpty {
                // "Enter", said to somebody at the door: no sound for "no", and nothing on the page.
                if case .inText(let call) = order, call.arg("text") == "enter" { return }
                outcome = opened.refusal(for: order)
            }
            var launched = false
            for step in steps {
                if asked != session { return }   // switched off in the middle: the rest is not typed
                // This app came to the front, or it took too long: the next Backspace could delete something else.
                if case .erase = order, !opened.canErase() { outcome = "Stopped: another app may be in front now."; break }
                switch step {
                case .wait(let ms):
                    try? await Task.sleep(for: .milliseconds(ms))
                    continue   // it may be the first step, with no outcome yet
                case .open(let app):
                    if let shown = await openDirectly(app) {
                        outcome = shown
                        name += " directly"
                    } else {
                        outcome = await PendantHIDBridge.shared.openViaSpotlight(app)
                    }
                    if outcome.hasPrefix("🖱") { opened.opened(app) } else { opened.left() }
                    launched = true
                case .call(let call):
                    // Still in this app: the search would be typed into the chat.
                    if launched, UIApplication.shared.applicationState == .active {
                        opened.left()
                        outcome = "The browser did not open."
                    } else {
                        outcome = await PendantHIDBridge.shared.run(call, goOn: { asked == self.session }).shown
                        opened.did(call, ok: outcome.hasPrefix("🖱"))
                        if asked != session { return }   // the note says why it is off
                    }
                }
                guard outcome.hasPrefix("🖱") else { break }
            }
        }
        if case .search = order, outcome.hasPrefix("🖱") {
            outcome = "🖱 Searched in the browser"
            opened.searched()
        }
        if case .erase = order, outcome.hasPrefix("🖱") { outcome = "🖱 Deleted" }
        note = outcome
        if !outcome.hasPrefix("🖱") { tick.failed() }
        let worked = outcome.hasPrefix("🖱")   // a failure's text is one of our own or the board's, never what was said
        EventLog.add("voice remote: \(name) \(worked ? "done" : "failed") in \(Int(Date().timeIntervalSince(began) * 1000)) ms\(worked ? "" : ", " + outcome.prefix(90))")
    }

    // MARK: Answers

    /// Said aloud with the system's voice, which iOS makes without this app's GPU. The microphone's engine keeps running,
    /// since it could not be started again behind another app, but what it hears of our own voice is dropped; then a new
    /// request listens.
    private func say(_ what: PendantHIDCore.Answer, _ asked: Int) async {
        // It waited for an earlier command and the next one is being said: let it end.
        for _ in 0..<30 where on && !heard.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        guard on, asked == session else { return }
        let state = UIDevice.current.batteryState
        let battery = PendantHIDCore.Battery(level: UIDevice.current.batteryLevel, plugged: state == .charging || state == .full, full: state == .full)
        let clock24 = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") != true
        let line = PendantHIDCore.sentence(for: what, clock24: clock24, battery: battery)
        note = line
        speaking = true
        round += 1            // what the running request still answers is not used
        timer?.cancel()
        task?.cancel()
        task = nil
        heard = ""
        feed.set(nil)
        let began = Date(), said = await voice.say(line)
        guard on, asked == session else { return }
        try? await Task.sleep(for: .milliseconds(250))   // the last of it is still in the room
        guard on, asked == session else { return }
        speaking = false
        deaf = 0
        listen()
        if !said { tick.failed() }
        EventLog.add("voice remote: answer \(what.rawValue) \(said ? "said" : "not said") in \(Int(Date().timeIntervalSince(began) * 1000)) ms")
    }

    /// With this app in front iOS opens the other one directly; only behind another app the board has to do it.
    private func openDirectly(_ app: String) async -> String? {
        guard UIApplication.shared.applicationState == .active, let target = AgentToolsCore.openApp("open \(app)"),
              let url = URL(string: target.url), await UIApplication.shared.open(url) else { return nil }
        return "🖱 Opened \(target.name)"
    }

    private func armIdle() {
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.idleSeconds))
            guard !Task.isCancelled else { return }
            self?.stop("10 minutes without a command")
        }
    }
}
#endif
