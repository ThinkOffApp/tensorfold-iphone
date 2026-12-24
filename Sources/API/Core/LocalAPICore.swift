import Foundation

/// The parts of the opt-in local API that need no network or engine: reading an HTTP/1.1 request, the OpenAI-style
/// request and response bodies, which callers count as local, and the key check. The app's listener
/// (Sources/API/LocalAPIServer.swift) uses them; Tests/LocalAPICoreTests check them.
public enum LocalAPICore {
    // MARK: HTTP

    public struct Request: Equatable, Sendable {
        public let method: String
        public let path: String
        public let headers: [String: String]   // names lowercased
        public let body: Data
    }

    public enum Parse: Equatable, Sendable {
        case incomplete
        case bad(String)
        case request(Request)
    }

    /// Largest request body accepted (a chat request with a long history fits easily).
    public static let maxBody = 1 << 20

    /// Reads one request from the bytes received so far. Only Content-Length bodies (no chunked uploads).
    public static func parse(_ data: Data) -> Parse {
        let sep = Data("\r\n\r\n".utf8)
        guard let end = data.range(of: sep) else {
            return data.count > 16 * 1024 ? .bad("headers too large") : .incomplete
        }
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return .bad("headers not UTF-8") }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard first.count >= 2 else { return .bad("bad request line") }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true { return .bad("chunked bodies are not supported") }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else { return .bad("bad Content-Length") }
        guard length <= maxBody else { return .bad("body too large") }
        let bodyStart = end.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return .incomplete }
        let body = data[bodyStart..<(bodyStart + length)]
        var path = String(first[1])
        if let q = path.firstIndex(of: "?") { path = String(path[..<q]) }
        return .request(Request(method: String(first[0]).uppercased(), path: path, headers: headers, body: Data(body)))
    }

    public static func response(status: Int, json: Any) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data("{}".utf8)
        var head = "HTTP/1.1 \(status) \(reason(status))\r\n"
        head += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    public static func error(status: Int, _ message: String, type: String = "invalid_request_error") -> Data {
        response(status: status, json: ["error": ["message": message, "type": type]])
    }

    /// Headers of a server-sent-events stream; the connection closes after `data: [DONE]`.
    public static let streamHead = Data(("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n"
        + "Connection: close\r\n\r\n").utf8)

    public static func event(_ json: Any) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data("{}".utf8)
        return Data("data: ".utf8) + body + Data("\n\n".utf8)
    }

    public static let doneEvent = Data("data: [DONE]\n\n".utf8)

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 413: return "Payload Too Large"
        case 503: return "Service Unavailable"
        default: return "Error"
        }
    }

    // MARK: Who may call

    /// The key callers send as `Authorization: Bearer <key>`: 24 random bytes, base64url.
    public static func newKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// True when the request carries the key (compared in constant time).
    public static func authorized(_ request: Request, key: String) -> Bool {
        guard !key.isEmpty, let auth = request.headers["authorization"] else { return false }
        let parts = auth.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return false }
        let a = Array(parts[1].trimmingCharacters(in: .whitespaces).utf8), b = Array(key.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in a.indices { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    /// Callers on this phone or its own network only: loopback, private IPv4 (10/8, 172.16/12, 192.168/16),
    /// link-local, and IPv6 unique-local (fc00::/7) or link-local (fe80::/10). Anything else is refused.
    public static func isLocal(_ host: String) -> Bool {
        var h = host.lowercased()
        if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) }   // fe80::1%en0
        if h.hasPrefix("::ffff:") { h = String(h.dropFirst(7)) }       // IPv4-mapped
        let v4 = h.split(separator: ".").compactMap { UInt8($0) }
        if v4.count == 4 && h.split(separator: ".").count == 4 {
            switch (v4[0], v4[1]) {
            case (127, _), (10, _), (192, 168), (169, 254): return true
            case (172, let b) where (16...31).contains(b): return true
            default: return false
            }
        }
        if h == "::1" { return true }
        if h.hasPrefix("fe8") || h.hasPrefix("fe9") || h.hasPrefix("fea") || h.hasPrefix("feb") { return true }
        if h.hasPrefix("fc") || h.hasPrefix("fd") { return true }
        return false
    }

    /// A Tailscale address: IPv4 100.64.0.0/10 or IPv6 fd7a:115c:a1e0::/48. Mobile carriers use 100.64/10 too, so the
    /// server also needs Tailscale running on this phone (see LocalAPIServer.accept).
    public static func isTailscale(_ host: String) -> Bool {
        var h = host.lowercased()
        if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) }
        if h.hasPrefix("::ffff:") { h = String(h.dropFirst(7)) }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4 {
            let v4 = parts.compactMap { UInt8($0) }
            return v4.count == 4 && v4[0] == 100 && (64...127).contains(v4[1])
        }
        return h.hasPrefix("fd7a:115c:a1e0:")
    }

    // MARK: OpenAI-style chat

    public struct Message: Equatable, Sendable {
        public let role: String
        public let content: String
    }

    public struct ChatRequest: Equatable, Sendable {
        public let messages: [Message]
        public let maxTokens: Int
        public let temperature: Float
        public let stream: Bool
    }

    /// Longest reply a request may ask for (the app's own replies are 768).
    public static let maxReplyTokens = 2048

    public static func chatRequest(_ body: Data) -> Result<ChatRequest, APIError> {
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return .failure(APIError("The body is not a JSON object."))
        }
        guard let raw = obj["messages"] as? [[String: Any]], !raw.isEmpty else {
            return .failure(APIError("messages must be a non-empty array."))
        }
        var messages: [Message] = []
        for m in raw {
            guard let role = m["role"] as? String else { return .failure(APIError("Each message needs a role.")) }
            var text = ""
            if let s = m["content"] as? String {
                text = s
            } else if let parts = m["content"] as? [[String: Any]] {
                for p in parts {
                    if (p["type"] as? String) == "text", let t = p["text"] as? String { text += t }
                    else if (p["type"] as? String) == "image_url" { return .failure(APIError("Images are not supported by the local API yet.")) }
                }
            }
            messages.append(Message(role: role, content: text))
        }
        guard messages.last?.role == "user" else {
            return .failure(APIError("The last message must be from the user."))
        }
        let requested = (obj["max_completion_tokens"] as? Int) ?? (obj["max_tokens"] as? Int) ?? 768
        let temperature = (obj["temperature"] as? NSNumber)?.floatValue ?? 0.7
        return .success(ChatRequest(messages: messages, maxTokens: max(1, min(requested, maxReplyTokens)),
                                    temperature: max(0, min(temperature, 2)), stream: (obj["stream"] as? Bool) ?? false))
    }

    public struct APIError: Error, Equatable, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    /// The engine is a chat session that keeps its own history, so a request is one turn on a fresh session:
    /// the system message and the earlier turns go in front of the last user message as a quoted transcript.
    public static func prompt(for messages: [Message]) -> String {
        guard let last = messages.last else { return "" }
        let system = messages.filter { $0.role == "system" || $0.role == "developer" }.map(\.content).joined(separator: "\n")
        let earlier = messages.dropLast().filter { $0.role == "user" || $0.role == "assistant" }
        var out = ""
        if !system.isEmpty { out += "Instructions for this conversation:\n\(system)\n\n" }
        if !earlier.isEmpty {
            out += "The conversation so far:\n"
            for m in earlier { out += "\(m.role == "user" ? "User" : "Assistant"): \(m.content)\n" }
            out += "\nReply to the user's latest message:\n"
        }
        return out + last.content
    }

    public static let modelID = "qwen4-35b-a3b"

    public static func models(created: Int, contextWindow: Int? = nil) -> [String: Any] {
        var entry: [String: Any] = ["id": modelID, "object": "model", "created": created, "owned_by": "localfrontier"]
        if let contextWindow {
            entry["context_length"] = contextWindow
            entry["max_model_len"] = contextWindow
            entry["capabilities"] = ["limits": ["context_window": contextWindow]]
        }
        return ["object": "list", "data": [entry]]
    }

    public static func completion(id: String, created: Int, text: String, finish: String,
                                  promptTokens: Int, completionTokens: Int) -> [String: Any] {
        ["id": id, "object": "chat.completion", "created": created, "model": modelID,
         "choices": [["index": 0, "message": ["role": "assistant", "content": text], "finish_reason": finish]],
         "usage": ["prompt_tokens": promptTokens, "completion_tokens": completionTokens,
                   "total_tokens": promptTokens + completionTokens]]
    }

    public static func chunk(id: String, created: Int, delta: String?, finish: String?) -> [String: Any] {
        var d: [String: Any] = [:]
        if let delta { d["content"] = delta }
        return ["id": id, "object": "chat.completion.chunk", "created": created, "model": modelID,
                "choices": [["index": 0, "delta": d, "finish_reason": (finish as Any?) ?? NSNull()]]]
    }
}
