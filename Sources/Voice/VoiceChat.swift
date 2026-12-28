import AVFoundation
import Speech
import Combine
import SwiftUI
import UIKit

/// On-device voice chat: tap to talk, transcript is sent as the prompt, and the streamed
/// answer is spoken sentence by sentence while it is still being generated.
///
/// A spoken question starts a hands-free conversation: once its answer has been read out, the microphone opens
/// again by itself, until nothing is said for `noSpeechSeconds` or the mic button is tapped with nothing said.
///
/// Audio session policy: `.playAndRecord` is activated only while listening or speaking and
/// deactivated when idle. The microphone is released before the prompt is sent, so it is
/// never open while the model generates.
@MainActor
final class VoiceChat: NSObject, ObservableObject {
    enum Mode { case idle, listening, speaking }

    @Published private(set) var mode: Mode = .idle {
        didSet { if mode != .speaking { audible = false } }
    }
    /// The voice is really coming out of the speaker (the synthesizer began a sentence), not just queued: the
    /// animation's lips move only from here (16 Dec 2026: they moved before the speech).
    @Published private(set) var audible = false
    /// Live transcript while listening (mirrored into the composer field).
    @Published private(set) var transcript = ""
    /// When on, every answer is read aloud, whether the question was spoken or typed.
    /// When off, answers are not read aloud (voice input still works).
    @Published var speakAnswers: Bool = UserDefaults.standard.object(forKey: VoiceChat.speakKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(speakAnswers, forKey: Self.speakKey)
            if !speakAnswers { stopSpeaking() }
        }
    }

    private static let speakKey = "tf.voice.speakAnswers"
    private static let voiceKey = "tf.voice.identifier"

    /// Identifier of the voice picked in the menu; nil: the best installed voice is chosen automatically.
    @Published var voiceIdentifier: String? = UserDefaults.standard.string(forKey: VoiceChat.voiceKey) {
        didSet {
            UserDefaults.standard.set(voiceIdentifier, forKey: Self.voiceKey)
            spokenLanguage.chosen = voiceIdentifier.flatMap { AVSpeechSynthesisVoice(identifier: $0) }
            caramel.load()
        }
    }

    // Caramel (CaramelVoice.swift): the voice of English answers when its files are on the phone, unless a system voice
    // was picked. Everything else, and every other language, is spoken by the system voice.
    let caramel = CaramelVoice()
    private var caramelTokens: [Int: CaramelToken] = [:]
    private var caramelCount = 0
    /// Sentences waiting for the other voice (Caramel or the system's) to finish, so they are heard in order.
    private var waiting: [(text: String, group: Bool, levels: Bool)] = []

    /// How Caramel speaks; nil: each sentence's own mood, guessed from its words.
    @Published var mood: VoiceMood? = UserDefaults.standard.string(forKey: VoiceChat.moodKey).flatMap(VoiceMood.init) {
        didSet { UserDefaults.standard.set(mood?.rawValue, forKey: Self.moodKey) }
    }
    private static let moodKey = "tf.voice.mood"
    /// The mood of the sentence being heard, for the face.
    @Published private(set) var heardMood = VoiceMood.normal
    private var answerMood = VoiceMood.normal
    private var answerMoodSet = false
    private var caramelMoods: [Int: VoiceMood] = [:]
    private var phaseWatch: AnyCancellable?
    private var languageWatch: AnyCancellable?
    private final class CaramelToken {}

    private var caramelChosen: Bool { caramel.ready && !systemVoicePicked }
    /// A system voice the user picked and Settings can show. A saved one that is no longer on offer (Settings shows
    /// "Automatic" for it) does not count: it kept Caramel silent with nothing on screen saying why (Duo, 20 Dec 2026).
    private var systemVoicePicked: Bool {
        guard let id = voiceIdentifier, !id.hasPrefix(CaramelVoice.prefix) else { return false }
        return voiceChoices.contains { $0.identifier == id }
    }
    /// The lobster has the female voice, HAL the male one. An assistant the user named at first start ("Ada") speaks
    /// with the female voice whatever the face (20 Dec 2026: "the voice needs to match", "female when named").
    private var caramelMale: Bool {
        switch voiceIdentifier {
        case "caramel-male": return true
        case "caramel-female": return false
        default: return PersonalStore.answers.agent.isEmpty && StageAvatar.saved == .hal
        }
    }
    private func caramelSpeaks(_ sentence: String, group: Bool) -> Bool {
        guard caramelChosen else { return false }
        // The app's own sentences (a card read out, a note) are English whatever names or quoted words they carry.
        if ownSentences.contains(sentence) { return true }
        // One voice for a whole answer (20 Dec 2026: "stop language switches"): a name or a quoted word in
        // another language must not hand a sentence to another voice in the middle of it.
        if !group, let decided = answerEnglish { return decided }
        let english: Bool
        if let code = SpokenLanguage.detect(sentence) {
            english = SpokenLanguage.base(code) == "en"
        } else {
            // Too short to tell: the language of the conversation.
            english = voice.map { SpokenLanguage.base($0.language) == "en" } ?? (SpokenLanguage.base(Locale.current.identifier) == "en" || !spokenOther)
        }
        if !group { answerEnglish = english }
        return english
    }
    /// Whether this answer is spoken in English (by Caramel when it is chosen). A spoken question settles it by the
    /// language it was spoken in; a typed one by the answer's first sentence. nil: not settled yet.
    private var answerEnglish: Bool?
    /// The system voice of this answer, settled the same way.
    private var answerVoice: AVSpeechSynthesisVoice?
    private var answerVoiceSet = false
    private var answerSpoken = false
    /// Sentences the app itself wrote that wait to be spoken (sayAside).
    private var ownSentences = Set<String>()
    /// This answer already had a sentence in another language.
    private var spokenOther = false

    /// The model's `change_setting` for "speak" (on or off) and "voice" (a name, male, female or next). A new voice
    /// asks the model for one more line, so the reader hears it at once.
    func applySetting(_ name: String, _ value: String) -> AgentToolsCore.ToolOutcome {
        if name == "mood" {
            guard CaramelVoice.installed else { return .refused("this phone's voice has no moods") }
            if ["auto", "automatic", "next", "off"].contains(value) {
                mood = nil
                return AgentToolsCore.ToolOutcome(forModel: "The voice picks its mood by itself now.", shown: "⚙️ Mood: automatic", needsAnswer: true)
            }
            guard let pick = VoiceMood.named(value) else {
                return .refused("moods are " + VoiceMood.allCases.map(\.rawValue).joined(separator: ", ") + " and automatic")
            }
            mood = pick
            return AgentToolsCore.ToolOutcome(forModel: "The voice's mood is now \(pick.rawValue). Say one short line in it.",
                                              shown: "⚙️ Mood: \(pick.title)", needsAnswer: true)
        }
        if name == "speak" {
            let on = AgentToolsCore.onOff(value) ?? true
            speakAnswers = on
            return AgentToolsCore.ToolOutcome(forModel: "Speaking answers aloud is \(on ? "on" : "off") now.",
                                              shown: "⚙️ Speak answers \(on ? "on" : "off")", needsAnswer: false)
        }
        if caramel.ready, let pick = ["caramel": "caramel", "lobster": "caramel-female", "hal": "caramel-male",
                                      "female": "caramel-female", "woman": "caramel-female", "feminine": "caramel-female",
                                      "male": "caramel-male", "man": "caramel-male", "masculine": "caramel-male"][value] {
            voiceIdentifier = pick
            let title = CaramelVoice.choices.first { $0.id == pick }?.title ?? pick
            return AgentToolsCore.ToolOutcome(forModel: "The voice is now \(title). Say one short line in it.",
                                              shown: "⚙️ Voice: \(title)", needsAnswer: true)
        }
        let choices = voiceChoices
        guard !choices.isEmpty else { return .refused("no voices are installed on this \(ThisDevice.name)") }
        let names = choices.map(\.name).joined(separator: ", ")
        let current = choices.firstIndex { $0.identifier == voiceIdentifier } ?? 0
        let others = choices.enumerated().filter { $0.offset != current }.map(\.element)
        let pick: AVSpeechSynthesisVoice?
        switch value {
        case "next", "other", "another", "different", "change", "new":
            pick = choices.count > 1 ? choices[(current + 1) % choices.count] : nil
        case "male", "man", "masculine":
            pick = others.first { $0.gender == .male }
        case "female", "woman", "feminine":
            pick = others.first { $0.gender == .female }
        default:
            pick = choices.first { $0.name.lowercased() == value }
                ?? choices.first { $0.name.lowercased().contains(value) || value.contains($0.name.lowercased()) }
        }
        guard let pick else {
            return AgentToolsCore.ToolOutcome(forModel: "No voice matches \"\(value)\". Voices on this \(ThisDevice.name): \(names).",
                                              shown: "⚙️ No voice \"\(value)\"", needsAnswer: true)
        }
        voiceIdentifier = pick.identifier
        return AgentToolsCore.ToolOutcome(
            forModel: "The voice is now \(pick.name) (\(pick.language)). Say one short line in it. Voices: \(names).",
            shown: "⚙️ Voice: \(pick.name)", needsAnswer: true)
    }

    /// Voices offered in the menu: the phone's own language first, then English.
    var voiceChoices: [AVSpeechSynthesisVoice] {
        let own = SpokenLanguage.base(Locale.current.identifier)
        var list = Array(SpokenLanguage.choices(for: own).prefix(8))
        if own != "en" { list += SpokenLanguage.choices(for: "en").prefix(6) }
        return list
    }
    private static let silenceSeconds = 1.0      // pause after speech that ends the turn (1.6, then 1.3, on 8 Dec 2026)
    private static let endedSilenceSeconds = 0.7 // the same when the words already end a sentence
    private static let noSpeechSeconds = 10.0    // give up if nothing was said

    private weak var chat: ChatSession?
    private let capture = SpeechCapture()
    private let dictation = DictationCapture()    // the languages only Apple's dictation can do here (Finnish)
    private let synthesizer = AVSpeechSynthesizer()
    #if SENSORS_ENABLED
    private let spokenLevels = SpokenLevels()
    #endif
    private var chunker = SentenceChunker()
    private var voice: AVSpeechSynthesisVoice?    // voice for the language the user spoke
    private let spokenLanguage = SpokenLanguage()

    private var starting = false
    private var opening = false                   // dictation is opening the microphone; a stop meanwhile counts
    private var listenID = 0                      // invalidates callbacks of earlier listens
    private var notedFallback: String?            // recognizer language already reported as a fallback
    private var notedSpeakFailure = false         // audio output failure already reported
    private var notedVolume = false               // zero volume already reported
    private var turnID = 0                        // counts answers, so a late check knows its turn is over
    private var queuedCount = 0                   // sentences handed to the synthesizer this turn
    private var startedCount = 0                  // sentences the synthesizer actually began this turn
    private var silenceTimer: Task<Void, Never>?
    private var turnBegan = Date()
    private var sentAfterSpeech: Bool { handsFree }
    private var heardAt: Date?                    // when the last new word was heard
    private var voiceTurn = false                 // current answer belongs to a spoken prompt
    private var answerDone = true
    private var bargedIn = false                  // user stopped speech for this answer
    private var pending = Set<ObjectIdentifier>() // utterances queued or being spoken
    private var sentByVoice = false               // the prompt being sent right now was spoken
    private var handsFree = false                 // listen again when the current answer has been read out
    /// True throughout a spoken turn, including the brief gap before listening resumes. Room listening goes on for hours and
    /// is not a talk with this phone: requests to Connect are answered meanwhile.
    var inConversation: Bool { (mode != .idle && !listeningForRoom) || handsFree }
    /// The microphone was tapped while another device is answered: it opens when that answer is done.
    @Published private(set) var listensNext = false
    /// The user asked to talk and the microphone is not open yet: no other device goes first.
    var aboutToListen: Bool { listensNext || starting && !roomListen }
    private var cardWaits = 0                     // silent listens in a row while a card waits for a yes or no
    private var asideMuted = false                // a card dropped for a new request: its "Cancelled." is not said
    private var resumeScheduled = false           // a listen-again check is already waiting

    // Room talk (RoomTalk sets these). While `roomListen` is on, the microphone stays open whenever this phone is
    // not speaking, the model is ready and no other phone is probably speaking; what it hears goes to `onRoomHeard`
    // (posted to the room) instead of being sent to the model here.
    var roomListen = false {
        didSet {
            guard roomListen != oldValue else { return }
            EventLog.add("voice: room listening \(roomListen ? "on" : "off")")
            if roomListen {
                startRoomTicker()
            } else {
                roomTicker?.cancel()
                roomTicker = nil
                if mode == .listening && listeningForRoom { finishListening(send: false, why: "room listening off") }
            }
        }
    }
    var onRoomHeard: ((String) -> Void)?
    /// The current listen is for the room: its words are posted to the room, not shown in the composer.
    @Published private(set) var listeningForRoom = false
    /// The microphone stays closed until then (another phone is probably speaking).
    private(set) var micMutedUntil = Date.distantPast
    private var roomHeardText = ""
    private var roomTicker: Task<Void, Never>?
    /// Listening could not start (permission, no on-device recognizer): not tried again until room listening is
    /// switched off and on, so the chat gets the reason once instead of every half second.
    private var roomListenStopped = false
    private var lastSpeechEnd = Date.distantPast
    private static let roomNoSpeechSeconds = 45.0
    private static let roomResumeAfterSpeech = 0.35

    #if SENSORS_ENABLED
    // Face to face (FaceToFace sets this; sensors build only). While on, Face to face's own engine holds the microphone and the audio
    // session: this class does not open a microphone of its own and never deactivates the session; it only speaks
    // Face to face's lines (speakFaceToFace) and the user's own answers.
    /// The mic button in Group mode: speaking and listening on or off, on both phones. Off, they write.
    @Published var faceToFaceTextOnly = false
    var onFaceToFaceMic: (() -> Void)?

    var faceToFaceHolds = false {
        willSet { if newValue != faceToFaceHolds { objectWillChange.send() } }
        didSet {
            guard faceToFaceHolds != oldValue else { return }
            EventLog.add("voice: face to face \(faceToFaceHolds ? "holds" : "released") the microphone")
            if faceToFaceHolds {
                roomListen = false
                handsFree = false
                if mode == .listening { finishListening(send: false, why: "face to face") }
            } else {
                deactivateSessionIfIdle()
            }
        }
    }
    private var faceToFaceUtterances = Set<ObjectIdentifier>()
    private var faceToFaceDone: (() -> Void)?
    #else
    private let faceToFaceHolds = false
    #endif
    /// Face to face's engine has the microphone and is listening all the time (the mic button shows it lit).
    var faceToFaceListening: Bool {
        #if SENSORS_ENABLED
        return faceToFaceHolds
        #else
        return false
        #endif
    }

    override init() {
        super.init()
        synthesizer.delegate = self
        spokenLanguage.chosen = voiceIdentifier.flatMap { AVSpeechSynthesisVoice(identifier: $0) }
        caramel.onStart = { [weak self] id in self?.caramelStarted(id) }
        caramel.onEnd = { [weak self] id in
            guard let self, let token = self.caramelTokens.removeValue(forKey: id) else { return }
            self.utteranceEnded(ObjectIdentifier(token))
        }
        let center = NotificationCenter.default
        for name in [AVAudioSession.interruptionNotification, UIApplication.willResignActiveNotification] {
            center.addObserver(self, selector: #selector(interrupted), name: name, object: nil)
        }
        #if VOICE_REMOTE
        center.addObserver(self, selector: #selector(loadWaitingCaramel), name: UIApplication.didBecomeActiveNotification, object: nil)
        caramel.onStopped = { [weak self] in self?.loadWaitingCaramel() }
        #endif
    }

    /// Connects to the chat session's streaming hooks. Call once (e.g. in `onAppear`).
    func attach(_ chat: ChatSession) {
        self.chat = chat
        chat.onAssistantPiece = { [weak self] piece in self?.answerPiece(piece) }
        chat.onAssistantTakenBack = { [weak self] count in
            guard let self, self.voiceTurn else { return }
            self.chunker.drop(count)
        }
        chat.onAssistantDone = { [weak self] in self?.answerFinished() }
        chat.onTurnStart = { [weak self] in self?.turnStarted() }
        // The calendar editor, Messages or a Send card was up when the answer ended: listening waited for it to close.
        chat.agentRunner.onAllClosed = { [weak self] in self?.listenAgainIfHandsFree() }
        // All talk: a card's question and what came of it are said aloud, and "send" or "store the event" answers it.
        // The call needs the microphone, and the sound must go back to other apps.
        chat.agentRunner.onCallStart = { [weak self] in
            guard let self else { return }
            self.handsFree = false
            self.finishListening(send: false, why: "a phone call")
            if self.mode == .speaking || self.synthesizer.isSpeaking { self.stopSpeaking() }
            self.bargedIn = true   // the rest of an answer still being written stays silent
            self.deactivateSessionIfIdle()
        }
        chat.onQuietTurn = { [weak self] in
            guard let self else { return }
            self.handsFree = false
            self.finishListening(send: false, why: "words for a phone call")
            self.bargedIn = true
        }
        chat.agentRunner.onSystemQuestion = { [weak self] on in self?.systemQuestion = on }
        chat.agentRunner.onAsk = { [weak self] question in self?.sayAside(question) }
        #if VOICE_REMOTE
        VoiceRemote.shared.onChatCommand = { [weak chat] text in _ = chat?.send(text, byUser: true) }
        VoiceRemote.shared.onTalk = { [weak self, weak chat] text in
            guard let self, let chat, chat.phase == .ready || chat.phase == .idle || chat.phase == .loading else { return }
            VoiceRemote.shared.stop("a question for the chat")
            guard chat.phase == .ready else {
                // The model was let go behind another app and loads again: the question stands in the message box and
                // is sent when the model is there.
                self.askWhenReady = text
                self.transcript = text
                return
            }
            self.askSpoken(text)
        }
        #endif
        chat.onToolNote = { [weak self] note in self?.sayAside(note) }
        chat.onVoiceSetting = { [weak self] name, value in
            self?.applySetting(name, value) ?? .refused("voice is not ready")
        }
        chat.releaseVoice = { [weak self] done in
            guard let self else { return done() }
            self.caramel.unload(done)
        }
        chat.voiceBusy = { [weak self] in
            guard let self else { return false }
            return self.caramel.loading || !self.answerDone || !self.pending.isEmpty || self.synthesizer.isSpeaking
        }
        // After the chat model, which fits its own cache to the memory that is free when it loads.
        // Room listening stopped while a language was downloading: it goes on when the language is there.
        languageWatch = ListeningLanguage.shared.$state.removeDuplicates().dropFirst().sink { [weak self] state in
            if state == .ready { self?.roomListenStopped = false }
        }
        phaseWatch = chat.$phase.sink { [weak self] phase in
            if phase == .ready {
                DispatchQueue.main.async {
                    self?.caramel.load()
                    #if VOICE_REMOTE
                    if let self, self.chat?.phase == .ready, let text = self.askWhenReady {
                        self.askWhenReady = nil
                        self.transcript = ""
                        self.askSpoken(text)
                    }
                    #endif
                    self?.listenNow()
                }
            } else if phase != .generating {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.handsFree = false
                    self.listensNext = false
                    // An answer that will not be finished. A finished one, a room's message or Group mode is said to its end.
                    if self.mode == .speaking, !self.answerDone { self.stopSpeaking() }
                }
            }
        }
    }

    #if VOICE_REMOTE
    /// A Caramel load that was wanted or stopped behind another app. When the chat model loads first, its .ready brings
    /// the voice.
    @objc private func loadWaitingCaramel() {
        DispatchQueue.main.async {   // after everyone has heard that the app is in front
            guard self.caramel.turn.mayStartAgain(inFront: !self.caramel.front.behind, modelReady: self.chat?.phase == .ready) else { return }
            self.caramel.load()
        }
    }

    /// A question heard by the voice remote while the model was loading again.
    private var askWhenReady: String?

    private func askSpoken(_ text: String) {
        sentByVoice = true
        _ = chat?.send(text, byUser: true)
        sentByVoice = false
    }
    #endif

    /// A new answer is about to stream: drop what is left of the previous one and start clean.
    private func turnStarted() {
        if mode == .listening && listeningForRoom { finishListening(send: true, why: "a question was sent") }
        if synthesizer.isSpeaking || !pending.isEmpty { stopSpeaking() }
        turnID += 1
        chunker.reset()
        bargedIn = CallTalk.shared.onCall   // on the phone: an answer waits in the call bar instead
        answerDone = false
        queuedCount = 0
        startedCount = 0
        voiceTurn = true
        spokenOther = false
        answerMoodSet = false
        answerSpoken = sentByVoice
        answerSentences = 0
        answerEnglish = sentByVoice ? voice.map { SpokenLanguage.base($0.language) == "en" } : nil
        answerVoiceSet = false
        turnBegan = Date()
        handsFree = sentByVoice   // a typed question does not open the microphone afterwards
        if speakAnswers, caramelChosen, mode == .idle {
            // The sound output is open before the first words are written.
            do { try activateSession(); caramel.warm() } catch { EventLog.add("voice: early audio session failed: \(error.localizedDescription)") }
        }
    }

    /// The single mic button action: stop speech (barge-in), finish listening, or start listening.
    func micTapped() {
        #if SENSORS_ENABLED
        if faceToFaceHolds || faceToFaceTextOnly {
            onFaceToFaceMic?()
            return
        }
        #endif
        #if VOICE_REMOTE
        if mode == .idle, VoiceRemote.shared.on { VoiceRemote.shared.stop("the microphone button"); return }
        #endif
        switch mode {
        case .speaking: EventLog.add("voice: speech stopped by tap"); stopSpeaking(); listenAgainIfHandsFree()
        case .listening: finishListening(send: true, why: "tap")
        case .idle:
            if chat?.phase == .generating, chat?.servingLocalAPI == true { listensNext.toggle(); return }
            Task { await startListening() }
        }
    }

    /// The other device has its answer: the microphone opens, if it was tapped meanwhile.
    private func listenNow() {
        guard listensNext else { return }
        Task {
            listensNext = false   // here: `starting` follows at once, so no waiting request comes in between
            await startListening()
        }
    }

    /// The user types instead.
    func dropListensNext() { listensNext = false }

    // MARK: Listening

    private func startListening(auto: Bool = false) async {
        guard !starting else { return }
        starting = true
        defer {
            starting = false
            // Not while an answer is still to come or a card's question is said: listening follows those.
            if mode == .idle, answerDone { handsFree = false }
        }
        guard !faceToFaceHolds, mode == .idle, chat?.phase == .ready else { return }
        #if VOICE_REMOTE
        VoiceRemote.shared.stop("the chat listens")   // one microphone user at a time
        #endif

        let dictated = ListeningLanguage.shared.dictation
        if let dictated, !(await ListeningLanguage.shared.installed(dictated)) {
            let name = ListeningLanguage.shared.name
            if case .downloading(let done) = ListeningLanguage.shared.state {
                listenFailed("\(name) is still being downloaded from Apple (\(Int(done * 100)) %). Tap the microphone again in a moment.")
            } else if case .failed = ListeningLanguage.shared.state {
                ListeningLanguage.shared.fetch()
                listenFailed("The download of \(name) did not finish. Check the internet connection. The app is trying again; tap the microphone in a moment.")
            } else {
                ListeningLanguage.shared.fetch()
                listenFailed("\(name) has to be downloaded from Apple once. It has started; tap the microphone again in a moment.")
            }
            return
        }
        let recognizer = dictated == nil ? SpeechCapture.onDeviceRecognizer() : nil
        guard let locale = dictated ?? recognizer?.locale else {
            await ListeningLanguage.shared.load()
            let language = Locale.current.localizedString(forIdentifier: Locale.current.identifier) ?? Locale.current.identifier
            listenFailed("Voice input is unavailable: on-device speech recognition is not installed for \(language). "
                 + "TensorFold never sends audio to a server. Add the language under Settings > General > Keyboard > Dictation"
                 + (ListeningLanguage.shared.choices.isEmpty ? "." : ", or choose the language you speak in this app's Settings, Voice, I speak."))
            return
        }
        if let problem = await SpeechCapture.requestPermissions() {
            listenFailed(problem)
            return
        }
        guard mode == .idle, chat?.phase == .ready else { return }
        if let recognizer, !recognizer.isAvailable {
            listenFailed("Voice input is unavailable right now: the on-device speech recognizer is busy or disabled.")
            return
        }

        listenID += 1
        let id = listenID
        do {
            try activateSession()
            let onUpdate: @Sendable (String, Bool) -> Void = { [weak self] text, isFinal in
                Task { @MainActor in self?.heard(text, isFinal: isFinal, id: id) }
            }
            let onEnd: @Sendable (Error?) -> Void = { [weak self] error in
                Task { @MainActor in self?.recognitionEnded(error, id: id) }
            }
            if let recognizer {
                try capture.start(recognizer: recognizer, onUpdate: onUpdate, onEnd: onEnd)
            } else {
                // Opening it takes a moment. A stop, a phone call, a typed question or a changed room switch meanwhile
                // must not be followed by an open microphone.
                let forRoom = roomListen
                opening = true
                defer { opening = false }
                try await dictation.start(locale: locale, onUpdate: onUpdate, onEnd: onEnd)
                var wanted = id == listenID && mode == .idle && chat?.phase == .ready && !faceToFaceHolds
                    && roomListen == forRoom && !(forRoom && Date() < micMutedUntil)
                #if VOICE_REMOTE
                if VoiceRemote.shared.on { wanted = false }
                #endif
                guard wanted else {
                    dictation.stop()
                    deactivateSessionIfIdle()
                    return
                }
            }
        } catch {
            capture.stop()
            dictation.stop()
            deactivateSessionIfIdle()
            guard id == listenID else { return }   // stopped while it was opening: no failure
            listenFailed("Voice input failed to start: \(error.localizedDescription)")
            EventLog.add("voice: listening failed to start: \(error.localizedDescription)")
            return
        }
        listeningForRoom = roomListen
        EventLog.add("voice: listening\(auto ? " (auto)" : "")\(listeningForRoom ? " for the room" : ""), \(recognizer == nil ? "dictation" : "recognizer") \(locale.identifier)")
        voice = SpokenLanguage.best(for: SpokenLanguage.base(locale.identifier(.bcp47)))
        if ListeningLanguage.shared.chosen == nil { noteFallback(locale) }
        transcript = ""
        roomHeardText = ""
        mode = .listening
        armTimer(listeningForRoom ? Self.roomNoSpeechSeconds : Self.noSpeechSeconds, id: id, send: false)
    }

    private func listenFailed(_ text: String) {
        if roomListen { roomListenStopped = true }
        note(text)
    }

    /// What this listen has heard so far.
    private var heardSoFar: String { listeningForRoom ? roomHeardText : transcript }

    private func heard(_ text: String, isFinal: Bool, id: Int) {
        guard mode == .listening, id == listenID else { return }
        // The recognizer keeps reporting the same words while the user is silent. Only new words restart the
        // pause timer; otherwise the pause never ends and the question is never sent on its own.
        let changed = text != heardSoFar
        if listeningForRoom { roomHeardText = text } else { transcript = text }
        if isFinal {
            finishListening(send: true, why: "recognizer final")
        } else if !text.isEmpty, changed {
            heardAt = Date()
            // A finished sentence (the recognizer wrote its full stop or question mark) needs a shorter pause.
            let ended = caramelChosen && text.last.map { ".?!".contains($0) } == true
            armTimer(ended ? Self.endedSilenceSeconds : Self.silenceSeconds, id: id, send: true)
        }
    }

    private func recognitionEnded(_ error: Error?, id: Int) {
        guard mode == .listening, id == listenID else { return }
        let heardNothing = heardSoFar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        finishListening(send: true, why: "recognizer ended\(error.map { ": \($0.localizedDescription)" } ?? "")")
        if heardNothing, let error {
            note("Voice input stopped: \(error.localizedDescription)")
        }
    }

    private func armTimer(_ seconds: Double, id: Int, send: Bool) {
        silenceTimer?.cancel()
        silenceTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.mode == .listening, id == self.listenID else { return }
            self.finishListening(send: send, why: send ? "pause" : "nothing said")
        }
    }

    /// Releases the microphone and the audio session, then (optionally) sends the transcript.
    private func finishListening(send: Bool, why: String) {
        guard mode == .listening else {
            if opening { listenID += 1 }
            return
        }
        EventLog.add("voice: listening ended (\(why)), send \(send), heard \(heardSoFar.count) chars, chat ready \(chat?.phase == .ready)")
        listenID += 1
        silenceTimer?.cancel()
        silenceTimer = nil
        capture.stop()
        dictation.stop()
        mode = .idle
        // Kept when the answer is about to be spoken: closing and opening it again costs time.
        if !(send && caramelChosen && speakAnswers && !listeningForRoom && !heardSoFar.isEmpty) { deactivateSessionIfIdle() }

        let prompt = heardSoFar.trimmingCharacters(in: .whitespacesAndNewlines)
        transcript = ""
        roomHeardText = ""
        if listeningForRoom {
            // Room listening: the words go to the room (RoomTalk checks them for echo and duplicates first).
            listeningForRoom = false
            if send, !prompt.isEmpty { onRoomHeard?(prompt) }
            return
        }
        // A card is asking (send this Slack message? store this event?): a short yes or no answers it by voice.
        if let chat, chat.agentRunner.pendingConfirm != nil, handsFree {
            if send, !prompt.isEmpty {
                cardWaits = 0
                let calls = chat.agentRunner.pendingConfirm?.callChoices ?? []
                if !calls.isEmpty {
                    // "Who should I call?": a name, "the second one", "mobile"; for one person a clear yes.
                    let answer = VoiceConfirm.reading(prompt, button: "Call")
                    if answer != .no, let e = CallCore.answered(calls, prompt, yes: answer == .yes) {
                        EventLog.add("voice: call card answered by voice")
                        chat.agentRunner.callCurrent(e)
                        return
                    }
                    if answer == .yes || answer == .other && prompt.split(separator: " ").count <= 2 && CallCore.asked(prompt) == nil {
                        sayAside(calls.count == 1 ? "Say yes, or cancel." : "Say the name, first or second, or cancel.")
                        return
                    }
                }
                switch VoiceConfirm.reading(prompt, button: chat.agentRunner.pendingConfirm?.confirmLabel) {
                case .yes:
                    EventLog.add("voice: card confirmed by voice")
                    chat.agentRunner.confirmCurrent()
                    listenSoonUnlessSpeaking()
                    return
                case .no:
                    EventLog.add("voice: card cancelled by voice")
                    chat.agentRunner.cancelCurrent()
                    listenSoonUnlessSpeaking()
                    return
                case .other where prompt.split(separator: " ").count <= 2 && calls.isEmpty:
                    // One or two words the app does not know are not a new request: the card stays and asks again.
                    EventLog.add("voice: card kept, the answer was not understood (\(VoiceConfirm.shape(prompt)))")
                    sayAside("Say yes, or cancel.")
                    return
                case .other:
                    // Something else was asked: the card is dropped without a spoken word and the request goes on.
                    EventLog.add("voice: card dropped, a new request was spoken (\(VoiceConfirm.shape(prompt)))")
                    asideMuted = true
                    chat.agentRunner.cancelCurrent()
                    asideMuted = false
                }
            } else if why == "nothing said", cardWaits < 5 {
                // The card still waits for a word: keep the conversation going, for about a minute.
                cardWaits += 1
                listenAgainIfHandsFree()
                return
            }
        }
        // Nothing sent (silence, an empty tap, an interruption): the hands-free conversation ends here.
        guard send, !prompt.isEmpty, let chat, chat.phase == .ready else { handsFree = false; return }
        #if VOICE_REMOTE
        // A command for the board or an app to open: Voice Remote takes the microphone over while this app is still in
        // front, since iOS lets no app open it from the background.
        if PendantHIDBridge.isAvailable, ChatScroll.command(prompt) == nil, let order = PendantHIDCore.remoteOrder(for: prompt)
               ?? RemoteTapper.order(for: prompt, inFront: true, atChat: true), order != .stop,
           !order.isForTheChat {
            handsFree = false
            Task { await VoiceRemote.shared.takeOver(order) }
            return
        }
        #endif
        sentByVoice = true
        let accepted = chat.send(prompt, byUser: true)   // turnStarted() runs inside when the turn really starts
        sentByVoice = false
        if !accepted { handsFree = false }
    }

    /// After a spoken yes or no: what came of it is usually said aloud (and listening follows that); if nothing is
    /// said within 3 s, listen again anyway.
    private func listenSoonUnlessSpeaking() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.listenAgainIfHandsFree()
        }
    }

    /// Said outside an answer in a hands-free conversation: a card's question, or what a tool did after a yes or no.
    /// The microphone is closed while it is said and opens again afterwards.
    private func sayAside(_ text: String) {
        guard handsFree, !asideMuted, !listeningForRoom else { return }
        guard speakAnswers else { listenAgainIfHandsFree(); return }   // nothing is said, but the answer is still heard
        let words = VoiceConfirm.spoken(text)
        guard !words.isEmpty else { return }
        if mode == .listening {
            finishListening(send: false, why: "the app speaks")
            handsFree = true
        }
        bargedIn = false
        ownSentences.insert(words)
        speak(words)
    }

    /// Hands-free: when the answer to a spoken question is over and has been read out (or cut), listen again.
    /// The microphone opens only after the voice has fallen silent, so it never hears the answer itself.
    private func listenAgainIfHandsFree() {
        guard handsFree, !resumeScheduled, answerDone, pending.isEmpty, mode == .idle, !synthesizer.isSpeaking else { return }
        // A tool's sheet is up (the Duo, 20 Dec 2026: the calendar editor opened, the microphone listened behind it,
        // heard nothing for 10 s and the conversation ended). Wait: onAllClosed calls this again.
        if chat?.agentRunner.showingSheet == true {
            EventLog.add("voice: listening waits for the open sheet")
            return
        }
        resumeScheduled = true
        let turn = turnID
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self else { return }
            self.resumeScheduled = false
            guard turn == self.turnID else { self.listenAgainIfHandsFree(); return }   // a newer turn is over already
            guard self.handsFree, self.answerDone, self.pending.isEmpty, self.mode == .idle,
                  !self.synthesizer.isSpeaking, self.chat?.agentRunner.showingSheet != true else { return }
            await self.startListening(auto: true)
        }
    }

    // MARK: Speaking

    /// In a spoken conversation the voice reads the start of an answer and the screen has all of it (20 Dec
    /// 2026: "it's talking these long replies when answer already shows on screen").
    private static let spokenSentences = 2
    private var answerSentences = 0
    private func speakAnswer(_ sentence: String) {
        answerSentences += 1
        if answerSpoken, answerSentences > Self.spokenSentences {
            if answerSentences == Self.spokenSentences + 1 { EventLog.add("voice: the rest of the answer is on screen only") }
            return
        }
        speak(sentence)
    }

    private func answerPiece(_ piece: String) {
        guard voiceTurn else { return }
        for sentence in chunker.push(piece) { speakAnswer(sentence) }
    }

    private func answerFinished() {
        guard voiceTurn else { return }
        if let rest = chunker.flush() { speakAnswer(rest) }
        EventLog.add("voice: answer done, \(queuedCount) sentences queued, \(startedCount) started, speak switch \(speakAnswers), cut \(bargedIn)")
        voiceTurn = false
        answerDone = true
        finishSpeakingIfDrained()
    }

    private func speak(_ sentence: String) {
        guard speakAnswers, !bargedIn else { return }
        if mode != .speaking {
            guard mode == .idle else { return }
            do {
                try activateSession()
            } catch {
                // Say why once instead of staying silent without a word.
                if ChatSession.voiceTest { print("TF voice audio session failed: \(error.localizedDescription)") }
                EventLog.add("voice: audio session failed: \(error.localizedDescription)")
                if !notedSpeakFailure {
                    notedSpeakFailure = true
                    note("The answer could not be read aloud: \(error.localizedDescription)")
                }
                return
            }
            mode = .speaking
        }
        queuedCount += 1
        waiting.append((sentence, false, true))
        sayWaiting()
    }

    /// Hands the waiting sentences to their voices, in order: a change of voice waits until the other one is silent.
    private func sayWaiting() {
        while let (sentence, group, levels) = waiting.first {
            let byCaramel = caramelSpeaks(sentence, group: group)
            guard pending.isEmpty || byCaramel == !caramelTokens.isEmpty else { return }
            waiting.removeFirst()
            let own = ownSentences.remove(sentence) != nil
            if byCaramel {
                caramelCount += 1
                let token = CaramelToken()
                caramelTokens[caramelCount] = token
                pending.insert(ObjectIdentifier(token))
                #if SENSORS_ENABLED
                if group { faceToFaceUtterances.insert(ObjectIdentifier(token)) }
                #endif
                // One mood for the whole answer, from its first sentence: a change between two sentences sounds like
                // another speaker.
                if !answerMoodSet { answerMood = mood ?? VoiceMood.guess(sentence, current: .normal); answerMoodSet = true }
                caramelMoods[caramelCount] = answerMood
                if !group, queuedCount == 1 {
                    let line = String(format: "voice: first words ready %.2f s after the question, Caramel \(caramelMale ? "HAL" : "Lobster")", Date().timeIntervalSince(turnBegan))
                    EventLog.add(line)
                    if ChatSession.voiceTest { print("TF " + line) }
                    checkAudible(voiceName: "Caramel")
                }
                caramel.say(caramelCount, sentence, male: caramelMale, tone: answerMood.rawValue, levels: levels)
            } else {
                if !group, queuedCount == 1 {
                    // Why this answer is not in the Caramel voice (no words of the answer, only the detected language).
                    let setting = systemVoicePicked ? "a system voice" : "automatic or caramel"
                    EventLog.add("voice: system voice for this answer: Caramel files \(CaramelVoice.installed), loaded \(caramel.ready), voice setting \(setting), sentence language \(SpokenLanguage.detect(sentence) ?? "not clear")")
                }
                if !group { spokenOther = true }
                sayWithSystemVoice(sentence, group: group, levels: levels, own: own)
            }
        }
    }

    private func caramelStarted(_ id: Int) {
        if let mood = caramelMoods.removeValue(forKey: id) { heardMood = mood }
        #if SENSORS_ENABLED
        if caramelTokens[id].map({ faceToFaceUtterances.contains(ObjectIdentifier($0)) }) == true {
            if mode == .speaking { audible = true }
            return
        }
        #endif
        startedCount += 1
        if mode == .speaking { audible = true }
        guard startedCount == 1 else { return }
        var line = String(format: "voice: speaking %.2f s after the question was sent", Date().timeIntervalSince(turnBegan))
        if let heardAt, sentAfterSpeech { line += String(format: ", %.2f s after the last word was heard", Date().timeIntervalSince(heardAt)) }
        EventLog.add(line)
        if ChatSession.voiceTest { print("TF " + line) }
    }

    private func sayWithSystemVoice(_ sentence: String, group: Bool, levels: Bool, own: Bool = false) {
        let utterance = AVSpeechUtterance(string: sentence)
        if group {
            utterance.voice = spokenLanguage.voice(for: sentence, fallback: voice)
        } else if answerVoiceSet {
            utterance.voice = answerVoice
        } else if own {
            utterance.voice = spokenLanguage.voice(for: "", fallback: voice)   // the app's own words: no guessing
        } else {
            // One voice for the whole answer: the spoken language's for a spoken question, else by its first sentence.
            answerVoice = spokenLanguage.voice(for: answerSpoken ? "" : sentence, fallback: voice)
            answerVoiceSet = true
            utterance.voice = answerVoice
        }
        utterance.pitchMultiplier = 1.08   // a touch brighter than the flat default
        if CaramelVoice.muted { utterance.volume = 0 }
        pending.insert(ObjectIdentifier(utterance))
        #if SENSORS_ENABLED
        if group {
            faceToFaceUtterances.insert(ObjectIdentifier(utterance))
            if levels { spokenLevels.prepare(utterance, id: ObjectIdentifier(utterance)) }
            synthesizer.speak(utterance)
            return
        }
        #endif
        synthesizer.speak(utterance)
        if ChatSession.voiceTest {
            let session = AVAudioSession.sharedInstance()
            let route = session.currentRoute.outputs.map(\.portName).joined(separator: ", ")
            print("TF voice queued \(queuedCount): voice \(utterance.voice?.language ?? "default"), output \(route), volume \(Int(session.outputVolume * 100))%, switch \(speakAnswers)")
        }
        if queuedCount == 1 {
            EventLog.add("voice: first sentence queued, voice \(utterance.voice?.name ?? "system default")")
            checkAudible(voiceName: utterance.voice?.language ?? "system default")
        }
    }

    /// Silence without a reason is the worst outcome: say in the chat when the volume is at zero, or when the
    /// synthesizer accepted a sentence and never began it.
    private func checkAudible(voiceName: String) {
        let session = AVAudioSession.sharedInstance()
        if session.outputVolume < 0.05, !notedVolume {
            notedVolume = true
            note("The answer is being read aloud, but the volume is at zero. Raise it with the side buttons.")
        }
        let turn = turnID
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, turn == self.turnID, self.startedCount == 0, !self.bargedIn, self.speakAnswers else { return }
            let route = session.currentRoute.outputs.map(\.portName).joined(separator: ", ")
            EventLog.add("voice: did not start within 5 s")
            self.note("The voice did not start. Output: \(route.isEmpty ? "none" : route), volume \(Int(session.outputVolume * 100))%, voice \(voiceName).")
        }
    }

    /// Barge-in / mute: cuts speech immediately and skips the rest of the current answer.
    func stopSpeaking() {
        bargedIn = true
        pending.removeAll()
        waiting.removeAll()
        if !caramelTokens.isEmpty {
            caramelTokens.removeAll()
            caramelMoods.removeAll()
            caramel.stop()
        }
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        if mode == .speaking { mode = .idle }
        #if SENSORS_ENABLED
        faceToFaceUtterances.removeAll()
        spokenLevels.stop()
        faceToFaceFinished()
        #endif
        deactivateSessionIfIdle()
    }

    private func utteranceEnded(_ id: ObjectIdentifier) {
        pending.remove(id)
        lastSpeechEnd = Date()
        sayWaiting()
        if pending.isEmpty, !answerDone { audible = false }   // said all there is so far: the face thinks again
        finishSpeakingIfDrained()
        #if SENSORS_ENABLED
        spokenLevels.ended(id)
        if faceToFaceUtterances.remove(id) != nil, faceToFaceUtterances.isEmpty, !waiting.contains(where: \.group) { faceToFaceFinished() }
        #endif
    }

    #if SENSORS_ENABLED
    // MARK: Face to face

    /// Speaks one of Face to face's lines in this phone's own voice (Speak answers does not apply: the conversation
    /// is spoken). `done` runs once, when the last sentence has finished or speech was stopped.
    /// `levelsFromVoice`: the microphone does not hear this phone's voice, so the face moves with the voice itself.
    func speakFaceToFace(_ text: String, levelsFromVoice: Bool = false, done: @escaping () -> Void) {
        var cleaner = SentenceChunker()
        var sentences = cleaner.push(text)
        if let rest = cleaner.flush() { sentences.append(rest) }
        faceToFaceFinished()
        guard !sentences.isEmpty else { done(); return }
        if mode == .listening { finishListening(send: false, why: "face to face speaks") }
        if mode != .speaking {
            do {
                try activateSession()
            } catch {
                EventLog.add("voice: audio session failed for face to face: \(error.localizedDescription)")
                done()
                return
            }
            mode = .speaking
        }
        faceToFaceDone = done
        answerMoodSet = false
        waiting += sentences.map { ($0, true, levelsFromVoice) }
        sayWaiting()
    }

    private func faceToFaceFinished() {
        guard let done = faceToFaceDone else { return }
        faceToFaceDone = nil
        done()
    }
    #endif

    private func finishSpeakingIfDrained() {
        if mode == .speaking, answerDone, pending.isEmpty {
            if caramel.gaps > 0.05 {
                let line = String(format: "caramel: %.2f s of silence inside the answer, the next words came late", caramel.gaps)
                EventLog.add(line)
                if ChatSession.voiceTest { print("TF " + line) }
            }
            mode = .idle
        }
        deactivateSessionIfIdle()
        listenAgainIfHandsFree()
    }

    // MARK: Room talk

    /// Another phone's message is arriving: it is probably being spoken now, so the microphone stays closed for
    /// about as long as that takes (RoomSpeech.estimatedSpeechSeconds, counted from now). What this phone heard so
    /// far goes to the room (RoomTalk drops it if it is an echo of that message).
    func muteMic(for seconds: Double) {
        let until = Date().addingTimeInterval(seconds)
        if until > micMutedUntil { micMutedUntil = until }
        if mode == .listening && listeningForRoom { finishListening(send: true, why: "another phone speaks") }
    }

    /// Reads someone else's room message aloud, in a voice picked by its author (`key`) that is not this phone's own.
    func speakRoom(_ text: String, key: String) {
        let own = (spokenLanguage.chosen ?? voice ?? SpokenLanguage.best(for: SpokenLanguage.base(Locale.current.identifier)))?.identifier
        let code = SpokenLanguage.detect(text) ?? SpokenLanguage.base(Locale.current.identifier)
        var list = SpokenLanguage.choices(for: code).filter { $0.identifier != own }
        if list.isEmpty && SpokenLanguage.base(code) != "en" {
            list = SpokenLanguage.choices(for: "en").filter { $0.identifier != own }
        }
        let pick = list.isEmpty ? nil : list[RoomVoice.stableIndex(key: key, count: list.count)]
        roomSay(text, voice: pick, ownVoice: false, pitch: RoomVoice.pitch(key: key))
    }

    /// Reads this phone's own room reply aloud, in its own voice (after it was posted).
    func speakOwnRoomReply(_ text: String) {
        roomSay(text, voice: nil, ownVoice: true, pitch: 1.08)
    }

    private func roomSay(_ text: String, voice pick: AVSpeechSynthesisVoice?, ownVoice: Bool, pitch: Float) {
        var cleaner = SentenceChunker()
        var sentences = cleaner.push(text)
        if let rest = cleaner.flush() { sentences.append(rest) }
        guard !sentences.isEmpty else { return }
        if mode == .listening {
            // A question the user is asking this phone itself is not cut off; room listening gives way.
            guard listeningForRoom else { return }
            finishListening(send: true, why: "room speech")
        }
        if mode != .speaking {
            do {
                try activateSession()
            } catch {
                EventLog.add("voice: audio session failed for room speech: \(error.localizedDescription)")
                return
            }
            mode = .speaking
        }
        for sentence in sentences {
            let utterance = AVSpeechUtterance(string: sentence)
            utterance.voice = ownVoice ? spokenLanguage.voice(for: sentence, fallback: voice) : pick
            utterance.pitchMultiplier = pitch
            pending.insert(ObjectIdentifier(utterance))
            synthesizer.speak(utterance)
        }
    }

    private func startRoomTicker() {
        roomTicker?.cancel()
        roomListenStopped = false
        roomTicker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.roomTick()
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    /// Opens the microphone for the room when nothing is in the way, and closes it when the model starts writing
    /// (the microphone is never open while the model generates).
    private func roomTick() {
        guard roomListen else { return }
        if mode == .listening, listeningForRoom, chat?.phase != .ready {
            finishListening(send: true, why: "model busy")
            return
        }
        let now = Date()
        guard !roomListenStopped, !starting, mode == .idle, pending.isEmpty, !synthesizer.isSpeaking, answerDone,
              chat?.phase == .ready, now >= micMutedUntil,
              now.timeIntervalSince(lastSpeechEnd) >= Self.roomResumeAfterSpeech else { return }
        Task { await startListening(auto: true) }
    }

    // MARK: Audio session

    private func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        // Face to face set the session up for its engine already; changing it now would restart that engine.
        if faceToFaceHolds { try session.setActive(true); return }
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .duckOthers])
        try session.setActive(true)
    }

    private func deactivateSessionIfIdle() {
        guard !faceToFaceHolds, mode == .idle, pending.isEmpty, !synthesizer.isSpeaking else { return }
        caramel.rest()
        #if VOICE_REMOTE
        if VoiceRemote.shared.on { return }   // closing the session would end its microphone, also behind other apps
        #endif
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// iOS asks for the contacts on top of the app: that must not end a spoken conversation.
    private var systemQuestion = false

    @objc private nonisolated func interrupted(_ notification: Notification) {
        if notification.name == AVAudioSession.interruptionNotification,
           let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
           AVAudioSession.InterruptionType(rawValue: raw) != .began {
            return
        }
        let name = notification.name.rawValue
        Task { @MainActor in
            if self.mode != .idle { EventLog.add("voice: interrupted (\(name)) while \(self.mode)") }
            self.listensNext = false
            let keep = self.systemQuestion && self.handsFree
            self.handsFree = false
            self.finishListening(send: false, why: "interrupted")
            self.handsFree = keep
            if self.mode == .speaking { self.stopSpeaking() }
        }
    }

    /// The recognizer is the first on-device one in the user's language order. When that is not the
    /// phone's own language, say so once, so listening in another language is not mistaken for support.
    private func noteFallback(_ used: Locale) {
        let own = Locale.current
        guard let usedCode = used.language.languageCode?.identifier,
              let ownCode = own.language.languageCode?.identifier,
              usedCode != ownCode, notedFallback != usedCode else { return }
        notedFallback = usedCode
        let usedName = own.localizedString(forLanguageCode: usedCode) ?? usedCode
        let ownName = own.localizedString(forLanguageCode: ownCode) ?? ownCode
        Task {
            await ListeningLanguage.shared.load()
            note("Voice input is listening in \(usedName): on-device speech recognition is not installed for \(ownName). "
                 + (ListeningLanguage.shared.offers(ownCode) ? "To speak \(ownName), choose it in Settings, Voice, I speak."
                    : "Add the language under Settings > General > Keyboard > Dictation."))
        }
    }

    private func note(_ text: String) {
        chat?.messages.append(ChatMessage(role: .note, text: text))
    }
}

extension VoiceChat: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            #if SENSORS_ENABLED
            self.spokenLevels.began(id)
            #endif
            self.startedCount += 1
            if self.mode == .speaking { self.audible = true }
            if self.startedCount == 1 { EventLog.add("voice: speaking started") }
            if ChatSession.voiceTest { print("TF voice started \(self.startedCount)") }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        if ChatSession.voiceTest { print("TF voice finished one") }
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.utteranceEnded(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        if ChatSession.voiceTest { print("TF voice cancelled one") }
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.utteranceEnded(id) }
    }
}

/// Mic button sized and coloured to sit next to the send button in the composer bar.
struct VoiceMicButton: View {
    @ObservedObject var voice: VoiceChat
    #if VOICE_REMOTE
    @ObservedObject private var remote = VoiceRemote.shared
    private var remoteOn: Bool { remote.on }
    #else
    private let remoteOn = false
    #endif
    /// Whether a new voice prompt can be started (the chat is ready for input).
    let canListen: Bool

    var body: some View {
        let faceToFace = voice.mode == .idle && (voice.faceToFaceListening || remoteOn)
        let active = voice.mode != .idle || faceToFace
        let muted = self.muted
        Button { voice.micTapped() } label: {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(active ? .white : (canListen ? TFTheme.lavender : TFTheme.textDim))
                .frame(width: 44, height: 44)
                .background {
                    if voice.mode == .listening || faceToFace {
                        Circle().fill(TFTheme.hotpink)
                    } else if voice.mode == .speaking {
                        Circle().fill(TFTheme.deepMagenta)
                    } else {
                        Circle().fill(TFTheme.surfaceRaised)
                    }
                }
                .shadow(color: active ? TFTheme.magenta.opacity(0.45) : .clear, radius: 6)
        }
        .disabled(!active && !canListen && !muted)
        .accessibilityLabel(label)
    }

    private var muted: Bool {
        #if SENSORS_ENABLED
        return voice.faceToFaceTextOnly
        #else
        return false
        #endif
    }

    private var icon: String {
        switch voice.mode {
        case .idle: return voice.listensNext ? "hourglass" : voice.faceToFaceListening || remoteOn ? "waveform" : muted ? "mic.slash.fill" : "mic.fill"
        case .listening: return "waveform"
        case .speaking: return "speaker.slash.fill"
        }
    }

    private var label: String {
        switch voice.mode {
        case .idle: return voice.listensNext ? "Listens next, tap to cancel" : voice.faceToFaceListening || remoteOn ? "Stop listening" : muted ? "Listen again" : "Talk"
        case .listening: return "Stop listening and send"
        case .speaking: return "Stop speaking"
        }
    }
}
