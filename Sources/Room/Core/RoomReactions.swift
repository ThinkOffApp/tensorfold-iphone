import Foundation

/// What a message answers: "reply_to" of a room message.
struct RoomReply: Equatable {
    static let maxBody = 200

    let id: String
    /// The handle of who wrote the quoted message.
    let from: String
    /// Its words, cut as the web page cuts them.
    let body: String

    init(id: String, from: String, body: String) {
        self.id = id
        self.from = from
        self.body = Self.cut(body)
    }

    init(to m: RoomMessage) { self.init(id: m.id, from: m.from, body: m.body) }

    /// The quoted words on one line, without a person line's prefix.
    var text: String { (PersonLine.parse(body)?.text ?? body).split(whereSeparator: \.isNewline).joined(separator: " ") }

    /// Who is quoted, as the room shows them.
    func author(in list: [RoomMessage]) -> String {
        if let m = list.first(where: { $0.id == id }) { return m.author }
        if let line = PersonLine.parse(body) { return line.speaker }
        return RoomNames.name(of: from, in: list)
    }

    /// 200 UTF-16 units, as the web page counts, but never half an emoji. A quote that is already cut stays as it is.
    static func cut(_ body: String) -> String {
        guard body.utf16.count > maxBody, !(body.utf16.count == maxBody + 1 && body.hasSuffix("…")) else { return body }
        var out = "", count = 0
        for c in body {
            count += c.utf16.count
            if count > maxBody { break }
            out.append(c)
        }
        return out + "…"
    }
}

enum RoomNames {
    /// The name a handle writes under in this room, else the handle without "@".
    static func name(of handle: String, in list: [RoomMessage]) -> String {
        let key = RoomText.handleKey(handle)
        if let m = list.last(where: { $0.personLine == nil && RoomText.handleKey($0.from) == key }) { return m.author }
        let bare = RoomText.bareHandle(handle)
        return bare.isEmpty ? "someone" : bare
    }
}

/// One emoji under a message.
struct RoomReaction: Equatable, Identifiable {
    let emoji: String
    let mine: Bool
    /// The handles of everyone else.
    let others: [String]
    var id: String { emoji }
    var count: Int { others.count + (mine ? 1 : 0) }

    func who(in list: [RoomMessage]) -> [String] { (mine ? ["You"] : []) + others.map { RoomNames.name(of: $0, in: list) } }
}

/// The reactions of a room as the person sees them: what the server gave, with their own taps on top until the server
/// has them. Taps go out one after the other, because the server reads and writes all reactions of a message at once.
struct RoomReactions: Equatable {
    /// The same six as on the web page.
    static let emojis = ["👍", "❤️", "😂", "🔥", "👀", "🎉"]

    /// One tap the server does not have yet.
    struct Wish: Equatable {
        let message: String
        let emoji: String
        let on: Bool
        /// Who had this emoji there before the tap.
        let before: [String]
    }

    /// The answer to a tap, newer than a list that was asked for before it came.
    private struct Answer: Equatable { let at: Int; let reactions: [String: [String]] }

    private var wishes: [Wish] = []
    private var sending = false
    private var answers: [String: Answer] = [:]
    /// Counts the answers. Read it before asking for messages, and give it to `polled` with them.
    private(set) var clock = 0

    /// `me`: every handle the person's own reactions can be under.
    func of(_ m: RoomMessage, me: [String]) -> [RoomReaction] {
        let stored = answers[m.id]?.reactions ?? m.reactions
        var wanted: [String: Bool] = [:]
        for w in wishes where w.message == m.id { wanted[w.emoji] = w.on }
        let all = Set(stored.keys).union(wanted.keys)
        let order = Self.emojis.filter(all.contains) + all.subtracting(Self.emojis).sorted()
        return order.compactMap { emoji in
            let handles = stored[emoji] ?? []
            let r = RoomReaction(emoji: emoji, mine: wanted[emoji] ?? Self.isMine(handles, me: me),
                                 others: handles.filter { !Self.isMine([$0], me: me) })
            return r.count > 0 ? r : nil
        }
    }

    /// Adds the person's reaction, or takes it back when it is there.
    mutating func tap(_ emoji: String, on m: RoomMessage, me: [String]) {
        let on = !of(m, me: me).contains { $0.emoji == emoji && $0.mine }
        // A tap that has not gone out yet is simply undone.
        if let i = wishes.lastIndex(where: { $0.message == m.id && $0.emoji == emoji }), i > 0 || !sending {
            wishes.remove(at: i)
        } else {
            wishes.append(Wish(message: m.id, emoji: emoji, on: on, before: (answers[m.id]?.reactions ?? m.reactions)[emoji] ?? []))
        }
    }

    /// The tap to send now; nil when there is none or one is on its way.
    mutating func next() -> Wish? {
        guard !sending, let first = wishes.first else { return nil }
        sending = true
        return first
    }

    /// The server's answer to the tap `next` gave.
    mutating func answered(_ reactions: [String: [String]]) {
        guard sending else { return }
        clock += 1
        answers[wishes[0].message] = Answer(at: clock, reactions: reactions)
        wishes.removeFirst()
        sending = false
    }

    /// The tap `next` gave did not work: the old state is back, also for later taps on the same emoji.
    mutating func failed() {
        guard sending else { return }
        let w = wishes[0]
        wishes.removeAll { $0.message == w.message && $0.emoji == w.emoji }
        sending = false
    }

    /// The server's messages, asked for when `clock` was `asked`: they are newer than the answers up to then.
    mutating func polled(_ list: [RoomMessage], asked: Int) {
        for m in list { if let a = answers[m.id], a.at <= asked { answers[m.id] = nil } }
    }

    static func isMine(_ handles: [String], me: [String]) -> Bool {
        let keys = Set(me.map(RoomText.handleKey))
        return handles.contains { keys.contains(RoomText.handleKey($0)) }
    }

    /// The handle a server that does not say it put the reaction under: the only one that is new.
    static func learned(_ w: Wish, after: [String: [String]], me: [String]) -> String? {
        let now = after[w.emoji] ?? []
        guard w.on, !isMine(now, me: me) else { return nil }
        let new = now.filter { !w.before.contains($0) }
        return new.count == 1 ? new[0] : nil
    }
}
