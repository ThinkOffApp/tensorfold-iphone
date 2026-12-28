import Foundation

/// The guide that sets up Remote (27 Dec 2026: "guide to the right setting to change, do the whole process and
/// check that it works instead of just having buttons"). Here is what it decides: which step is not proven yet, and what
/// the person reads and can tap now. A step counts only when something was seen to work: iOS tells no app whether
/// AssistiveTouch is on, and the pendant's radio link is there before it is paired.
/// RemoteSetupGuide fills in the facts, RemoteSetupView shows the row.
public enum RemoteSetup {
    public enum Step: Int, CaseIterable, Sendable {
        case pendant = 1, pair, pointer, listen, page, home

        public var title: String {
            switch self {
            case .pendant: return "Turn on the pendant"
            case .pair: return "Pair it"
            case .pointer: return "Turn on AssistiveTouch"
            case .listen: return "Let it listen"
            case .page: return "Move a page"
            case .home: return "Go home and come back"
            }
        }

        /// Without voice control the guide ends when the pointer was seen to work. `quick`: this person did all of it
        /// before and only wants to listen again; the practice is then a choice.
        public static func all(voice: Bool, quick: Bool = false) -> [Step] {
            !voice ? [.pendant, .pair, .pointer] : quick ? [.pendant, .pair, .pointer, .listen] : allCases
        }
    }

    // MARK: What is known

    public enum Radio: Equatable, Sendable { case idle, off, refused, searching, near }
    /// What the pendant said to a command that does nothing visible. `cable`: it is set to work by cable; `switching`: it
    /// starts again for Bluetooth; `onlyCable`: it cannot be switched.
    public enum PairAnswer: Equatable, Sendable { case none, silent, cable, switching, onlyCable }
    public enum Pointer: Equatable, Sendable {
        case unknown, checking, arrived
        /// Two clicks were sent and none came. `opened`: the person has been to the setting before.
        case missing(opened: Bool)
        case touched            // something else touched the screen during the check
        case byHand             // iOS did not open the setting
    }
    /// `noAnswer`, `taken`, `idle`: it did listen, and why it ended.
    public enum Voice: Equatable, Sendable { case notStarted, on, refused, noEnglish, noAnswer, noMicrophone, taken, idle }
    /// The way to English speech on an iPhone without it, one page each.
    public enum English: Equatable, Sendable { case keyboard, dictation, ready, notYet }
    public enum Doubt: Equatable, Sendable { case page, home }
    /// The same thing failed again and again: something else to try.
    public enum Advice: Equatable, Sendable { case replug, toggle, stuck }

    /// Times are seconds since something began; nil: it is not going on.
    public struct Facts: Equatable, Sendable {
        public var voiceBuild = true
        public var quick = false
        public var radio = Radio.idle
        public var sinceNear: Double?           // since the pendant was last near; 0 while it is
        public var wasNear = false              // since the guide was opened
        public var looking: Double?
        public var paired = false
        public var pairAnswer = PairAnswer.none
        public var pairingForgotten = false
        public var freshPower = false           // it got power so lately that it still accepts a new iPhone
        public var pairWanted = false           // "Pair now" was tapped, the pendant is not connected yet
        public var askedToPair: Double?
        public var showDevices = false
        public var fullScreen = true
        public var pointer = Pointer.unknown
        public var doubt: Doubt?                // shown for a moment before the pointer is checked again
        public var advice: Advice?
        public var voice = Voice.notStarted
        public var english: English?
        public var waitingForWords: Double?
        public var heardElse = false            // a moment ago
        public var heard = false
        public var moving = false
        public var pageMoved = false
        public var pageTouched = false
        public var homeWorked = false
        public var homeFailures = 0
        public var homeByHand = false
        public init() {}
    }

    /// The guide itself asks for the pendant to be unplugged and plugged in again: that long away is no step back.
    public static let awaySeconds = 30.0
    /// A short gap in the radio is not worth a word either.
    public static let gapSeconds = 6.0
    public static let notFoundSeconds = 8.0, notFoundLongSeconds = 25.0
    public static let notPairedSeconds = 10.0
    public static let notHeardSeconds = 8.0, notHeardLongSeconds = 24.0

    public static func isDone(_ step: Step, _ f: Facts) -> Bool {
        switch step {
        case .pendant:
            if f.radio == .near { return true }
            guard f.radio != .off, f.radio != .refused else { return false }
            let mayBeUnplugged = f.pairAnswer != .none || f.pairingForgotten || f.pairWanted || f.askedToPair != nil || f.advice == .replug
            return (f.sinceNear ?? .infinity) < (mayBeUnplugged ? awaySeconds : f.paired ? gapSeconds : 0)
        case .pair: return f.paired
        case .pointer: return f.pointer == .arrived
        case .listen: return f.voice == .on && (f.heard || f.quick)
        case .page: return f.pageMoved || f.quick
        case .home: return f.homeWorked || f.quick
        }
    }

    public static func steps(_ f: Facts) -> [Step] { Step.all(voice: f.voiceBuild, quick: f.quick) }

    /// The first step that is not proven; nil: everything works.
    public static func step(_ f: Facts) -> Step? { steps(f).first { !isDone($0, f) } }

    /// What to do after the `n`th failure in a row; nil: the same again is still worth it.
    public static func advice(after n: Int) -> Advice? { n < 2 ? nil : n == 2 ? .replug : n == 3 ? .toggle : .stuck }

    // MARK: What is shown

    public enum Action: String, Sendable {
        case look = "Look for it", openAppSettings = "Open Settings", didIt = "I have done that", getHelp = "Get help",
             pair = "Pair now", showDevices = "Pair it in Settings instead", openDevices = "Open Bluetooth devices",
             switchToBluetooth = "Switch it to Bluetooth",
             showAssistiveTouch = "Show me the AssistiveTouch switch", openAssistiveTouch = "Open AssistiveTouch",
             checkPointer = "Check again", checkPointerAgain = "Check the pointer again",
             startListening = "Start listening", listenAgain = "Start listening again", englishSteps = "Show the steps again",
             stopListening = "Stop listening", practice = "Practice again", done = "Done", close = "Close"
    }

    public enum State: String, CaseIterable, Sendable {
        case plugIn, looking, gone, notFound, notFoundLong, bluetoothOff, bluetoothRefused
        case meeting, askPair, pairReplug, pairNoLink, pairWaiting, pairFailed, pairInSettings, pairForgotten, cable, switching, onlyCable
        case pointerWaiting, notFullScreen, pointerChecking, pointerOff, pointerFailed, pointerTouched, pointerByHand, pageStill, homeFailed
        case adviceReplug, adviceToggle, stuck
        case startListening, voiceRefused, englishKeyboard, englishDictation, englishReady, englishNotYet, noMicrophone, voiceTaken, voiceIdle
        case sayScroll, heardElse, notHeard, notHeardLong
        case pageMoving, sayScrollAgain, pageTouched
        case sayHome, homeElse, homeStill, homeByHand
        case finished, ready, finishedWithoutVoice
    }

    public struct Row: Equatable, Sendable {
        public let step: Step?
        public let text: String
        /// What to say aloud, shown large.
        public var say: String?
        /// What can be said from now on.
        public var examples: [String] = []
        /// Smaller, under the text: where a setting is, or what to do when the text does not fit.
        public var hint: String?
        public var button: Action?
        public var small: [Action] = []
        /// Something is going on by itself: nothing to tap.
        public var busy = false
    }

    private static let appPage = "Settings opens on the page of this app. Go back to its first page."
    private static let threeMinutes = "It accepts a new iPhone only for 3 minutes after it gets power."
    private static let examples = ["scroll down", "go home", "open Notes", "type hello", "search for pizza", "stop listening"]
    private static let startAgain = "Speak English. It stops after 10 minutes without a command. To start again: Settings, Hardware, Remote."

    public static func row(_ state: State) -> Row {
        switch state {
        case .plugIn:
            return Row(step: .pendant, text: "Plug the pendant into power now. If it is plugged in already, unplug it and plug it in again.",
                       hint: "The pendant is a small extra device from LocalFrontier with a USB-C socket. Remote needs it. A phone charger gives it power.",
                       button: .look)
        case .looking:
            return Row(step: .pendant, text: "Plug the pendant into power and keep it near your iPhone.",
                       hint: "Looking for it. It is a small extra device from LocalFrontier with a USB-C socket.", busy: true)
        case .gone:
            return Row(step: .pendant, text: "The pendant went away. Is it still plugged in?", hint: "Looking for it.", busy: true)
        case .notFound:
            return Row(step: .pendant, text: "I cannot find the pendant. Unplug it, plug it in again and hold it close.", hint: "Still looking.", busy: true)
        case .notFoundLong:
            return Row(step: .pendant, text: "Still not found. Try another cable and another charger.",
                       hint: "Still looking. If it belongs to another phone too, switch off Bluetooth there.", small: [.getHelp], busy: true)
        case .bluetoothOff:
            return Row(step: .pendant, text: "Bluetooth is off. Swipe down from the top right corner and tap the Bluetooth sign.",
                       hint: "The guide goes on by itself.", busy: true)
        case .bluetoothRefused:
            return Row(step: .pendant, text: "Let LocalFrontier use Bluetooth.", hint: "Switch on Bluetooth on the page that opens, then come back here.",
                       button: .openAppSettings)

        case .meeting:
            return Row(step: .pair, text: "One moment. Asking the pendant.", busy: true)
        case .askPair:
            return Row(step: .pair, text: "Tap Pair now. When your iPhone asks about LocalFrontier, tap Pair.", button: .pair)
        case .pairReplug:
            return Row(step: .pair, text: "Unplug the pendant and plug it in again. Then tap Pair now.", hint: threeMinutes, button: .pair)
        case .pairNoLink:
            return Row(step: .pair, text: "Waiting for the pendant. Keep it plugged in and near your iPhone.",
                       hint: "Then your iPhone asks about LocalFrontier: tap Pair.", busy: true)
        case .pairWaiting:
            return Row(step: .pair, text: "When your iPhone asks about LocalFrontier, tap Pair.", hint: "Waiting for the answer.", busy: true)
        case .pairFailed:
            return Row(step: .pair, text: "Not paired yet. Unplug the pendant, plug it in again and tap Pair now.",
                       hint: threeMinutes, button: .pair, small: [.showDevices])
        case .pairInSettings:
            return Row(step: .pair, text: "On the page that opens, tap Bluetooth Devices, then LocalFrontier. Then come back here.",
                       hint: threeMinutes + " The page is under Accessibility, Touch, AssistiveTouch, Devices.", button: .openDevices, small: [.pair])
        case .pairForgotten:
            return Row(step: .pair, text: "In the Settings app, open Bluetooth, tap the i next to LocalFrontier and choose Forget This Device. Then come back here.",
                       hint: appPage, button: .openAppSettings, small: [.didIt])
        case .cable:
            return Row(step: .pair, text: "This pendant is set to work by cable. Remote needs it on Bluetooth.",
                       hint: "The pendant then starts again, which takes a few seconds.", button: .switchToBluetooth)
        case .switching:
            return Row(step: .pair, text: "The pendant starts again. This takes a few seconds.", busy: true)
        case .onlyCable:
            return Row(step: .pair, text: "This pendant works only by cable, so Remote cannot use it.", hint: "It needs other software first.",
                       button: .close, small: [.getHelp])

        case .pointerWaiting:
            return Row(step: .pointer, text: "One moment.", busy: true)
        case .notFullScreen:
            return Row(step: .pointer, text: "Let LocalFrontier fill the whole screen, so that the pendant touches only this app.",
                       hint: "The guide goes on by itself.", busy: true)
        case .pointerChecking:
            return Row(step: .pointer, text: "The pendant tries to touch this page. Keep your fingers off the screen.", busy: true)
        case .pointerOff:
            return Row(step: .pointer, text: "AssistiveTouch lets the pendant touch the screen for you. Switch it on, leave it on and come back here.",
                       hint: "A small round button appears on the screen: that is normal. The switch is under Accessibility, Touch, AssistiveTouch.",
                       button: .openAssistiveTouch, small: [.checkPointer])
        case .pointerFailed:
            return Row(step: .pointer, text: "The pendant's touch did not arrive. The AssistiveTouch switch must be green and stay on. Switch it on and come back.",
                       hint: "It is under Accessibility, Touch, AssistiveTouch.", button: .openAssistiveTouch, small: [.checkPointer])
        case .pointerTouched:
            return Row(step: .pointer, text: "Something else touched the screen. Take your fingers off and check again.", button: .checkPointer,
                       small: [.showAssistiveTouch])
        case .pointerByHand:
            return Row(step: .pointer, text: "In the Settings app, open Accessibility, Touch, AssistiveTouch. Switch it on, leave it on and come back.",
                       hint: appPage, button: .openAppSettings, small: [.checkPointer])
        case .pageStill:
            return Row(step: .pointer, text: "I heard you, but the page did not move. Let us check the pointer again.", busy: true)
        case .homeFailed:
            return Row(step: .pointer, text: "The app is still here. Let us check the pointer again.", busy: true)
        case .adviceReplug:
            return Row(step: .pointer, text: "It still does not work. Unplug the pendant, wait a moment and plug it in again.",
                       hint: "Then it is checked again.", button: .checkPointer)
        case .adviceToggle:
            return Row(step: .pointer, text: "It still does not work. Switch AssistiveTouch off and on again, then come back here.",
                       hint: "It is under Accessibility, Touch, AssistiveTouch.", button: .openAssistiveTouch, small: [.checkPointer])
        case .stuck:
            return Row(step: .pointer, text: "This does not work yet, and it is not your fault. Restart your iPhone and try once more, or get help.",
                       button: .checkPointer, small: [.getHelp])

        case .startListening:
            return Row(step: .listen, text: "Tap Start listening. If your iPhone asks for the microphone and speech, allow both.", button: .startListening)
        case .voiceRefused:
            return Row(step: .listen, text: "Turn on Microphone and Speech Recognition for LocalFrontier.",
                       hint: "If the app closes, open it again and the guide goes on.", button: .openAppSettings)
        case .englishKeyboard:
            return Row(step: .listen, text: "Remote understands English only. In the Settings app, open General, Keyboard, Keyboards and add an English keyboard.",
                       hint: appPage, button: .openAppSettings, small: [.didIt])
        case .englishDictation:
            return Row(step: .listen, text: "Now open General, Keyboard in the Settings app and switch on Enable Dictation.",
                       hint: appPage, button: .openAppSettings, small: [.didIt])
        case .englishReady:
            return Row(step: .listen, text: "Good. Now tap Start listening.", button: .startListening)
        case .englishNotYet:
            return Row(step: .listen, text: "English speech is not ready yet. Your iPhone may still be downloading it. Try again in a few minutes.",
                       button: .startListening, small: [.englishSteps])
        case .noMicrophone:
            return Row(step: .listen, text: "The microphone did not start. Close other apps that use it and try again.", button: .startListening)
        case .voiceTaken:
            return Row(step: .listen, text: "Another app took the microphone. Close that app, then tap Start listening.", button: .startListening)
        case .voiceIdle:
            return Row(step: .listen, text: "Listening stopped, because there was no command for 10 minutes. Tap Start listening.", button: .startListening)
        case .sayScroll:
            return Row(step: .listen, text: "It listens. Say:", say: "scroll down", busy: true)
        case .heardElse:
            return Row(step: .listen, text: "I heard something else. Say only:", say: "scroll down", busy: true)
        case .notHeard:
            return Row(step: .listen, text: "I did not hear it. Say it in English, a little louder:", say: "scroll down", busy: true)
        case .notHeardLong:
            return Row(step: .listen, text: "I still do not hear it. If the bars do not move when you speak, a headset or car has the microphone: switch it off.",
                       say: "scroll down", button: .listenAgain)

        case .pageMoving:
            return Row(step: .page, text: "I heard you. Watch the page below.", hint: "Keep your fingers off the screen.", busy: true)
        case .sayScrollAgain:
            return Row(step: .page, text: "Say:", say: "scroll down", small: [.listenAgain, .checkPointerAgain], busy: true)
        case .pageTouched:
            return Row(step: .page, text: "Something else touched the page. Take your fingers off and say:", say: "scroll down",
                       small: [.checkPointerAgain], busy: true)

        case .sayHome:
            return Row(step: .home, text: "Say:", say: "go home", hint: "Do not swipe yourself, wait for the pendant. Then open LocalFrontier again.",
                       small: [.listenAgain, .checkPointerAgain], busy: true)
        case .homeElse:
            return Row(step: .home, text: "I heard something else. Say only:", say: "go home", busy: true)
        case .homeStill:
            return Row(step: .home, text: "The app is still here. Say it once more:", say: "go home", small: [.checkPointerAgain], busy: true)
        case .homeByHand:
            return Row(step: .home, text: "I did not see the pendant do it. Say it again and keep your fingers off the screen:", say: "go home",
                       small: [.listenAgain, .checkPointerAgain], busy: true)

        case .finished:
            return Row(step: nil, text: "Remote works. Say this in any app:", examples: examples, hint: startAgain,
                       button: .done, small: [.checkPointerAgain, .stopListening])
        case .ready:
            return Row(step: nil, text: "Remote is listening. Say this in any app:", examples: examples, hint: startAgain,
                       button: .done, small: [.practice, .checkPointerAgain, .stopListening])
        case .finishedWithoutVoice:
            return Row(step: nil, text: "The pendant works. Tell the chat what it should do:", examples: ["go home", "open Notes"],
                       button: .done, small: [.checkPointerAgain])
        }
    }

    public static func state(_ f: Facts) -> State {
        guard let step = step(f) else { return !f.voiceBuild ? .finishedWithoutVoice : f.heard && f.pageMoved && f.homeWorked ? .finished : .ready }
        switch step {
        case .pendant:
            switch f.radio {
            case .off: return .bluetoothOff
            case .refused: return .bluetoothRefused
            case .idle, .searching, .near:
                guard let looking = f.looking else { return .plugIn }
                if looking < notFoundSeconds { return f.wasNear ? .gone : .looking }
                return looking < notFoundLongSeconds ? .notFound : .notFoundLong
            }
        case .pair:
            if f.pairingForgotten { return .pairForgotten }
            switch f.pairAnswer {
            case .cable: return .cable
            case .switching: return .switching
            case .onlyCable: return .onlyCable
            case .none, .silent: break
            }
            if f.pairWanted { return .pairNoLink }
            if let asked = f.askedToPair { return asked < notPairedSeconds ? .pairWaiting : .pairFailed }
            if f.showDevices { return .pairInSettings }
            return f.pairAnswer == .none ? .meeting : f.freshPower ? .askPair : .pairReplug
        case .pointer:
            if let doubt = f.doubt { return doubt == .page ? .pageStill : .homeFailed }
            switch f.advice {
            case .replug: return .adviceReplug
            case .toggle: return .adviceToggle
            case .stuck: return .stuck
            case nil: break
            }
            guard f.fullScreen else { return .notFullScreen }
            switch f.pointer {
            case .unknown, .arrived: return .pointerWaiting
            case .checking: return .pointerChecking
            case .missing(let opened): return opened ? .pointerFailed : .pointerOff
            case .touched: return .pointerTouched
            case .byHand: return .pointerByHand
            }
        case .listen:
            switch f.voice {
            case .notStarted: return .startListening
            case .refused: return .voiceRefused
            case .noMicrophone: return .noMicrophone
            case .taken: return .voiceTaken
            case .idle: return .voiceIdle
            case .noEnglish, .noAnswer:
                switch f.english ?? (f.voice == .noEnglish ? .keyboard : .notYet) {
                case .keyboard: return .englishKeyboard
                case .dictation: return .englishDictation
                case .ready: return .englishReady
                case .notYet: return .englishNotYet
                }
            case .on:
                if f.heardElse { return .heardElse }
                let waited = f.waitingForWords ?? 0
                return waited < notHeardSeconds ? .sayScroll : waited < notHeardLongSeconds ? .notHeard : .notHeardLong
            }
        case .page: return f.moving ? .pageMoving : f.pageTouched ? .pageTouched : .sayScrollAgain
        case .home:
            if f.heardElse { return .homeElse }
            return f.homeFailures > 0 ? .homeStill : f.homeByHand ? .homeByHand : .sayHome
        }
    }

    // MARK: The pointer check

    /// Two clicks, the second to the right of the first. A finger hardly ever makes that pattern. Nothing has to be aimed
    /// at: how far one step of the pointer goes on a screen is unknown.
    public enum PointerCheck {
        public struct Try: Equatable, Sendable { public let first: [String], second: [String] }
        /// The second try begins elsewhere, in case AssistiveTouch's own round button was in the way.
        public static let tries = [Try(first: ["home", "move 60 200 40"], second: ["move 100 0 40"]),
                                   Try(first: ["home", "move 140 320 40"], second: ["move 100 0 40"])]
        /// A touch may still arrive this long after the pendant's answer to "click".
        public static let late = 0.8
        static let right = 20.0, level = 20.0

        public struct Touch: Equatable, Sendable {
            public let x, y, at: Double
            public init(x: Double, y: Double, at: Double) { self.x = x; self.y = y; self.at = at }
        }
        public struct Click: Equatable, Sendable {
            public let sent, answered: Double
            public init(sent: Double, answered: Double) { self.sent = sent; self.answered = answered }
        }
        public enum Verdict: Equatable, Sendable { case arrived, nothing, touched }

        public static func verdict(_ touches: [Touch], _ clicks: [Click]) -> Verdict {
            guard !touches.isEmpty, clicks.count == 2 else { return .nothing }
            let hits = clicks.map { c in touches.filter { $0.at >= c.sent && $0.at <= c.answered + late } }
            guard hits[0].count + hits[1].count == touches.count, hits.allSatisfy({ $0.count <= 1 }) else { return .touched }
            guard let a = hits[0].first, let b = hits[1].first else { return .nothing }   // one click went into something else
            return b.x - a.x > right && abs(b.y - a.y) < level ? .arrived : .touched
        }
    }

    // MARK: Moving the page, going home

    /// The practice page is locked but for a spoken "scroll down": this far counts.
    public static let pageMoves = 100.0
    public static func pageMoved(from: Double, to: Double) -> Bool { to - from >= pageMoves }

    public enum PageVerdict: Equatable, Sendable { case moved, still, touched }
    /// A finger moves the page just as well. The pendant's stroke is one touch, begun while the pendant was at it; every
    /// other touch on the page (`touches`: when each began) is a finger's, and then the page proves nothing.
    public static func pageVerdict(moved: Bool, touches: [Double], stroke: PointerCheck.Click) -> PageVerdict {
        let own = touches.filter { $0 >= stroke.sent && $0 <= stroke.answered + PointerCheck.late }
        if own.count != touches.count || own.count > 1 { return .touched }
        return moved ? .moved : .still
    }

    /// The pendant's stroke and the app leaving the front belong together; a swipe by hand comes at any time.
    public static let homeTogether = 1.5
    public static func wentHome(stroke: Double?, left: Double?) -> Bool {
        guard let stroke, let left else { return false }
        return abs(stroke - left) <= homeTogether
    }

    /// iOS tells nobody when AssistiveTouch is switched off, and what the pendant does behind another app is not seen: so
    /// a proof is good for two minutes, and only until the person has been elsewhere.
    public static let proofSeconds = 120.0
    public static func isFresh(proof: Double?, now: Double, left: Double?, homeStroke: Double?) -> Bool {
        guard let proof, now - proof < proofSeconds else { return false }
        return (left ?? -.infinity) < proof || wentHome(stroke: homeStroke, left: left)
    }

    // MARK: The row in Hardware

    public struct Glance: Equatable, Sendable {
        public var voiceBuild = true
        public var everFinished = false         // decides only whether something can be missing, never that it works
        public var pointerFresh = false         // seen to work a moment ago
        public var pendantHere = false
        public var unpaired = false
        public var pointerLost = false
        public var listening = false
        public init() {}
    }

    public struct Badge: Equatable, Sendable {
        public let text: String
        public var works = false
        /// One line and a button when something that worked is lost, or when it only has to be started again.
        public var line: String?
        public var starts = false
    }

    public static func badge(_ g: Glance) -> Badge {
        guard g.everFinished else { return Badge(text: "Set up") }
        guard g.pendantHere else { return Badge(text: "Pendant off", line: "The pendant is off or too far away.") }
        if g.unpaired { return Badge(text: "Not paired", line: "The pendant is not paired with your iPhone.") }
        if g.pointerLost { return Badge(text: "No pointer", line: "The pendant's last touch did not arrive.") }
        if g.voiceBuild, !g.listening { return Badge(text: "Off", line: "Remote is not listening.", starts: true) }
        if g.pointerFresh { return Badge(text: "Works", works: true) }
        return Badge(text: g.voiceBuild ? "Listening" : "Tap to check")
    }

    /// Why Voice Remote ended, from its own note.
    public static func ended(_ note: String?) -> Voice {
        switch note {
        case "Off: speech recognition does not answer.": return .noAnswer
        case "Off: another app took the microphone.", "Off: the microphone was lost.": return .taken
        case "Off: 10 minutes without a command.": return .idle
        default: return .notStarted
        }
    }
}
