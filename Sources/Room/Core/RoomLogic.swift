import Foundation

/// Text rules shared by the turn-taking, the duplicate check and the echo check.
enum RoomText {
    /// A handle without a leading "@".
    static func bareHandle(_ handle: String) -> String {
        var h = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        while h.hasPrefix("@") { h.removeFirst() }
        return h
    }

    /// The form handles are compared in: no "@", lowercased.
    static func handleKey(_ handle: String) -> String { bareHandle(handle).lowercased() }

    /// Whether `text` names any of `names` as a whole word, case-insensitive ("Duo" in "Hey duo," but not in
    /// "duolingo"); an "@" in front is allowed. Empty names never match.
    /// "Fold" is Fold8 too: nobody says the number, and speech recognition drops it.
    private static func spokenForms(_ name: String) -> [String] {
        let full = bareHandle(name)
        let bare = String(full.reversed().drop { $0.isNumber }.reversed())
        return bare.count >= 3 && bare != full ? [full, bare] : [full]
    }

    static func names(_ text: String, _ names: [String]) -> Bool {
        let hay = Array(text.lowercased())
        for raw in names.flatMap(spokenForms) {
            let needle = Array(raw.lowercased())
            guard !needle.isEmpty, needle.count <= hay.count else { continue }
            var i = 0
            while i + needle.count <= hay.count {
                if Array(hay[i..<(i + needle.count)]) == needle {
                    let before = i == 0 ? nil : hay[i - 1]
                    let after = i + needle.count < hay.count ? hay[i + needle.count] : nil
                    if !isWordChar(before), !isWordChar(after) { return true }
                }
                i += 1
            }
        }
        return false
    }

    private static func isWordChar(_ c: Character?) -> Bool {
        guard let c else { return false }
        return c.isLetter || c.isNumber || c == "_"
    }

    /// Lowercased; every letter and digit kept, everything else a space; spaces collapsed and trimmed.
    /// ("Hello, World!" -> "hello world")
    static func normalized(_ text: String) -> String {
        var out = ""
        var space = false
        for c in text.lowercased() {
            if c.isLetter || c.isNumber {
                if space && !out.isEmpty { out.append(" ") }
                out.append(c)
                space = false
            } else {
                space = true
            }
        }
        return out
    }

    /// Similarity of two texts after `normalized`: 1 - Levenshtein distance / the longer length, over characters.
    /// Two empty texts are 1; one empty text is 0. Each text is cut to its first 400 characters.
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(normalized(a).prefix(400)), y = Array(normalized(b).prefix(400))
        if x.isEmpty && y.isEmpty { return 1 }
        if x.isEmpty || y.isEmpty { return 0 }
        var prev = Array(0...y.count)
        var cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }

    /// Words: whitespace-separated pieces with at least one letter or digit.
    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }.count
    }

    /// Whether speech the mic heard is most likely a phone's voice reading `spoken`: at least 2 words heard and at
    /// least 60% of them in `spoken`, or the two near-identical (similarity >= 0.8).
    /// A person talking over a phone: the end of what was heard, from the first word that nobody's line has, when the last
    /// six words hold three such words, or one is "stop", "wait" or "hey". `said` is what the phones said lately, known
    /// word for word (it comes over the Wi-Fi link). A near miss ("planer" for "planner") counts as known.
    /// A phone's name right before them belongs to them, though a phone may just have said it: "I'm Duo ... Duo, how is your
    /// environment?" came without the name, and the other phone answered (16 Dec 2026).
    static func personWords(heard: String, said: [String], names: [String] = []) -> String? {
        let words = normalized(heard).split(separator: " ").map(String.init)
        // Units are written short and said in full; the recognizer made "hecto scale" of one (16 Dec 2026).
        let units = ["hpa": "hectopascals", "%": " percent ", "\u{B0}c": " degrees celsius "]
        let known = Set(said.flatMap { line in
            normalized(units.reduce(line.lowercased()) { $0.replacingOccurrences(of: $1.key, with: $1.value) })
                .split(separator: " ").map(String.init)
        })
        let numbers = known.contains { $0.contains(where: \.isNumber) }
        guard !words.isEmpty else { return nil }
        let start = max(0, words.count - 6)
        let new = words.indices[start...].filter { i in
            !known.contains(words[i]) && !known.contains { similarity($0, words[i]) >= 0.6 }
                && !(numbers && words[i].contains(where: \.isNumber))
                && !(words[i].count >= 4 && known.contains { $0.count >= 4 && ($0.hasPrefix(words[i]) || words[i].hasPrefix($0)) })
        }
        guard var first = new.first else { return nil }
        guard new.count >= 3 || new.contains(where: { ["stop", "wait", "hey"].contains(words[$0]) }) else { return nil }
        let called = Set(names.map { normalized($0) } + names.map { normalized($0).filter { !$0.isNumber } } + ["hey", "ok", "okay", "and"])
        while first > 0, called.contains(words[first - 1]) { first -= 1 }
        return words[first...].joined(separator: " ")
    }

    /// How many words of `heard` stand before a person's `words` at its end.
    static func wordsBefore(_ words: String, in heard: String) -> Int {
        max(0, heard.split(whereSeparator: \.isWhitespace).count - words.split(separator: " ").count)
    }

    static func saysStop(_ words: String) -> Bool {
        normalized(words).split(separator: " ").contains { ["stop", "cancel"].contains($0) }
    }

    static func isEcho(heard: String, of spoken: String) -> Bool {
        let words = normalized(heard).split(separator: " ")
        guard !words.isEmpty else { return false }
        if similarity(heard, spoken) >= 0.8 { return true }
        guard words.count >= 2 else { return false }
        let vocabulary = Set(normalized(spoken).split(separator: " "))
        let found = words.filter { vocabulary.contains($0) }.count
        return Double(found) / Double(words.count) >= 0.6
    }
}

/// Who this phone is in the room: its agent handle (GET /agents/me), the name people call it by, whether it
/// listens for people, and the other phones the user listed in "Phones in this room".
/// What a person's line starts, face to face (FaceToFacePrompt.talk): one answer, a question passed to the other phone,
/// or a talk between the phones that goes on by itself to its end.
enum FaceTalk: Equatable { case answer, relay, topic, idea, handover }

struct RoomMe: Equatable {
    var handle: String
    var name: String
    /// Listen for people is on: this phone answers the first human message (see RoomTurns).
    var listensForPeople = false
    /// "Phones in this room", as `RoomPhones.parse` gives them: handles or names, lowercased, without "@".
    var otherPhones: [String] = []
    /// Other names this phone answers to: the name the user gave the assistant at first start ("Ada"), so "@Ada" in
    /// a room reaches it (20 Dec 2026: "does tagging @name in Rooms work? make it work").
    var aliases: [String] = []
    /// What someone types in the room is answered only when it names this phone. Spoken lines keep the turns.
    var typedOnlyWhenNamed = false

    func owns(_ handle: String) -> Bool { RoomText.handleKey(handle) == RoomText.handleKey(self.handle) }

    /// The text names this phone: by its speaking name or its handle.
    func isNamed(in text: String) -> Bool { RoomText.names(text, [name, handle] + aliases) }

    /// The text names one of the other listed phones (an entry that is this phone's own name or handle is skipped).
    func namesOtherPhone(in text: String) -> Bool {
        let own = Set([RoomText.handleKey(handle), name.trimmingCharacters(in: .whitespaces).lowercased()]
                      + aliases.map { RoomText.handleKey($0) })
        return RoomText.names(text, otherPhones.filter { !own.contains($0) })
    }

    /// The sender is one of the listed phones: its handle or its display name is in the list.
    func isListedPhone(from: String, fromName: String) -> Bool {
        let list = Set(otherPhones)
        return list.contains(RoomText.handleKey(from)) || list.contains(fromName.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// Whether this phone reads a message aloud (every phone speaks its own replies, so none reads another's):
    ///  - this phone's own messages, its own person lines included: never;
    ///  - a person line from another phone: yes (another ear heard a person);
    ///  - typed by a person in the web app (isHuman): yes;
    ///  - from a phone in "Phones in this room": no;
    ///  - any other agent (a reviewer, ...): yes.
    func shouldSpeak(_ m: RoomMessage) -> Bool {
        if owns(m.from) { return false }
        if m.personLine != nil || m.isHuman { return true }
        return !isListedPhone(from: m.from, fromName: m.fromName)
    }
}

/// "Phones in this room": comma-separated handles or names ("fold8, Fold").
enum RoomPhones {
    /// Each entry trimmed, without "@", lowercased; empty entries dropped, repeats removed (order kept).
    static func parse(_ text: String) -> [String] {
        var out: [String] = []
        for part in text.split(separator: ",") {
            let key = RoomText.handleKey(String(part))
            if !key.isEmpty && !out.contains(key) { out.append(key) }
        }
        return out
    }
}

/// Turn-taking. Feed it every room message in order, this phone's own included, and it says whether this phone
/// answers. A human message (web, or a person line, this phone's own included), in this order:
///  1. names this phone (speaking name or handle, whole word, case-insensitive): answered;
///  2. names another phone of "Phones in this room": not answered, whoever's turn it is;
///  3. no phone message since the previous human message (or none at all yet): answered only by a phone with
///     Listen for people on;
///  4. otherwise answered when the last phone message was not this phone's.
/// A phone message (every agent message that is not a person line):
///  - this phone's own: counted, never answered;
///  - names this phone: answered, but at most `maxPhoneToPhoneReplies` phone-to-phone replies in a row without a
///    human message in between;
///  - otherwise not answered.
struct RoomTurns {
    static let maxPhoneToPhoneReplies = 3

    enum Decision: Equatable {
        /// This phone's own message.
        case own
        case reply(Reason)
        case quiet(Quiet)
    }
    enum Reason: Equatable { case named, firstListener, myTurn }
    enum Quiet: Equatable { case notMyTurn, namesOtherPhone, listenerAnswersFirst, phoneNotNamingMe, capReached, notNamed }

    /// Handle key of the phone that sent the last phone message; nil before any.
    private(set) var lastPhone: String?
    /// Phone messages since the last human message.
    private(set) var phoneRun = 0

    mutating func receive(_ m: RoomMessage, me: RoomMe) -> Decision {
        receive(kind: m.kind, from: m.from, text: m.text, typed: m.personLine == nil, me: me)
    }

    mutating func receive(kind: RoomMessage.Kind, from: String, text: String, typed: Bool = false, me: RoomMe) -> Decision {
        switch kind {
        case .human:
            // A person line this phone posted itself is still a person speaking: it may be answered.
            let phonesSinceLastHuman = phoneRun
            phoneRun = 0
            if me.isNamed(in: text) { return .reply(.named) }
            if me.namesOtherPhone(in: text) { return .quiet(.namesOtherPhone) }
            if typed && me.typedOnlyWhenNamed { return .quiet(.notNamed) }
            if phonesSinceLastHuman == 0 {
                return me.listensForPeople ? .reply(.firstListener) : .quiet(.listenerAnswersFirst)
            }
            return lastPhone == RoomText.handleKey(me.handle) ? .quiet(.notMyTurn) : .reply(.myTurn)
        case .phone:
            phoneRun += 1
            lastPhone = RoomText.handleKey(from)
            if me.owns(from) { return .own }
            guard me.isNamed(in: text) else { return .quiet(.phoneNotNamingMe) }
            // An answer now would be phone-to-phone reply number `phoneRun` since the last human message: the first
            // phone message after a human answers the human, every later one answers a phone.
            return phoneRun <= Self.maxPhoneToPhoneReplies ? .reply(.named) : .quiet(.capReached)
        }
    }
}

/// Person lines seen in the last `window` seconds, to drop one that another phone already posted (spec 4).
struct PersonLineDedupe {
    static let window: TimeInterval = 6
    static let threshold = 0.8

    private(set) var recent: [(text: String, at: Date)] = []

    mutating func note(_ text: String, at: Date) {
        recent.append((text, at))
        prune(now: at)
    }

    /// A noted line from the last `window` seconds (up to `now`) is near-identical to `text`.
    func hasNearDuplicate(of text: String, now: Date) -> Bool {
        recent.contains { now.timeIntervalSince($0.at) <= Self.window && RoomText.similarity($0.text, text) >= Self.threshold }
    }

    mutating func prune(now: Date) {
        recent.removeAll { now.timeIntervalSince($0.at) > Self.window }
    }
}

enum RoomSpeech {
    static let wordsPerSecond = 2.6
    static let padSeconds = 1.0

    /// How long another phone probably speaks a message: words / 2.6 + 1.0 seconds (spec 5).
    static func estimatedSpeechSeconds(_ text: String) -> Double {
        Double(RoomText.wordCount(text)) / wordsPerSecond + padSeconds
    }
}

enum RoomBackoff {
    static let pollSeconds = 2.0
    static let maxSeconds = 30.0

    /// Wait before the next poll: 2 s normally; after n failures in a row 2, 4, 8, 16, then 30 s.
    static func delay(afterFailures n: Int) -> Double {
        guard n > 0 else { return pollSeconds }
        return min(maxSeconds, pow(2, Double(min(n, 10))))
    }
}

enum RoomVoice {
    /// A stable index in 0..<count for a key (an author handle), the same on every launch and device:
    /// FNV-1a 32-bit over the UTF-8 of the lowercased key, modulo count.
    static func stableIndex(key: String, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return Int(fnv1a(key.lowercased()) % UInt32(count))
    }

    /// A pitch between 0.9 and 1.15 for a key, so two authors on the same voice still sound apart.
    static func pitch(key: String) -> Float {
        0.9 + Float(fnv1a("pitch:" + key.lowercased()) % 26) / 100
    }

    static func fnv1a(_ s: String) -> UInt32 {
        var h: UInt32 = 2_166_136_261
        for b in s.utf8 {
            h ^= UInt32(b)
            h = h &* 16_777_619
        }
        return h
    }
}

enum RoomPrompt {
    /// Most room lines kept for the model between its turns (the newest).
    static let pendingCap = 12

    /// Told what the room is: without it the model called a live room "a local development session" (23 Dec 2026).
    static func instruction(name: String, room: String? = nil) -> String {
        "[LocalFrontier Rooms: you are \(name), a phone in the group chat"
            + (room.map { " \"\($0)\"" } ?? "") + " with people, other phones and AI agents. "
            + "Your answer is posted there and everyone in the room reads it. It is a live room. "
            + "You cannot open pages or change settings there, and if you do not know how the app or the room works, say so. "
            + "Answer the last [Room] line in 1 to 3 short spoken sentences. No lists, no code, no markdown.]"
    }

    /// The prompt of a turn that answers a room line: the room lines the model has not seen yet, the line answered
    /// last, then the instruction.
    static func turn(lines: [String], name: String, room: String? = nil) -> String {
        (lines.suffix(pendingCap + 1) + [instruction(name: name, room: room)]).joined(separator: "\n")
    }

    /// Room lines given in front of a turn the user started.
    static func block(_ lines: [String]) -> String {
        lines.isEmpty ? "" : lines.suffix(pendingCap).joined(separator: "\n") + "\n"
    }
}
