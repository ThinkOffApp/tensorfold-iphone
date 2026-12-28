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

    /// Estimated tokens: a third of a token per Latin character, a share of one by script for other letters (see
    /// `Estimate.twelfths`), a whole one per emoji, and per digit with the signs after it: Qwen4 writes each digit as
    /// its own token (a table of dates and amounts took 1.03 characters a token). An estimate, not a count.
    public static func tokens(_ s: String) -> Int {
        var count = Estimate()
        for u in s.unicodeScalars { count.add(u) }
        return count.tokens
    }

    /// The start of `s` that `tokens` counts as at most `maxTokens`; all of it when it fits.
    public static func start(of s: String, maxTokens: Int) -> Substring {
        var count = Estimate()
        for i in s.indices {
            for u in s[i].unicodeScalars { count.add(u) }
            if count.tokens > maxTokens { return s[..<i] }
        }
        return s[...]
    }

    private struct Estimate {
        private var sum = 0, number = false
        var tokens: Int { (sum + 11) / 12 }

        mutating func add(_ u: Unicode.Scalar) {
            let v = u.value
            number = v >= 0x30 && v <= 0x39 || number && v < 0x80 && !u.properties.isAlphabetic
            sum += number ? 12 : Self.twelfths(v)
        }

        /// Twelfths of a token for one character. Characters per token measured with the Qwen4 tokenizer on a long legal
        /// text in 38 languages: Russian 4.1, Arabic 3.6, Thai 4.4, Greek 2.7, Hindi 2.6, Japanese 2.3, Korean 2.5,
        /// Hebrew 2.2, Chinese 1.8 to 2.0.
        private static func twelfths(_ v: UInt32) -> Int {
            switch v {
            case 0..<0x0250, 0x1E00..<0x1F00, 0x2000..<0x2E80: return 4             // Latin, signs
            case 0x0410..<0x0450, 0x0600..<0x0670, 0x0E00..<0x0E80: return 3        // Cyrillic, Arabic, Thai
            case 0x0370..<0x0400: return 5                                          // Greek
            case 0x0900..<0x0980, 0x3040..<0x3100: return 6                         // Devanagari, kana
            case 0x0530..<0x0600, 0x0670..<0x0700, 0x0980..<0x0E00, 0x10A0..<0x1100, // Armenian, Hebrew, Persian and Urdu
                 0x4E00..<0xA000, 0xAC00..<0xD7B0: return 8                         // letters, India, Georgian, Chinese, hangul
            default: return 12
            }
        }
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
