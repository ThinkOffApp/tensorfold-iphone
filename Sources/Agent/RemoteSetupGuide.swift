#if os(iOS)
import Accessibility
import AVFoundation
import Combine
import CoreBluetooth
import Speech
import UIKit

/// What the guide needs from the phone and the pendant. The Simulator has a pretend one (RemoteSetupPretend).
@MainActor
protocol RemoteSetupWorld: AnyObject {
    var voiceBuild: Bool { get }
    var radio: RemoteSetup.Radio { get }
    /// Goes up with every new link, 0 while there is none.
    var link: Int { get }
    var forgotten: Bool { get set }
    /// Goes up when a link ended without a goodbye: the pendant lost its power, or is out of range.
    var silences: Int { get }
    /// iOS will ask for Bluetooth at the first connect(): only after a tap.
    var bluetoothAsked: Bool { get }
    var voice: RemoteSetup.Voice { get }
    /// How loud the microphone is now, 0 to 1.
    var level: Double { get }
    func connect()
    /// False: there is nothing to ask yet.
    func askToPair() -> Bool
    func send(_ command: String, timeout: Double) async -> PendantHIDCore.Reply?
    func startListening() async
    func stopListening()
    /// The same strokes a spoken "scroll down" gives behind another app. `press` comes just before the one that moves the
    /// page; the answer says when that one was. nil: the pendant did not take them.
    func scrollDown(_ press: () -> Void) async -> RemoteSetup.PointerCheck.Click?
    /// "Scroll down" said with this app in front comes here instead of to the chat, until `giveBackWords`; `other`:
    /// something was said that is no command.
    func borrowWords(_ heard: @escaping () -> Void, other: @escaping () -> Void)
    func giveBackWords()
    /// False: iOS did not open it.
    func open(_ action: RemoteSetup.Action) async -> Bool
}

/// Runs the guide: looks four times a second at what is known, does what needs no person, and tells RemoteSetupView which
/// row of RemoteSetup's table to show. What was seen to work is kept for this run of the app only, never saved.
@MainActor
final class RemoteSetupGuide: ObservableObject {
    static let shared = RemoteSetupGuide(world: makeWorld())

    @Published private(set) var state = RemoteSetup.State.plugIn
    @Published private(set) var done: Set<RemoteSetup.Step> = []
    /// Where the pendant's clicks landed during the check.
    @Published private(set) var landed: [CGPoint] = []
    @Published private(set) var pageUnlocked = false
    /// Goes up when the practice page should begin at its top again.
    @Published private(set) var pageStart = 0

    private(set) var facts = RemoteSetup.Facts()
    let world: RemoteSetupWorld
    private var isOpen = false
    /// "Start" was tapped in Hardware: it begins to listen by itself once everything before that is proven.
    var startWanted = false
    private var ticking: Task<Void, Never>?
    private var checking: Task<Void, Never>?
    private var probing = false
    private var starting = false

    private var openedAt = 0.0, backAt = 0.0, lookSince: Double?, nearAt: Double?, isNear = false, connectingSince: Double?, lastConnect = -10.0, tappedLook = false
    private var probedLink = 0, lastProbe = -10.0, unanswered = 0, switchedLink = 0
    private var askedAt: Double?, askedOnce = false, freshUntil = 0.0, silences = 0, forgivenUntil = 0.0
    private var openedPointer = false, touches: [RemoteSetup.PointerCheck.Touch] = [], misses = 0, doubts = 0, byHand = 0
    private var doubtUntil = 0.0, elseUntil = 0.0, frontSince = 0.0, wordsSince: Double?
    private var pageAt = 0.0, pageTouches: [Double] = []
    private var leftAt: Double?, strokeAt: Double?, provenAt: Double?, pointerLost = false
    private var watch: [NSObjectProtocol] = []

    init(world: RemoteSetupWorld) {
        self.world = world
        facts.voiceBuild = world.voiceBuild
        let center = NotificationCenter.default
        watch = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.leftAt = Self.now }
            },
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.isOpen == true { Self.markOpen(true) } }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cameBack() }
            },
        ]
    }

    static var now: Double { ProcessInfo.processInfo.systemUptime }
    private var inFront: Bool { UIApplication.shared.applicationState == .active }
    private static var finished: Bool { UserDefaults.standard.bool(forKey: finishedKey) }
    private var isFresh: Bool { RemoteSetup.isFresh(proof: provenAt, now: Self.now, left: leftAt, homeStroke: strokeAt) }

    /// The pendant's clicks go to places on the screen: beside another app's window they would land in that app.
    private var fullScreen: Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive && $0.session.role == .windowApplication }),
              let window = scene.keyWindow ?? scene.windows.first else { return false }
        let a = window.bounds.size, b = scene.screen.bounds.size
        return abs(min(a.width, a.height) - min(b.width, b.height)) < 2 && abs(max(a.width, a.height) - max(b.width, b.height)) < 2
    }

    // MARK: Open and close

    func open() {
        guard !isOpen else { return }
        isOpen = true
        Self.markOpen(true)
        openedAt = Self.now
        backAt = openedAt
        tappedLook = false
        lookSince = nil
        isNear = false
        silences = world.silences
        probedLink = 0          // what the radio says is asked again every time
        lastProbe = -10
        unanswered = 0
        askedAt = nil
        askedOnce = false
        freshUntil = 0
        openedPointer = false
        (misses, doubts, byHand) = (0, 0, 0)
        elseUntil = 0
        facts.quick = facts.voiceBuild && Self.finished
        facts.showDevices = false
        facts.pairWanted = false
        facts.pairAnswer = .none
        facts.pointer = .unknown        // iOS does not say when AssistiveTouch was switched off: checked at every opening
        facts.doubt = nil
        facts.advice = nil
        facts.english = nil
        facts.pageTouched = false
        facts.homeFailures = 0
        facts.homeByHand = false
        frontSince = Self.now
        wordsSince = nil
        borrowWords()
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        Self.markOpen(false)
        ticking?.cancel()
        checking?.cancel()
        checking = nil
        if facts.pointer == .checking { facts.pointer = .unknown }
        landed = []
        pageUnlocked = false
        startWanted = false
        world.giveBackWords()
    }

    private func borrowWords() {
        world.borrowWords({ [weak self] in self?.heardScroll() }, other: { [weak self] in self?.elseUntil = Self.now + 4 })
    }

    private static let openKey = "tf.remoteSetupOpen", finishedKey = "tf.remoteSetupFinished"

    private static func markOpen(_ open: Bool) {
        UserDefaults.standard.set(open ? Date().timeIntervalSince1970 : 0, forKey: openKey)
    }

    /// iOS closes the app when a permission is changed in Settings: the guide then comes back at the next start, for a
    /// quarter of an hour.
    static func wasInterrupted() -> Bool {
        let at = UserDefaults.standard.double(forKey: openKey)
        return at > 0 && Date().timeIntervalSince1970 - at < 900
    }

    // MARK: Four times a second

    private func tick() {
        let now = Self.now
        var f = facts
        f.radio = world.radio
        // A link that iOS promised but that never came: the pendant is not here any more.
        if world.link == 0, f.radio == .near {
            connectingSince = connectingSince ?? now
            if now - (connectingSince ?? now) > 12 { f.radio = .searching }
        } else { connectingSince = nil }
        if f.radio == .near {
            if !isNear { cameNear(now, &f) }
            nearAt = now
        }
        isNear = f.radio == .near
        f.sinceNear = nearAt.map { now - $0 }
        f.wasNear = (nearAt ?? -1) >= openedAt

        // Also while it searches: a pendant that is already the iPhone's mouse again is not found by a search that runs.
        if f.radio == .idle || f.radio == .searching, now - lastConnect > 2.5, tappedLook || world.bluetoothAsked, inFront {
            lastConnect = now
            world.connect()
        }
        // The person's time to answer iOS's Bluetooth question is no time spent looking.
        let searching = f.radio == .searching || (f.radio == .idle && world.bluetoothAsked && inFront)
        lookSince = searching ? lookSince ?? now : nil
        f.looking = f.radio == .idle && !tappedLook && !world.bluetoothAsked ? nil : now - (lookSince ?? now)

        if now < forgivenUntil { world.forgotten = false }
        f.pairingForgotten = world.forgotten
        if world.forgotten { f.paired = false; probedLink = 0 }
        f.freshPower = now < freshUntil
        // It lost its power while the question was on its way: asked again when it is back.
        if askedAt != nil, world.link == 0, world.silences != silences { f.pairWanted = true; askedAt = nil }
        if f.pairWanted, world.link > 0, world.askToPair() { f.pairWanted = false; askedAt = now }
        if askedAt != nil, !inFront { askedAt = now }    // iOS's own question is up
        f.askedToPair = askedAt.map { now - $0 }
        f.fullScreen = !inFront || fullScreen
        f.voice = f.voiceBuild ? world.voice : .notStarted
        if f.voice != .on { wordsSince = nil } else if wordsSince == nil { wordsSince = now }
        f.waitingForWords = wordsSince.map { now - $0 }
        f.heardElse = now < elseUntil
        if f.doubt != nil, now > doubtUntil { f.doubt = nil }
        if facts != f { facts = f }

        probe(now)
        if RemoteSetup.step(facts) == .pointer, facts.pointer == .unknown, facts.doubt == nil, facts.advice == nil, facts.fullScreen,
           world.link > 0, probedLink == world.link, !probing, inFront, now >= frontSince + 1 {
            checkPointer()
        }
        if startWanted, RemoteSetup.step(facts) == .listen {
            startWanted = false
            if facts.voice != .on { tap(.startListening) }
        }
        show()
    }

    /// The pendant is here again. When it was away it probably got power just now, and then it accepts a new iPhone.
    private func cameNear(_ now: Double, _ f: inout RemoteSetup.Facts) {
        let searched = now - (lookSince ?? now)
        defer { silences = world.silences }
        guard tappedLook && nearAt ?? -1 < openedAt || searched > 5 || world.silences != silences else { return }
        freshUntil = now + 150
        if askedOnce, !f.paired { f.pairWanted = true; askedAt = nil }      // "Pair now" was tapped before the plug went out
        if f.advice == .replug { f.advice = nil; f.pointer = .unknown; frontSince = now }
    }

    private func show() {
        let new = RemoteSetup.state(facts)
        if new != state {
            state = new
            EventLog.add("remote setup: \(new.rawValue)")
        }
        let proven = Set(RemoteSetup.steps(facts).filter { RemoteSetup.isDone($0, facts) })
        if proven != done { done = proven }
        if RemoteSetup.step(facts) == nil, !Self.finished { UserDefaults.standard.set(true, forKey: Self.finishedKey) }
    }

    private func cameBack() {
        guard isOpen else { return }
        let now = Self.now
        let wasAway = (leftAt ?? -1) > backAt     // in another app, not only Control Center or a question of iOS's
        backAt = now
        frontSince = now
        if wasAway { didIt() }
        switch facts.pointer {
        case .missing: if wasAway { openedPointer = true }; facts.pointer = .unknown     // the check runs again by itself
        case .byHand, .touched: facts.pointer = .unknown
        default: break
        }
        if facts.advice == .toggle, wasAway { facts.advice = nil; facts.pointer = .unknown }
        if wasAway, RemoteSetup.step(facts) == .home, !RemoteSetup.wentHome(stroke: strokeAt, left: leftAt) {
            facts.homeByHand = true
            byHand += 1
            if byHand > 2 { byHand = 0; doubts += 1; facts.pointer = .unknown; facts.advice = RemoteSetup.advice(after: max(2, doubts)) }
        }
        if wasAway, RemoteSetup.step(facts) == nil, !isFresh { facts.pointer = .unknown }
        borrowWords()
    }

    /// The person did what the page said, in Settings: the next page.
    private func didIt() {
        switch state {
        case .pairForgotten:
            // An iPhone that did not forget the pendant says so again, and then this page comes back.
            world.forgotten = false
            forgivenUntil = Self.now + 2
            facts.pairAnswer = .silent
            facts.showDevices = false
            askedAt = nil
            freshUntil = 0
        case .englishKeyboard: facts.english = .dictation
        case .englishDictation: facts.english = .ready
        default: break
        }
    }

    // MARK: Pairing

    /// "reset" lets go of keys that are held: nothing visible. Only a paired phone gets an answer to it, and "ok" only when
    /// the pendant's mouse and keyboard are ready.
    private func probe(_ now: Double) {
        let link = world.link
        guard link > 0, !facts.paired || probedLink != link, !probing, checking == nil, !facts.moving, inFront, now - lastProbe > 3,
              link != switchedLink else { return }
        probing = true
        lastProbe = now
        Task {
            let reply = await world.send("reset", timeout: 2)
            probing = false
            guard world.link == link, link != switchedLink else { return }
            if reply?.ok == true {
                probedLink = link
                unanswered = 0
                facts.paired = true
                facts.pairAnswer = .none
                facts.pairWanted = false
                facts.showDevices = false
                world.forgotten = false
                askedAt = nil
                askedOnce = false
            } else {
                let known = facts.paired || Self.finished
                facts.paired = false
                unanswered += 1
                if let why = reply?.detail, why.contains("usb") {
                    if facts.pairAnswer != .onlyCable { facts.pairAnswer = .cable }
                } else if unanswered >= (reply != nil ? 3 : known ? 2 : 1) {
                    // An answer of "not paired": it knows this iPhone, only its mouse is not ready yet.
                    facts.pairAnswer = .silent
                }
            }
            if !isOpen { objectWillChange.send() }
        }
    }

    /// While the row in Hardware is on the screen: asks a new link once whether it is paired.
    func glance() {
        if !isOpen, Self.finished, world.link > 0 { probe(Self.now) }
    }

    private func switchToBluetooth() {
        facts.pairAnswer = .switching
        switchedLink = world.link
        Task {
            if await world.send("hidmode ble", timeout: 5)?.ok != true { facts.pairAnswer = .onlyCable; switchedLink = 0 }
            else { freshUntil = Self.now + 150 }
        }
    }

    // MARK: The pointer

    /// The view gives every touch here while the whole page is the target.
    func touched(_ p: CGPoint) {
        guard facts.pointer == .checking else { return }
        touches.append(.init(x: p.x, y: p.y, at: Self.now))
        landed.append(p)
    }

    private func checkPointer() {
        guard checking == nil else { return }
        facts.pointer = .checking
        checking = Task {
            var verdict: RemoteSetup.PointerCheck.Verdict?
            for one in RemoteSetup.PointerCheck.tries {
                verdict = await twoClicks(one)
                guard verdict == .nothing || verdict == .touched else { break }
            }
            guard !Task.isCancelled else { return }
            checking = nil
            landed = []
            switch verdict {
            case .arrived:
                facts.pointer = .arrived
                provenAt = Self.now
                pointerLost = false
                misses = 0
            case .nothing:
                facts.pointer = .missing(opened: openedPointer)
                if openedPointer { misses += 1; facts.advice = RemoteSetup.advice(after: misses) }
            case .touched:
                facts.pointer = .touched
                misses += 1
                if misses > 2 { facts.advice = RemoteSetup.advice(after: misses) }
            case nil:           // the app left the front, or the pendant did not answer: again when both are back
                facts.pointer = .unknown
                frontSince = Self.now + 1
                probedLink = 0
            }
            show()
        }
        show()
    }

    /// nil: stopped. A click is a real one, so this app has to be in front before every single command.
    private func twoClicks(_ one: RemoteSetup.PointerCheck.Try) async -> RemoteSetup.PointerCheck.Verdict? {
        touches = []
        landed = []
        var clicks: [RemoteSetup.PointerCheck.Click] = []
        for wires in [one.first, one.second] {
            for wire in wires + ["click"] {
                guard inFront, fullScreen, !Task.isCancelled else { return nil }
                let sent = Self.now
                guard await world.send(wire, timeout: 5)?.ok == true else { return nil }
                if wire == "click" { clicks.append(.init(sent: sent, answered: Self.now)) }
            }
            try? await Task.sleep(for: .seconds(RemoteSetup.PointerCheck.late))
        }
        guard inFront, !Task.isCancelled else { return nil }
        let verdict = RemoteSetup.PointerCheck.verdict(touches, clicks)
        EventLog.add("remote setup: pointer \(verdict), touches \(touches.map { "\(Int($0.x)) \(Int($0.y))" }.joined(separator: ", "))")
        return verdict
    }

    private func doubt(_ why: RemoteSetup.Doubt) {
        facts.doubt = why
        facts.pointer = .unknown
        facts.homeFailures = 0
        doubtUntil = Self.now + 3
        doubts += 1
        facts.advice = RemoteSetup.advice(after: doubts)
    }

    // MARK: Words and the page

    func pageIsAt(_ y: Double) { pageAt = y }
    /// Every touch that begins on the practice page, the pendant's own too.
    func touchedPage() { pageTouches.append(Self.now) }

    private func heardScroll() {
        guard isOpen, !facts.moving, !facts.quick, RemoteSetup.step(facts) != nil, RemoteSetup.isDone(.pointer, facts) else { return }
        facts.heard = true
        facts.pageTouched = false
        elseUntil = 0
        if pageAt > 3000 { pageStart += 1; pageAt = 0 }
        facts.moving = true
        pageTouches = []
        show()
        Task {
            var from = pageAt
            let stroke = await world.scrollDown { from = pageAt; pageUnlocked = true }
            let end = Self.now + 2.5
            while stroke != nil, !RemoteSetup.pageMoved(from: from, to: pageAt), Self.now < end { try? await Task.sleep(for: .milliseconds(100)) }
            let verdict = stroke.map { RemoteSetup.pageVerdict(moved: RemoteSetup.pageMoved(from: from, to: pageAt), touches: pageTouches, stroke: $0) }
            if verdict == .moved { try? await Task.sleep(for: .seconds(1)) }    // let it come to rest, so that it is seen
            pageUnlocked = false
            facts.moving = false
            guard isOpen else { return }     // closed in the middle: that says nothing about the pointer
            EventLog.add("remote setup: page \(verdict.map { "\($0)" } ?? "not taken"), \(Int(pageAt - from)) points, \(pageTouches.count) touches")
            switch verdict {
            case .moved: facts.pageMoved = true; provenAt = Self.now; doubts = 0
            case .touched: if !facts.pageMoved { facts.pageTouched = true }
            case .still: if !facts.pageMoved { doubt(.page) }
            case nil: probedLink = 0; facts.paired = false; facts.pairAnswer = .none; unanswered = 0
            }
            show()
        }
    }

    // MARK: Going home

    /// The pendant has finished its stroke to the Home Screen (PendantHIDBridge.goHome). It worked when the app left the
    /// front with it.
    func strokeHome() {
        let at = Self.now
        guard UIApplication.shared.applicationState != .background || RemoteSetup.wentHome(stroke: at, left: leftAt) else { return }
        strokeAt = at
        Task {
            while !RemoteSetup.wentHome(stroke: at, left: leftAt), Self.now < at + 3 { try? await Task.sleep(for: .milliseconds(100)) }
            EventLog.add("remote setup: home stroke, app left \(leftAt.map { String(format: "%.1f s after it", $0 - at) } ?? "never")")
            if RemoteSetup.wentHome(stroke: at, left: leftAt) {
                facts.homeWorked = true
                facts.homeFailures = 0
                facts.homeByHand = false
                provenAt = at
                pointerLost = false
                doubts = 0
            } else if inFront {
                facts.homeWorked = false
                facts.homeFailures += 1
                if !isOpen { pointerLost = true }
                if isOpen, facts.homeFailures > 1, RemoteSetup.step(facts) == .home { doubt(.home) }
            }
            if isOpen { show() } else { objectWillChange.send() }
        }
    }

    // MARK: Taps

    func tap(_ action: RemoteSetup.Action) {
        switch action {
        case .look:
            tappedLook = true
        case .pair:
            // Asked as soon as the pendant is connected (tick), and once more when it comes back from the plug.
            askedAt = nil
            askedOnce = true
            facts.pairWanted = true
            facts.showDevices = false
            world.forgotten = false
        case .showDevices:      // first the page that says what to tap there
            facts.showDevices = true
            askedAt = nil
        case .openDevices:
            Task { if await !world.open(action) { _ = await world.open(.openAppSettings) } }
        case .switchToBluetooth: switchToBluetooth()
        case .didIt: didIt()
        case .showAssistiveTouch: facts.pointer = .missing(opened: false)
        case .openAssistiveTouch:
            openedPointer = true
            Task { if await !world.open(action) { facts.advice = nil; facts.pointer = .byHand } }
        case .openAppSettings, .getHelp:
            Task { _ = await world.open(action) }
        case .checkPointer, .checkPointerAgain:
            guard checking == nil else { return }
            if case .missing = facts.pointer { openedPointer = true }    // says that it is on
            facts.pointer = .unknown
            facts.doubt = nil
            facts.advice = nil
            frontSince = Self.now - 0.5     // the finger that tapped has time to leave
        case .startListening, .listenAgain:
            guard !starting else { return }
            starting = true
            if action == .listenAgain { world.stopListening() }
            Task {
                await world.startListening()
                starting = false
                wordsSince = nil
                if world.voice == .noEnglish { facts.english = facts.english == nil ? .keyboard : .notYet } else if world.voice == .on { facts.english = nil }
            }
        case .englishSteps: facts.english = .keyboard
        case .stopListening: world.stopListening()
        case .practice:
            facts.quick = false
            (facts.heard, facts.pageMoved, facts.homeWorked) = (false, false, false)
            wordsSince = nil
        case .done, .close: break       // the view closes
        }
        if isOpen { tick() }
    }

    // MARK: The row in Hardware

    var badge: RemoteSetup.Badge {
        #if DEBUG && targetEnvironment(simulator)
        if let pretend = RemoteSetupPretend.badge { return pretend }
        #endif
        var g = RemoteSetup.Glance()
        g.voiceBuild = facts.voiceBuild
        g.everFinished = Self.finished
        g.pointerFresh = isFresh && probedLink == world.link
        g.pendantHere = PendantHIDBridge.isTold || world.link > 0     // stays true for 30 s, the pendant's restarts
        g.unpaired = world.forgotten || (world.link > 0 && facts.pairAnswer != .none)
        g.pointerLost = pointerLost
        g.listening = world.voice == .on
        return RemoteSetup.badge(g)
    }

    #if DEBUG
    /// One row of the table, held still, for a look at the page.
    func pretend(_ state: RemoteSetup.State) {
        self.state = state
        let step = RemoteSetup.row(state).step?.rawValue ?? 7
        facts.voiceBuild = state != .finishedWithoutVoice
        facts.quick = state == .ready
        done = Set(RemoteSetup.steps(facts).filter { $0.rawValue < step })
        if state == .pointerChecking { landed = [CGPoint(x: 90, y: 260), CGPoint(x: 210, y: 261)] }
    }
    #endif

    private static func makeWorld() -> RemoteSetupWorld {
        #if DEBUG && targetEnvironment(simulator)
        if RemoteSetupPretend.isLive { return RemoteSetupPretend() }
        #endif
        return RemoteSetupPhone()
    }
}

/// The real phone and the real pendant.
@MainActor
final class RemoteSetupPhone: RemoteSetupWorld {
    private let bridge = PendantHIDBridge.shared

    var radio: RemoteSetup.Radio {
        switch bridge.state {
        case .disconnected: return .idle
        case .bluetoothOff: return .off
        case .unauthorized: return .refused
        case .scanning: return .searching
        case .connecting, .connected: return .near
        }
    }
    var link: Int { bridge.state.isConnected ? bridge.links : 0 }
    var forgotten: Bool { get { bridge.pairingLost } set { bridge.pairingLost = newValue } }
    var silences: Int { bridge.silences }
    var bluetoothAsked: Bool { CBManager.authorization != .notDetermined }

    func connect() { bridge.connect() }
    func askToPair() -> Bool { bridge.askToPair() }
    func send(_ command: String, timeout: Double) async -> PendantHIDCore.Reply? { try? await bridge.send(command, timeout: timeout) }

    func scrollDown(_ press: () -> Void) async -> RemoteSetup.PointerCheck.Click? {
        guard let call = PendantHIDCore.directCall(for: "scroll down"), case .success(let command) = PendantHIDCore.wireCommand(for: call) else { return nil }
        var stroke: RemoteSetup.PointerCheck.Click?
        for wire in PendantHIDCore.strokes(command.wire) {
            let moves = wire.hasPrefix("flick")
            if moves {
                press()
                try? await Task.sleep(for: .milliseconds(100))      // the page is unlocked before the touch comes
            }
            let sent = RemoteSetupGuide.now
            guard await send(wire, timeout: 5)?.ok == true else { return nil }
            if moves { stroke = .init(sent: sent, answered: RemoteSetupGuide.now) }
        }
        return stroke
    }

    func open(_ action: RemoteSetup.Action) async -> Bool {
        let feature: AccessibilitySettings.Feature
        switch action {
        case .openAssistiveTouch: feature = .assistiveTouch
        case .openDevices: feature = .assistiveTouchDevices
        case .openAppSettings:
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return false }
            return await UIApplication.shared.open(url)
        case .getHelp:
            guard let url = URL(string: "https://github.com/ThinkOffApp/tensorfold-iphone/issues") else { return false }     // as in Settings
            return await UIApplication.shared.open(url)
        default: return false
        }
        do { try await AccessibilitySettings.openSettings(for: feature); return true } catch { return false }
    }

    #if VOICE_REMOTE
    let voiceBuild = true
    private var noEnglish = false, noMicrophone = false
    private var chatWords: ((String) -> Void)?, chatTalk: ((String) -> Void)?, borrowed = false

    var voice: RemoteSetup.Voice {
        if VoiceRemote.shared.on { return .on }
        let speech = SFSpeechRecognizer.authorizationStatus(), microphone = AVAudioApplication.shared.recordPermission
        if speech == .denied || speech == .restricted || microphone == .denied { return .refused }
        return noEnglish ? .noEnglish : noMicrophone ? .noMicrophone : RemoteSetup.ended(VoiceRemote.shared.note)
    }

    /// From a quiet room, about -50 dB, to a voice close by, about -15.
    var level: Double { min(1, max(0, (20 * log10(max(Double(VoiceRemote.shared.level), 0.00001)) + 50) / 35)) }

    func startListening() async {
        noEnglish = false
        noMicrophone = false
        // Asked first: without the permission nothing can be said about the English speech files.
        guard await SpeechCapture.requestPermissions() == nil else { return }
        // The commands are English: a recognizer for another language would never hear one.
        guard RemoteEnglish.recognizer() != nil else { noEnglish = true; return }
        await VoiceRemote.shared.start()
        noMicrophone = !VoiceRemote.shared.on
    }

    func stopListening() { VoiceRemote.shared.stop("switched off") }

    func borrowWords(_ heard: @escaping () -> Void, other: @escaping () -> Void) {
        let remote = VoiceRemote.shared
        if !borrowed { (chatWords, chatTalk, borrowed) = (remote.onChatCommand, remote.onTalk, true) }
        remote.onChatCommand = { text in if ChatScroll.command(text) == .down { heard() } else { other() } }
        remote.onTalk = nil
        remote.onOther = other
    }

    func giveBackWords() {
        guard borrowed else { return }
        (VoiceRemote.shared.onChatCommand, VoiceRemote.shared.onTalk, borrowed) = (chatWords, chatTalk, false)
        (chatWords, chatTalk) = (nil, nil)
        VoiceRemote.shared.onOther = nil
    }
    #else
    let voiceBuild = false
    let voice = RemoteSetup.Voice.notStarted
    let level = 0.0
    func startListening() async {}
    func stopListening() {}
    func borrowWords(_ heard: @escaping () -> Void, other: @escaping () -> Void) {}
    func giveBackWords() {}
    #endif
}

#if VOICE_REMOTE
/// Remote's commands are English, whatever language the phone is set to.
enum RemoteEnglish {
    static func recognizer() -> SFSpeechRecognizer? {
        let own = ([Locale.current.identifier] + Locale.preferredLanguages).filter { Locale(identifier: $0).language.languageCode?.identifier == "en" }
        for id in own + ["en-US", "en-GB"] {
            if let r = SFSpeechRecognizer(locale: Locale(identifier: id)), r.supportsOnDeviceRecognition { return r }
        }
        return nil
    }
}
#endif
#endif
