import Foundation

/// Every chat, one small JSON file each (Application Support/LocalFrontier/chats/ID.json), so a chat survives the
/// app closing and New chat keeps the old one in the Chats list. The engine keeps no history of its own between
/// launches, so a reopened chat is given back to the model as text with the next message (`recap`). Photos are not
/// stored: a message that had one keeps its text and a "[photo]" mark. Writes are atomic (temp file, then rename).
public final class ChatArchive: @unchecked Sendable {
    public struct Message: Codable, Equatable, Sendable {
        /// "user", "assistant" or "note".
        public var role: String
        public var text: String

        public init(role: String, text: String) {
            self.role = role
            self.text = text
        }
    }

    public struct Chat: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var created: Date
        public var updated: Date
        public var model: String
        public var messages: [Message]
    }

    public struct Summary: Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let updated: Date
    }

    public let folder: URL
    private let currentKey: String
    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(folder: URL, defaults: UserDefaults = .standard, currentKey: String = "tf.chat.current") {
        self.folder = folder
        self.defaults = defaults
        self.currentKey = currentKey
    }

    public static func standard() -> ChatArchive {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalFrontier", isDirectory: true)
        return ChatArchive(folder: base.appendingPathComponent("chats", isDirectory: true))
    }

    public static func newID(_ now: Date = Date()) -> String {
        String(Int64(now.timeIntervalSince1970 * 1000))
    }

    /// The first question on one line, at most 60 characters.
    public static func title(of messages: [Message]) -> String {
        for m in messages where m.role == "user" {
            let t = m.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if !t.isEmpty { return t.count > 60 ? String(t.prefix(59)) + "…" : t }
        }
        return "Chat"
    }

    private static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 19 && id.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private func url(_ id: String) -> URL { folder.appendingPathComponent("\(id).json") }

    /// The open chat's ID; nil means a new, still unsaved one.
    public var currentID: String? {
        get { defaults.string(forKey: currentKey).flatMap { Self.validID($0) ? $0 : nil } }
        set { defaults.set(newValue, forKey: currentKey) }
    }

    /// Saves the chat (nothing when it has no user or assistant message) and makes it the open one.
    public func save(id: String, model: String, messages: [Message], now: Date = Date()) throws {
        guard Self.validID(id), messages.contains(where: { $0.role != "note" }) else { return }
        lock.lock(); defer { lock.unlock() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let created = Double(id).map { Date(timeIntervalSince1970: $0 / 1000) } ?? now
        let chat = Chat(id: id, title: Self.title(of: messages), created: created, updated: now,
                        model: model, messages: messages)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .millisecondsSince1970
        try enc.encode(chat).write(to: url(id), options: [.atomic])
        currentID = id
    }

    public func load(_ id: String) -> Chat? {
        guard Self.validID(id) else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url(id)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        return try? dec.decode(Chat.self, from: data)
    }

    /// All saved chats, newest first. A file that cannot be read is left alone and not listed.
    public func list() -> [Summary] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name -> Summary? in
            guard name.hasSuffix(".json") else { return nil }
            let id = String(name.dropLast(5))
            guard let chat = load(id), !chat.messages.isEmpty else { return nil }
            return Summary(id: id, title: chat.title, updated: chat.updated)
        }
        .sorted { $0.updated > $1.updated }
    }

    public func delete(_ id: String) {
        guard Self.validID(id) else { return }
        lock.lock()
        try? FileManager.default.removeItem(at: url(id))
        lock.unlock()
        if currentID == id { currentID = nil }
    }

    /// Estimated tokens: a third of a token per Latin character, but a whole one per CJK, kana, hangul or other
    /// wide-script character and per emoji, which the tokenizer rarely merges. An estimate, not a count.
    public static func tokens(_ s: String) -> Int {
        var narrow = 0, wide = 0
        for u in s.unicodeScalars {
            let v = u.value
            if v < 0x0250 || (v >= 0x2000 && v < 0x2E80) { narrow += 1 } else { wide += 1 }
        }
        return (narrow + 2) / 3 + wide
    }

    /// The chat so far as text for the model, put in front of the next message after the chat was reopened or the
    /// model reloaded: the most recent turns that fit in about `maxTokens`, oldest first. Notes are left out. Nil when
    /// there is nothing to give back.
    public static func recap(_ messages: [Message], maxTokens: Int = 1500) -> String? {
        var lines: [String] = []
        var used = 0
        for m in messages.reversed() where m.role != "note" {
            let text = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            let line = (m.role == "user" ? "User: " : "Assistant: ") + text
            let cost = tokens(line) + 1
            if used + cost > maxTokens {
                if lines.isEmpty {
                    // Only the newest message, cut to fit from its end backwards.
                    var cut = Substring(line)
                    while tokens(String(cut)) > maxTokens, !cut.isEmpty { cut = cut.dropFirst(max(1, cut.count / 8)) }
                    if !cut.isEmpty { lines.append("…" + cut) }
                }
                break
            }
            lines.append(line)
            used += cost
        }
        guard !lines.isEmpty else { return nil }
        return "[Earlier in this chat]\n" + lines.reversed().joined(separator: "\n")
            + "\n[End of the earlier chat. My new message:]\n"
    }
}
