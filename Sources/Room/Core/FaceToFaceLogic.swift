// Face to face: two phones and people around one table, no network. Speech carries the words, LF-CHIRP frames carry
// who speaks and when (LFChirp.swift). This file is the part with no audio: whose line a stretch of speech is, the
// phone-name list, the turn rules (RoomTurns, run locally) and the model's prompt.
// The app compiles this file only with SENSORS_ENABLED=YES (project.yml); `swift test` on a Mac always builds it.
#if SWIFT_PACKAGE || SENSORS_ENABLED
import Foundation

/// "Phones: 2=Fold8, 3=Pixel": which chirp id is which phone. The same list rules as "Phones in this room"
/// (RoomPhones): comma-separated, each entry trimmed and without "@", empty entries dropped, the first of repeated ids
/// kept. An entry is `id=name` (":" works too); an id outside 1-63 or without a name is dropped. Names keep their case
/// (they are said aloud and shown); matching a name in speech is case-insensitive anyway.
enum FacePhones {
    static func parse(_ text: String) -> [Int: String] {
        var out: [Int: String] = [:]
        for part in text.split(separator: ",") {
            let entry = RoomText.bareHandle(String(part))
            guard let sep = entry.firstIndex(where: { $0 == "=" || $0 == ":" }) else { continue }
            let idText = entry[..<sep].trimmingCharacters(in: .whitespaces)
            let name = RoomText.bareHandle(String(entry[entry.index(after: sep)...]))
            guard let id = Int(idText), LFChirp.idRange.contains(id), !name.isEmpty, out[id] == nil else { continue }
            out[id] = name
        }
        return out
    }

    static func name(of id: Int, in names: [Int: String]) -> String { names[id] ?? "Phone \(id)" }

    /// The list with one phone added or renamed; a name stands there once.
    static func adding(_ id: Int, _ name: String, to text: String) -> String {
        let clean = String(RoomText.bareHandle(name.map { ",=:\n".contains($0) ? " " : String($0) }.joined()).prefix(40))
        guard LFChirp.idRange.contains(id), !clean.isEmpty else { return text }
        var all = parse(text).filter { $0.value.lowercased() != clean.lowercased() }
        all[id] = clean
        return all.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
    }

    /// The id of a phone that joins a group where `taken` are in use: its own, or the lowest free one. Both phones
    /// work it out for themselves.
    static func joiningId(_ own: Int, taken: [Int]) -> Int {
        taken.contains(own) ? LFChirp.idRange.first { !taken.contains($0) } ?? own : own
    }

    /// The handle a phone has in the turn rules (RoomTurns compares handles).
    static func handle(_ id: Int) -> String { "lfchirp-\(id)" }
}

/// Who holds the floor, from the chirps heard: the stretch of speech between START and DONE from phone X (or 30 s
/// after the START) is phone X's line; speech with no START active is a person's.
///
/// Speech is cut into segments. A segment's owner is fixed when it opens, so the words speech recognition delivers
/// for it later belong to that owner, whatever has happened since. A START from another phone closes the open
/// segment and opens one owned by that phone; its DONE (or 30 s) closes that and opens a person's segment again.
struct FaceToFaceFloor {
    static let maxPhoneSeconds = 30.0

    struct Segment: Equatable {
        var serial: Int
        var owner: FaceSpeaker
        var opened: Double
    }

    let myId: Int
    private(set) var current: Segment

    init(myId: Int, at t: Double = 0) {
        self.myId = myId
        current = Segment(serial: 0, owner: .person, opened: t)
    }

    /// The phone speaking now, if any.
    var phoneSpeaking: Int? {
        if case .phone(let id) = current.owner { return id }
        return nil
    }

    /// A chirp heard at `t` (seconds). Returns the segment it closed, or nil when the floor did not change.
    /// This phone's own id and HELLO frames never change the floor.
    mutating func chirp(_ m: LFChirp.Message, at t: Double) -> Segment? {
        guard m.id != myId else { return nil }
        switch m.event {
        case .start:
            // A START from the phone already speaking is a repeat; from another phone it takes the floor.
            if current.owner == .phone(m.id) { return nil }
            return open(.phone(m.id), at: t)
        case .done:
            guard current.owner == .phone(m.id) else { return nil }
            return open(.person, at: t)
        case .hello:
            return nil
        }
    }

    /// A phone's line ends 30 s after its START even without a DONE. Returns the closed segment.
    mutating func expire(now t: Double) -> Segment? {
        guard phoneSpeaking != nil, t - current.opened >= Self.maxPhoneSeconds else { return nil }
        return open(.person, at: t)
    }

    /// Closes the open segment and opens a person's one (a pause after a person's words, this phone's own turn).
    /// While a phone holds the floor the segment is not cut: its line runs to its DONE.
    mutating func cutPerson(at t: Double) -> Segment? {
        guard current.owner == .person else { return nil }
        return open(.person, at: t)
    }

    /// Closes the open segment whoever owns it and gives the floor back to people (this phone stops listening for
    /// its own turn; the other phone's half-heard line ends with what was heard).
    mutating func reset(at t: Double) -> Segment {
        open(.person, at: t)
    }

    private mutating func open(_ owner: FaceSpeaker, at t: Double) -> Segment {
        let closed = current
        current = Segment(serial: closed.serial + 1, owner: owner, opened: t)
        return closed
    }
}

/// Words per segment, until the segment is closed and its last words are in: then the finished line.
struct FaceToFaceHearing {
    private(set) var floor: FaceToFaceFloor
    private var owners: [Int: FaceSpeaker] = [:]

    init(myId: Int, at t: Double = 0) {
        floor = FaceToFaceFloor(myId: myId, at: t)
        owners[floor.current.serial] = floor.current.owner
    }

    mutating func chirp(_ m: LFChirp.Message, at t: Double) -> FaceToFaceFloor.Segment? { track(floor.chirp(m, at: t)) }
    mutating func expire(now t: Double) -> FaceToFaceFloor.Segment? { track(floor.expire(now: t)) }
    mutating func cutPerson(at t: Double) -> FaceToFaceFloor.Segment? { track(floor.cutPerson(at: t)) }
    mutating func reset(at t: Double) -> FaceToFaceFloor.Segment { track(floor.reset(at: t))! }

    private mutating func track(_ closed: FaceToFaceFloor.Segment?) -> FaceToFaceFloor.Segment? {
        if closed != nil { owners[floor.current.serial] = floor.current.owner }
        return closed
    }

    /// Speech recognition's final words for segment `serial`: the line, owned by whoever owned the segment when it
    /// opened, or nil for no words or an unknown or already finished segment.
    mutating func finished(serial: Int, text raw: String) -> FaceLine? {
        guard let owner = owners.removeValue(forKey: serial) else { return nil }
        if serial == floor.current.serial { owners[serial] = owner }   // still open: more words may come
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return FaceLine(speaker: owner, text: text)
    }

    /// Owner of a segment whose words have not been delivered yet.
    func owner(of serial: Int) -> FaceSpeaker? { owners[serial] }
}

/// Who answers, face to face: the Room talk rules (RoomTurns) run locally on the lines this phone heard. A person
/// line: named first, then a line naming the other phone is left to it, then Listen for people answers first, then the
/// phones alternate. A phone line is answered unless it names a third phone or is a greeting, so two phones talk with
/// each other (16 Dec 2026), at most `maxPhoneLines` phone lines in a row before a person speaks again.
struct FaceToFaceTurns {
    static let maxPhoneLines = FaceToFacePrompt.talkSteps.count
    /// What the person's last line started.
    private(set) var talk = FaceToFacePrompt.Talk.answer
    /// The person's last question, and the one "ask your friend about it" means.
    private var question: String?
    private(set) var about: String?
    private(set) var turns = RoomTurns()
    /// Phone lines, this phone's included, since the last person line.
    private(set) var phoneLines = 0
    /// The last phone line, this phone's included, asked something: then a lone "no" is an answer.
    private(set) var phoneAsked = false
    /// This phone asked the other one for the person, and its answer is still to come.
    private var awaitsAnswer = false

    /// This phone as the turn rules see it.
    static func me(id: Int, name: String, listensForPeople: Bool, phones: [Int: String]) -> RoomMe {
        RoomMe(handle: FacePhones.handle(id), name: name, listensForPeople: listensForPeople,
               otherPhones: phones.filter { $0.key != id }.sorted { $0.key < $1.key }.map { $0.value.lowercased() })
    }

    /// `speakerName` is the name of the phone that spoke a phone line, so naming itself does not count as naming
    /// a third phone.
    mutating func heard(_ line: FaceLine, me: RoomMe, speakerName: String? = nil,
                        peerPresent: Bool = true, lowestId: Bool = false, figures: Bool = false) -> RoomTurns.Decision {
        switch line.speaker {
        case .person:
            // Not a new start: a scrap of sound after a phone's line had ended the talk before its last part.
            if FaceToFacePrompt.isAside(line.text, afterQuestion: phoneAsked) { return .quiet(.phoneNotNamingMe) }
            phoneLines = 0
            phoneAsked = false
            awaitsAnswer = false
            let one = me.isNamed(in: line.text) != me.namesOtherPhone(in: line.text)
            talk = FaceToFacePrompt.talk(line.text, named: one)
            about = talk == .relay ? question : nil
            if talk != .relay { question = line.text }
            if talk == .handover, peerPresent { return .quiet(.namesOtherPhone) }   // it fetches, this one draws
            if let target = FaceToFacePrompt.relayTarget(line.text) {
                // "Ask Fold8 about it" is for the phone that does the asking, not for the one it names.
                if me.isNamed(in: target) { return .quiet(.namesOtherPhone) }
                if me.isNamed(in: line.text) || me.namesOtherPhone(in: target) { return .reply(.named) }
                // "Ask your friend about it": the phone that just spoke asks the other one.
                if let last = turns.lastPhone { return last == RoomText.handleKey(me.handle) ? .reply(.named) : .quiet(.notMyTurn) }
            }
            let decision = turns.receive(kind: .human, from: "person", text: line.text, me: me)
            // What is to be remembered goes to one phone, the one that is asked for it later: the lower id.
            if lowestId, FaceToFacePrompt.isMemory(line.text), decision != .quiet(.namesOtherPhone) { return .reply(.named) }
            // Do not wait four seconds for a silent phone between every pair of human questions.
            if decision == .quiet(.notMyTurn), me.listensForPeople, !peerPresent { return .reply(.firstListener) }
            return decision
        case .phone(let id):
            let room = turns.receive(kind: .phone, from: FacePhones.handle(id), text: line.text, me: me)
            if room == .own { return .own }
            phoneLines += 1
            phoneAsked = FaceToFacePrompt.asks(line.text)
            if figures { return .reply(.named) }
            if FaceToFacePrompt.isGreeting(line.text) { return .quiet(.phoneNotNamingMe) }
            if phoneLines > Self.maxPhoneLines { return .quiet(.capReached) }
            // One answer was asked for: the other phone speaks only when it is asked by name.
            if talk == .relay, awaitsAnswer, !phoneAsked {
                awaitsAnswer = false
                return .reply(.myTurn)
            }
            if talk == .answer || talk == .relay || talk == .handover {
                return phoneAsked && me.isNamed(in: line.text) ? .reply(.named) : .quiet(.phoneNotNamingMe)
            }
            if me.isNamed(in: line.text) { return .reply(.named) }
            var third = me
            if let speakerName { third.otherPhones.removeAll { $0 == speakerName.trimmingCharacters(in: .whitespaces).lowercased() } }
            return third.namesOtherPhone(in: line.text) ? .quiet(.namesOtherPhone) : .reply(.myTurn)
        }
    }

    /// This phone spoke `text` (an answer or its greeting).
    mutating func spoke(_ text: String, me: RoomMe) {
        _ = turns.receive(kind: .phone, from: me.handle, text: text, me: me)
        awaitsAnswer = talk == .relay && phoneLines == 0
        phoneLines += 1
        phoneAsked = FaceToFacePrompt.asks(text)
    }
}

/// The order of one turn of this phone, in seconds: START, 700 ms, speech, DONE.
enum FaceToFaceTiming {
    /// An Android phone starts its recognizer when it hears START and needs about half a second (16 Dec 2026).
    static let afterStartSeconds = 0.700
    /// A person line left to the other phone is answered here after all if no phone starts within this long.
    static let otherPhoneGraceSeconds = 4.0
    /// With a Wi-Fi link: how long another phone's "I'm answering" keeps this one from answering the same line.
    static let claimSeconds = 45.0
    /// One to one without chirps goes on this long after the last line; less than FaceLinkGate.atTableSeconds.
    static let oneToOneSeconds = 480.0
    /// The screen stays on this long after the last line.
    static let awakeSeconds = 600.0
    /// Between two phones' lines when they leave the chirps out: long enough for a person to come in (0.1 s was not).
    static let gapSeconds = 0.8
    /// A pause after another phone's DONE: its own detector is still muted from the chirp, and would miss a START.
    static let afterPhoneSeconds = 0.4
    /// The detector stays muted this long after this phone's own chirp ends.
    static let muteAfterPlaySeconds = 0.100
    /// A person's line ends after this long with no new words.
    static let personPauseSeconds = 1.2
    /// This phone waits for a quiet floor this long after the last words heard before it starts its own turn.
    static let quietBeforeTurnSeconds = personPauseSeconds + 0.15
    /// Text only: how long a line stands alone before the next one, in place of the time it takes to say it.
    static func readingSeconds(_ line: String) -> Double {
        min(6, max(1.2, Double(line.split(whereSeparator: \.isWhitespace).count) * 0.18))
    }
}
#endif
