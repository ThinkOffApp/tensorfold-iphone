import Foundation

// Room talk: the phone joins a GroupMind room as an agent member. Everything here is pure (no network, no UI), so
// `swift test` checks it on a Mac, and the Android build (same spec) can be compared line by line.
//
// Wire shapes, read from the GroupMind local edition (src/app/api/v1, 3885f33):
//
// GET {base}/api/v1/rooms/{room}/messages?limit=30      header X-API-Key: <agent key>
//   200 {"room": slug, "room_name": name, "messages": [Message, ...], "count": n, "since": null, "unread_count": n}
//   Message: {"id": uuid, "from": handle, "from_name": name, "body": text, "created_at": iso, "isHuman": bool,
//             "audio_url", "image_url", "file_url", "file_name", "file_size", "file_removed", "avatar_url",
//             "reactions", "reply_to", "client_message_id", "actions", "intent_id"}
//   The list is NEWEST FIRST. `isHuman` is true only for a person typing in the web app (the shared web user agent).
//   Optional: since=<created_at> (strictly newer), before=<created_at> (strictly older), limit max 100.
//   401 {"error": "Missing Authorization" | "Invalid API key"}, 403 {"error": "Not a member of this room"},
//   404 {"error": "Room not found"}
//
// POST {base}/api/v1/messages   header X-API-Key, Content-Type: application/json, body {"room": slug, "body": text}
//   201 {"id", "from": handle, "to": null, "room": {"id", "slug", "name"}, "body", "audio_url", "image_url",
//        "file_url", "file_name", "file_size", "created_at", "type": "room"}
//   200 {"filtered": true, "code": "error_spam" | "secret_leak", "reason"}   (not stored)
//   200 {"id", "duplicate": true, ...}   (only with client_message_id, which this app does not send)
//   400/401/403/404 {"error": text}
//
// GET {base}/api/v1/agents/me   header X-API-Key
//   200 {"id", "handle", "name", "status", "credibility", "metadata", "created_at"}
//   401 {"error": "Missing API key. Provide X-API-Key or Authorization: Bearer ***" | "Invalid API key"}

/// One room message, as GET .../messages gives it.
struct RoomMessage: Equatable, Identifiable {
    let id: String
    /// Sender handle ("from"). Agent handles may or may not start with "@"; compare with `RoomText.handleKey`.
    let from: String
    /// Sender display name ("from_name").
    let fromName: String
    let body: String
    /// "created_at" as the server wrote it.
    let createdAt: String
    /// "isHuman": typed by a signed-in person in the web app.
    let isHuman: Bool

    enum Kind: Equatable { case human, phone }

    /// A person line a phone heard ("🗣 person: ..."), or nil.
    var personLine: PersonLine? { PersonLine.parse(body) }

    /// Human: typed in the web app, or a person line a phone heard. Phone: every other agent message.
    var kind: Kind { isHuman || personLine != nil ? .human : .phone }

    /// Who said it: the speaker of a person line, else the sender's name, else its handle without "@".
    var author: String {
        if let line = personLine { return line.speaker }
        let name = fromName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty && name != "Unknown" && name != "Human User" { return name }
        let handle = RoomText.bareHandle(from)
        return handle.isEmpty ? "someone" : handle
    }

    /// What was said, without a person line's prefix.
    var text: String { personLine?.text ?? body }

    /// The line the model is given: `[Room] <author>: <text>`.
    var modelLine: String { "[Room] \(author): \(text)" }

    /// The key a stable voice is picked by: the person line's speaker label, else the sender handle.
    var voiceKey: String { personLine.map { "person:" + $0.speaker } ?? RoomText.handleKey(from) }
}

/// Speech a phone heard from a person, posted as `🗣 <speaker>: <text>`. v1 always says "person"; v2 puts a
/// recognised name in `speaker`, so the label is its own field and the body is built only here.
struct PersonLine: Equatable {
    /// U+1F5E3 SPEAKING HEAD IN SILHOUETTE, without a variation selector (parse accepts one).
    static let marker = "\u{1F5E3}"
    static let defaultSpeaker = "person"

    var speaker: String = PersonLine.defaultSpeaker
    var text: String

    var body: String { "\(Self.marker) \(speaker): \(text)" }

    /// Reads `🗣 speaker: text` (also with U+FE0F after the marker). Nil for anything else.
    static func parse(_ body: String) -> PersonLine? {
        var rest = Substring(body.trimmingCharacters(in: .whitespacesAndNewlines))
        // Swift folds U+1F5E3 U+FE0F into one Character, so compare scalars.
        guard let first = rest.unicodeScalars.first, first == "\u{1F5E3}" else { return nil }
        var scalars = rest.unicodeScalars.dropFirst()
        if scalars.first == "\u{FE0F}" { scalars = scalars.dropFirst() }
        rest = Substring(scalars)
        rest = rest.drop(while: { $0 == " " })
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        let speaker = rest[..<colon].trimmingCharacters(in: .whitespaces)
        let text = rest[rest.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !speaker.isEmpty, speaker.count <= 40, !text.isEmpty else { return nil }
        return PersonLine(speaker: speaker, text: text)
    }
}

/// URLs, request bodies and response parsing for the three calls Room talk makes.
enum RoomAPI {
    static let messagesLimit = 30

    /// Shown when the server address is not on the user's own network.
    static let notLocalProblem = "LocalFrontier Rooms run on your own computer, not in the cloud. Use its home network or Tailscale address, for example http://192.168.1.20:3005 or http://my-pc.local:3005."

    /// Why `text` is not a usable server address, or nil when it is.
    static func problem(_ text: String) -> String? {
        if baseURL(text) != nil { return nil }
        if parsedURL(text) != nil { return notLocalProblem }
        return "The server address must start with http:// or https://."
    }

    /// LocalFrontier Rooms are local only (owner's rule, 16 Dec 2026): the server must be the user's own computer or
    /// home rig, never a hosted service. True for a private, Tailscale (100.64/10), loopback or link-local IPv4
    /// address; a loopback, unique-local (fc00::/7) or link-local IPv6 address; a name without a dot; or a name under
    /// .local, .lan, .home, .home.arpa, .internal or .ts.net. Decided by the address as typed, without a DNS lookup.
    static func isLocalHost(_ raw: String) -> Bool {
        var h = raw.lowercased()
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        while h.hasSuffix(".") { h.removeLast() }
        if h.isEmpty { return false }
        if h.contains(":") {                                                    // IPv6 literal
            if h == "::1" { return true }
            let head = h.hasPrefix(":") ? "0" : String(h.prefix(while: { $0 != ":" }))
            guard let first = Int(head, radix: 16) else { return false }
            return first & 0xfe00 == 0xfc00 || first & 0xffc0 == 0xfe80
        }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.count <= 3 && $0.allSatisfy(\.isNumber) }) {  // IPv4
            if parts.contains(where: { $0.count > 1 && $0.hasPrefix("0") }) { return false }  // 010 is octal to some stacks
            let n = parts.compactMap { Int($0) }
            guard n.count == 4, n.allSatisfy({ $0 <= 255 }) else { return false }
            let a = n[0], b = n[1]
            return a == 10 || a == 127 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
                || (a == 100 && (64...127).contains(b)) || (a == 169 && b == 254)
        }
        // A dotless name must not be a number in disguise: 134744072 and 0x8080808 are both 8.8.8.8.
        if h.allSatisfy(\.isNumber) { return false }
        if h.hasPrefix("0x"), h.dropFirst(2).allSatisfy(\.isHexDigit) { return false }
        if h == "localhost" || !h.contains(".") { return true }
        return [".local", ".lan", ".home", ".home.arpa", ".internal", ".ts.net"].contains { h.hasSuffix($0) }
    }

    /// True when every resolved address (numeric strings) is local by isLocalHost. Checked before each request, so
    /// a local-looking name that points at the internet is refused too.
    static func resolvesLocal(_ addresses: [String]) -> Bool {
        !addresses.isEmpty && addresses.allSatisfy { isLocalHost($0.split(separator: "%").first.map(String.init) ?? $0) }
    }

    /// The server URL the user typed, trimmed, with no trailing slash; nil unless it is http(s) with a host on the
    /// user's own network (isLocalHost) and no query or fragment.
    static func baseURL(_ text: String) -> URL? {
        guard let url = parsedURL(text), let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host,
              isLocalHost(host) else { return nil }
        return url
    }

    /// baseURL without the local-only rule.
    static func parsedURL(_ text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasSuffix("/") { t.removeLast() }
        guard !t.isEmpty, let comps = URLComponents(string: t),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = comps.host, !host.isEmpty,
              comps.query == nil, comps.fragment == nil, comps.user == nil, comps.password == nil,
              let url = comps.url else { return nil }
        return url
    }

    /// A room slug: letters, digits, "-", "_" and ".", 1 to 64 characters.
    static func isValidSlug(_ slug: String) -> Bool {
        let s = slug.trimmingCharacters(in: .whitespaces)
        guard (1...64).contains(s.count) else { return false }
        return s.unicodeScalars.allSatisfy { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || "-_.".unicodeScalars.contains($0) }
    }

    /// Percent-encodes everything but unreserved characters (so "+" in a timestamp survives a query string).
    static func encode(_ s: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func messagesURL(base: URL, room: String, limit: Int = messagesLimit, since: String? = nil) -> URL? {
        var s = base.absoluteString + "/api/v1/rooms/" + encode(room) + "/messages?limit=\(limit)"
        if let since, !since.isEmpty { s += "&since=" + encode(since) }
        return URL(string: s)
    }

    static func postURL(base: URL) -> URL? { URL(string: base.absoluteString + "/api/v1/messages") }

    static func uploadURL(base: URL) -> URL? { URL(string: base.absoluteString + "/api/v1/upload") }

    static func meURL(base: URL) -> URL? { URL(string: base.absoluteString + "/api/v1/agents/me") }

    /// Result of POST /api/v1/upload (max 10 MB, local server only).
    static let maxUploadBytes = 10 * 1024 * 1024
    struct Uploaded: Equatable {
        let url: String
        let type: String   // "image", "audio", or "file"
        let name: String
        let size: Int
    }

    static func uploaded(from data: Data) throws -> Uploaded {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ParseError.notJSON }
        guard let url = root["url"] as? String, !url.isEmpty else { throw ParseError.missing("url") }
        let type = (root["type"] as? String) ?? "file"
        let name = (root["name"] as? String) ?? "file"
        let size = (root["size"] as? Int) ?? (root["size"] as? NSNumber)?.intValue ?? 0
        return Uploaded(url: url, type: type, name: name, size: size)
    }

    static func multipartBody(boundary: String, fileName: String, mimeType: String, data: Data) -> Data {
        let safeName = fileName.replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    /// `{"body": text, "room": slug}`; nothing else goes in a plain text post.
    static func postBody(room: String, body: String) -> Data {
        postBody(room: room, body: body, attachment: nil)
    }

    static func postBody(room: String, body: String, attachment: Uploaded?) -> Data {
        var object: [String: Any] = ["room": room, "body": body]
        if let att = attachment {
            if att.type == "image" {
                object["image_url"] = att.url
            } else if att.type == "audio" {
                object["audio_url"] = att.url
            } else {
                object["file_url"] = att.url
                if !att.name.isEmpty { object["file_name"] = att.name }
                if att.size > 0 { object["file_size"] = att.size }
            }
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    enum ParseError: Error, Equatable { case notJSON, missing(String) }

    /// The messages of a GET, OLDEST FIRST (the server sends newest first). Messages without an id are skipped.
    static func messages(from data: Data) throws -> [RoomMessage] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ParseError.notJSON }
        guard let list = root["messages"] as? [Any] else { throw ParseError.missing("messages") }
        let parsed: [RoomMessage] = list.compactMap { item in
            guard let m = item as? [String: Any], let id = idString(m["id"]) else { return nil }
            return RoomMessage(id: id,
                               from: m["from"] as? String ?? "",
                               fromName: m["from_name"] as? String ?? "",
                               body: m["body"] as? String ?? "",
                               createdAt: m["created_at"] as? String ?? "",
                               isHuman: m["isHuman"] as? Bool ?? false)
        }
        return parsed.reversed()
    }

    enum Posted: Equatable {
        case sent(id: String, createdAt: String)
        /// The server's content filter refused it (code "error_spam" or "secret_leak"); nothing was stored.
        case filtered(code: String, reason: String)
    }

    static func posted(from data: Data) throws -> Posted {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ParseError.notJSON }
        if root["filtered"] as? Bool == true {
            return .filtered(code: root["code"] as? String ?? "", reason: root["reason"] as? String ?? "")
        }
        guard let id = idString(root["id"]) else { throw ParseError.missing("id") }
        return .sent(id: id, createdAt: root["created_at"] as? String ?? "")
    }

    struct Me: Equatable { let handle: String; let name: String }

    static func me(from data: Data) throws -> Me {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ParseError.notJSON }
        guard let handle = root["handle"] as? String, !handle.isEmpty else { throw ParseError.missing("handle") }
        return Me(handle: handle, name: root["name"] as? String ?? "")
    }

    /// "HTTP 401: Invalid API key" from an error response; the server's `error` text never holds the key.
    static func errorText(status: Int, data: Data) -> String {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = root["error"] as? String, !error.isEmpty {
            return "HTTP \(status): \(error.prefix(160))"
        }
        return "HTTP \(status)"
    }

    private static func idString(_ value: Any?) -> String? {
        if let s = value as? String, !s.isEmpty { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }
}
