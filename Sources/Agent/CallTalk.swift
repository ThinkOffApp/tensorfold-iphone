#if os(iOS)
import AVFoundation
import CallKit
import SwiftUI

/// Qwen's voice in a phone call the user started here. iOS mixes an app's synthesized speech into the call
/// (`mixToTelephonyUplink`); nothing is said without a tap, and the first words are always that this is an AI.
/// The app hears nothing of the call.
@MainActor
final class CallTalk: NSObject, ObservableObject {
    static let shared = CallTalk()
    static let ownerKey = "tf.call.owner"

    enum State { case asking, ringing, connected, held, others }
    /// Who is on the phone; nil: the bar is closed.
    @Published private(set) var person: String?
    @Published private(set) var state = State.asking
    @Published private(set) var speaking = false
    @Published var text = ""
    /// An answer Qwen gave meanwhile. It never takes the place of words that wait: the user picks it.
    @Published private(set) var newer: String?
    @Published var owner = UserDefaults.standard.string(forKey: ownerKey) ?? "" { didSet { UserDefaults.standard.set(owner, forKey: Self.ownerKey) } }
    /// The other person has heard to the end that this is an AI.
    @Published private(set) var greeted = false

    /// The call began while the app was away for longer: iOS does not say whom it is to, so the user does.
    @Published private(set) var unsure = false
    func itIsThem() { unsure = false; quietSince = Date() }

    private var callID: UUID?
    private var away: Date?
    /// When speech last ended: the tap that was meant as Stop must not start it again.
    private var quietSince = Date.distantPast
    private var opened = 0
    private var greeting: AVSpeechUtterance?
    private var said: (words: String, at: Date, utterance: AVSpeechUtterance)?
    private let observer = CXCallObserver()
    private let synthesizer = AVSpeechSynthesizer()
    private let languages = SpokenLanguage()

    var isOpen: Bool { person != nil }
    /// A call from here is really there (not only the question whether to call).
    var onCall: Bool { isOpen && callID != nil }

    private override init() {
        super.init()
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = false   // the call owns the app's sound now
        synthesizer.mixToTelephonyUplink = true
        observer.setDelegate(self, queue: .main)
        // Back in the app after iOS's question: without a call by then, Cancel was tapped.
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.away = nil; self?.closeSoonWithoutCall(3) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.away = Date() }
        }
    }

    /// A call to this person is being placed. False when a call is on already: its bar stays, and the new one gets none.
    func open(_ name: String, words: String) -> Bool {
        guard !observer.calls.contains(where: { !$0.hasEnded }) else { EventLog.add("call talk: another call is on"); return false }
        close()
        opened += 1
        person = name
        text = words
        EventLog.add("call talk: open, \(words.count) chars ready")
        closeSoonWithoutCall(60)
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["TF_SIM_CALL"] == "1" {
            let mine = opened
            callID = UUID(); state = .ringing; unsure = ProcessInfo.processInfo.environment["TF_SIM_UNSURE"] == "1"
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                if mine == self.opened, self.isOpen { self.state = .connected }
            }
        }
        #endif
        return true
    }

    private func closeSoonWithoutCall(_ seconds: Double) {
        guard isOpen, callID == nil else { return }
        let mine = opened
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            if mine == self.opened { self.closeIfNoCall() }
        }
    }
    func closeIfNoCall() { if callID == nil { close() } }

    func close() {
        guard isOpen else { return }
        said = nil; greeting = nil
        synthesizer.stopSpeaking(at: .immediate)
        person = nil; text = ""; newer = nil; callID = nil
        state = .asking; greeted = false; speaking = false; unsure = false
        EventLog.add("call talk: closed")
    }

    /// Qwen's newest answer.
    func offer(_ answer: String) {
        guard isOpen else { return }
        let t = CallWords.clean(answer)
        guard !t.isEmpty, t != text else { return }
        if text.isEmpty, !speaking { text = t } else { newer = t }
    }
    func useNewer() { if let n = newer { text = n; newer = nil } }

    var canSay: Bool { isOpen && state == .connected && !unsure && !speaking && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func say() {
        look()
        guard canSay, Date().timeIntervalSince(quietSince) > 0.6 else { return }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = SpokenLanguage.detect(words).map(SpokenLanguage.base) ?? SpokenLanguage.base(Locale.preferredLanguages.first ?? "en")
        if !greeted {
            let l = CallWords.helloLanguage(code)
            greeting = speak(CallWords.hello(owner, language: l), voice: SpokenLanguage.best(for: l))
        }
        said = (words, Date(), speak(words, voice: languages.voice(for: words, fallback: SpokenLanguage.best(for: code))))
        speaking = true
        EventLog.add("call talk: saying \(words.count) chars")
        text = ""
    }

    @discardableResult
    private func speak(_ words: String, voice: AVSpeechSynthesisVoice?) -> AVSpeechUtterance {
        let u = AVSpeechUtterance(string: words)
        u.voice = voice
        u.postUtteranceDelay = 0.2
        synthesizer.speak(u)
        return u
    }

    /// The second tap of a double tap is not a Stop.
    func stopTapped() { if let s = said, Date().timeIntervalSince(s.at) > 0.6 { cut() } }

    /// Speech ends at once. The words come back into the box, and an unfinished greeting is said again next time.
    private func cut() {
        guard speaking else { return }
        if let s = said, text.isEmpty { text = s.words }
        said = nil; greeting = nil
        synthesizer.stopSpeaking(at: .immediate)
        speaking = false
        quietSince = Date()
    }

    /// Where our call stands, from all calls there are: with somebody else on the line too, nothing is said.
    private func look() {
        guard isOpen, let id = callID else { return }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["TF_SIM_CALL"] == "1" { return }
        #endif
        guard let ours = observer.calls.first(where: { $0.uuid == id }), !ours.hasEnded else { close(); return }
        let others = observer.calls.contains { $0.uuid != id && $0.hasConnected && !$0.hasEnded && !$0.isOnHold }
        let now: State = others ? .others : ours.isOnHold ? .held : ours.hasConnected ? .connected : .ringing
        if now != state { EventLog.add("call talk: \(now)"); state = now }
        if now != .connected { cut() }
        if now == .others { greeted = false }   // whoever is on the line afterwards hears the greeting
    }
}

extension CallTalk: CXCallObserverDelegate {
    nonisolated func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        let id = call.uuid, ours = call.isOutgoing && !call.hasEnded && !call.hasConnected
        MainActor.assumeIsolated {
            if isOpen, callID == nil, ours {
                callID = id
                unsure = away.map { Date().timeIntervalSince($0) > 3 } ?? false
                EventLog.add("call talk: the call started\(unsure ? ", the user is asked whose it is" : "")")
            }
            look()
        }
    }
}

extension CallTalk: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in
            if let g = self.greeting, ObjectIdentifier(g) == id { self.greeted = true; self.greeting = nil }
            if let s = self.said, ObjectIdentifier(s.utterance) == id { self.said = nil; self.speaking = false; self.quietSince = Date() }
        }
    }
    /// Cut by the system: the same as by us.
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in
            // Without the whole greeting the words are not said either.
            if self.said.map({ ObjectIdentifier($0.utterance) == id }) == true || self.greeting.map({ ObjectIdentifier($0) == id }) == true { self.cut() }
        }
    }
}

/// Over the message box while a call from here is on: what Qwen would say, and the button that says it.
struct CallTalkBar: View {
    @ObservedObject private var talk = CallTalk.shared
    @State private var askName = false
    @State private var name = ""

    private var standing: String {
        if talk.unsure { return "Is this call to them?" }
        switch talk.state {
        case .asking: return "Tap Call, then come back here"
        case .ringing: return "Ringing"
        case .connected: return "On the phone"
        case .held: return "On hold"
        case .others: return "Another call is on"
        }
    }

    var body: some View {
        if let person = talk.person {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: talk.state == .connected ? "phone.fill" : "phone.arrow.up.right")
                        .foregroundStyle(talk.state == .connected ? Color.green : TFTheme.lavender)
                    Text(person).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(standing)
                        .font(.caption).foregroundStyle(TFTheme.textMuted).lineLimit(1)
                    Spacer(minLength: 4)
                    Button { talk.close() } label: {
                        Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(TFTheme.textMuted).frame(width: 30, height: 30)
                    }
                    .accessibilityLabel("Close, the call goes on")
                }
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("What should Qwen say?", text: $talk.text, axis: .vertical)
                        .lineLimit(1...8).fixedSize(horizontal: false, vertical: true).font(.body).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(TFTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityLabel("What Qwen says in the call")
                    Button { if talk.unsure { talk.itIsThem() } else if talk.speaking { talk.stopTapped() } else { talk.say() } } label: {
                        Text(talk.unsure ? "Yes" : talk.speaking ? "Stop" : "Say it").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .background(TFTheme.userBubbleGradient, in: Capsule())
                    }
                    .disabled(!talk.unsure && !talk.speaking && !talk.canSay)
                    .opacity(talk.unsure || talk.speaking || talk.canSay ? 1 : 0.45)
                }
                if let newer = talk.newer {
                    Button { talk.useNewer() } label: {
                        Text("Use Qwen's new answer: \(newer)").font(.caption).foregroundStyle(TFTheme.lavender)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                    }
                }
                if !talk.greeted {
                    Button { name = talk.owner; askName = true } label: {
                        Text("Starts with: \u{201C}\(CallWords.hello(talk.owner, language: "en"))\u{201D}" + (talk.owner.isEmpty ? " Add your name" : ""))
                            .font(.caption).foregroundStyle(TFTheme.textMuted).multilineTextAlignment(.leading)
                    }
                }
            }
            .padding(12)
            .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
            .padding(.horizontal, 12).padding(.bottom, 6)
            .alert("Your name", isPresented: $askName) {
                TextField("Name", text: $name)
                Button("Save") { talk.owner = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)) }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Qwen says who it is calling for.") }
        }
    }
}
#endif
