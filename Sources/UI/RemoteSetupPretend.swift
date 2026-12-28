#if DEBUG && targetEnvironment(simulator)
import SwiftUI

/// Debug builds in the Simulator only, which has no Bluetooth: Remote's guide without a pendant.
///   TF_REMOTE_SETUP=<state>          one row of the table, held still (RemoteSetup.State, for pictures)
///   TF_REMOTE_SETUP=live             a pretend pendant and slow clicks: a UI test does the touches (Remote's whole guide runs)
///   TF_REMOTE_SETUP=again            the same for someone who did it before, from the row in Hardware
///   TF_REMOTE_TROUBLE=power,forget,hand   once each: "Pair now" gets no answer because the pendant loses its power; iOS says
///                                    that the pendant forgot this phone; the app is left without the pendant's stroke
///   TF_REMOTE_BADGE=works|setup|pendant|unpaired|pointer|listening|on   the row in Hardware
///   TF_REMOTE_SIZE=466x678           the guide in that many points, for screens the Simulator does not have
@MainActor
final class RemoteSetupPretend: RemoteSetupWorld {
    nonisolated static let wanted = ProcessInfo.processInfo.environment["TF_REMOTE_SETUP"]
    nonisolated static let still = wanted.flatMap(RemoteSetup.State.init)

    static let size: CGSize? = {
        let parts = (ProcessInfo.processInfo.environment["TF_REMOTE_SIZE"] ?? "").split(separator: "x").compactMap { Double($0) }
        return parts.count == 2 ? CGSize(width: parts[0], height: parts[1]) : nil
    }()

    static let badge: RemoteSetup.Badge? = {
        var g = RemoteSetup.Glance()
        (g.everFinished, g.pointerFresh, g.pendantHere, g.listening) = (true, true, true, true)
        switch ProcessInfo.processInfo.environment["TF_REMOTE_BADGE"] {
        case "works": break
        case "setup": g.everFinished = false
        case "pendant": g.pendantHere = false
        case "unpaired": g.unpaired = true
        case "on": g.pointerFresh = false
        case "pointer": g.pointerLost = true
        case "listening": g.listening = false
        default: return nil
        }
        return RemoteSetup.badge(g)
    }()

    let voiceBuild = true
    private(set) var radio = RemoteSetup.Radio.idle
    private(set) var link = 0
    private(set) var silences = 0
    private var links = 0
    private var trouble = Set((ProcessInfo.processInfo.environment["TF_REMOTE_TROUBLE"] ?? "").split(separator: ",").map(String.init))
    var level: Double { voice == .on ? 0.5 + 0.5 * sin(RemoteSetupGuide.now * 9) : 0 }
    static var isLive: Bool { wanted == "live" || wanted == "again" }
    var forgotten = false
    private(set) var bluetoothAsked = false
    private(set) var voice = RemoteSetup.Voice.notStarted
    private var paired = false
    private var quietUntil = 0.0
    private var heard: (() -> Void)?

    init() {
        UserDefaults.standard.set(Self.wanted == "again", forKey: "tf.remoteSetupFinished")
        if Self.wanted == "again" { UserDefaults.standard.set(0, forKey: "tf.remoteSetupOpen"); paired = true; connect() }
        // "Go home": the test presses the Home button, the pretend pendant says that its stroke is done.
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if RemoteSetup.step(RemoteSetupGuide.shared.facts) == .home, self?.trouble.remove("hand") == nil { self?.after(0.2) { _ in RemoteSetupGuide.shared.strokeHome() } } }
        }
    }

    func connect() {
        guard radio == .idle else { return }
        bluetoothAsked = true
        radio = .searching
        after(1) { $0.radio = .near }
        after(2) { $0.links += 1; $0.link = $0.links; if $0.trouble.remove("forget") != nil { $0.forgotten = true } }
    }

    func askToPair() -> Bool {
        guard link > 0 else { return false }
        if trouble.remove("power") != nil {
            after(1) { ($0.link, $0.radio) = (0, .idle); $0.silences += 1 }
        } else { after(1.5) { $0.paired = true } }
        return true
    }

    func send(_ command: String, timeout: Double) async -> PendantHIDCore.Reply? {
        try? await Task.sleep(for: .seconds(command == "click" ? 4 : 0.2))
        return paired ? PendantHIDCore.Reply(id: 1, ok: true, detail: "") : nil
    }

    func startListening() async {
        voice = .on
        speak()
    }

    func stopListening() { voice = .notStarted }
    func borrowWords(_ heard: @escaping () -> Void, other: @escaping () -> Void) { self.heard = heard }
    func giveBackWords() { heard = nil }
    /// The test swipes in this time.
    func scrollDown(_ press: () -> Void) async -> RemoteSetup.PointerCheck.Click? {
        press()
        let sent = RemoteSetupGuide.now
        quietUntil = sent + 13
        try? await Task.sleep(for: .seconds(6))
        return .init(sent: sent, answered: RemoteSetupGuide.now)
    }
    func open(_ action: RemoteSetup.Action) async -> Bool { true }

    /// "Scroll down" by itself, again until the page has moved.
    private func speak() {
        after(3) { me in
            guard me.voice == .on, !RemoteSetupGuide.shared.facts.pageMoved else { return }
            if RemoteSetupGuide.now > me.quietUntil { me.heard?() }
            me.speak()
        }
    }

    private func after(_ seconds: Double, _ what: @escaping (RemoteSetupPretend) -> Void) {
        Task { try? await Task.sleep(for: .seconds(seconds)); what(self) }
    }
}
#endif
