// The words of face to face over the local Wi-Fi ("_lf-f2f._tcp"): the phone that speaks also sends its line, so the
// other phone does not depend on recognizing a loudspeaker's voice (Fold8 log, 16 Dec 2026: its recognizer returned no
// words for the Duo's speech, twice). One JSON object per line. Chirps and voices go on as before, and speech
// recognition stays the way to hear a phone with no link. The Android app's FaceLinkCore is the same, rule for rule.
#if SWIFT_PACKAGE || SENSORS_ENABLED
import Foundation

struct FaceLinkMessage: Codable, Equatable {
    enum Event: String, Codable {
        /// Who is at the other end of a new connection.
        case hello
        /// This phone's microphone heard the chirp of the phone whose id is in `text`: that phone can leave its chirps
        /// out while only the two of them talk.
        case heard
        /// `text` is what this phone heard a person at the table say: one phone understanding it is enough.
        case person
        /// This phone is preparing an answer to the person's line: the other one leaves it and does not time out.
        case claim
        /// This phone starts speaking; `text` is what it says. Sent as its START chirp plays.
        case start
        /// This phone has finished speaking. Sent when its DONE chirp has played.
        case done
        /// A person wants to speak (the Talk button on either phone): every phone stops and listens.
        case floor
        /// `text` is what the sender says next, sent while the other phone still speaks, which can work out its answer
        /// already: Fold8 needs 5 to 13 s for one.
        case next
        /// "Text only" was switched on (`text` is "text") or off ("voice") on the sender: this phone goes with it. A hello
        /// carries "text" too, so a phone that did not follow can say so.
        case mode
        /// Shared work: `data` is one FaceWorkWire piece (a plan, a part, a review, the joined page), `text` is empty.
        case work
        /// Phone battery, thermal state, memory, loaded model and optional Wi-Fi speed (PhoneStatusSnapshot JSON).
        case status
    }

    static let textMode = "text"
    static let voiceMode = "voice"

    static let version = 1
    static let maxBytes = 16_384
    static let maxText = 4_000

    var v = FaceLinkMessage.version
    /// The sender's LF-CHIRP id.
    var id: Int
    /// A random name for this run of face to face, so a restarted phone's numbers are not taken for repeats.
    var sid: String
    var seq: Int
    var event: Event
    var text: String?
    /// Figures that go with a START, as JSON, for the phone asked to draw them.
    var data: String? = nil

    func encoded() -> Data? {
        guard var data = try? JSONEncoder().encode(self) else { return nil }
        data.append(0x0A)
        return data
    }

    /// nil for anything that is not a well-formed message of this version.
    static func decode(_ line: Data) -> FaceLinkMessage? {
        guard line.count <= maxBytes, let m = try? JSONDecoder().decode(FaceLinkMessage.self, from: line),
              m.v == version, (1...63).contains(m.id), !m.sid.isEmpty, m.sid.count <= 32, m.seq >= 0,
              (m.text?.count ?? 0) <= maxText, (m.data?.count ?? 0) <= maxText else { return nil }
        return m
    }
}

/// Which messages count. Each is taken once (two phones may hold two connections), never this phone's own, and only
/// from a phone at this table: one whose chirp this microphone heard in the last ten minutes. A START that comes
/// before the first chirp is decoded (the chirp takes half a second) waits for it up to three seconds.
struct FaceLinkGate {
    static let atTableSeconds = 600.0
    static let holdSeconds = 3.0

    let myId: Int
    /// Text only: no chirps are played, so the phones named in Settings count instead. Empty while it is off.
    let textIds: Set<Int>
    private var chirpAt: [Int: Double] = [:]
    private var lastSeq: [String: Int] = [:]
    private var held: [Int: (message: FaceLinkMessage, at: Double)] = [:]

    init(myId: Int, textIds: Set<Int> = []) {
        self.myId = myId
        self.textIds = textIds
    }

    func isAtTable(_ id: Int, at t: Double) -> Bool {
        chirpAt[id].map { t - $0 <= Self.atTableSeconds } ?? false
    }

    /// The same words of a person, heard by both phones: two recognizers may write them differently, so within four
    /// seconds any two lines are the same one, within ten seconds lines that are alike.
    static func samePersonLine(_ a: String, _ b: String, secondsApart: Double) -> Bool {
        secondsApart < 4 || (secondsApart < 10 && RoomText.similarity(a, b) >= 0.5)
    }

    mutating func receive(_ m: FaceLinkMessage, at t: Double) -> FaceLinkMessage? {
        guard m.id != myId, m.seq > lastSeq[m.sid] ?? -1 else { return nil }
        lastSeq[m.sid] = m.seq
        // `heard` only tells this phone that its own chirps arrive; the sender may not have chirped yet.
        if m.event == .hello || m.event == .heard { return m }
        // Shared work comes only from paired phones, and the job gave this one its part whether or not its chirp was
        // heard here: held back, a plan or page sent before the first chirp would be lost (codexmb, 18 Dec 2026).
        if m.event == .work || m.event == .status { return m }
        if isAtTable(m.id, at: t) {
            chirpAt[m.id] = t   // still talking with each other
            return m
        }
        if textIds.contains(m.id) { return m }
        if m.event == .start { held[m.id] = (m, t) }
        if m.event == .done { held[m.id] = nil }
        return nil
    }

    /// Any chirp from a phone puts it at the table; returns its START that was waiting for that, if it is still fresh.
    mutating func heardChirp(_ id: Int, at t: Double) -> FaceLinkMessage? {
        guard id != myId else { return nil }
        chirpAt[id] = t
        guard let h = held.removeValue(forKey: id), t - h.at <= Self.holdSeconds else { return nil }
        return h.message
    }
}
#endif
