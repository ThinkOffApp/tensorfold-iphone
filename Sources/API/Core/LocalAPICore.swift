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
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else {
            return .bad("headers not UTF-8")
        }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard first.count >= 2 else { return .bad("bad request line") }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            return .bad("chunked bodies are not supported")
        }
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

    /// An SSE comment, which clients skip. Sent while a reply has nothing to show yet (a tool call being held back), so
    /// that a caller who has left is noticed and the model stops writing for nobody.
    public static let keepAlive = Data(": keep-alive\n\n".utf8)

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
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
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

    /// Whether a caller is answered. A Tailscale IPv6 address also looks like one of a home network, so it is asked
    /// first: such a caller needs `tailnet` (Allow Tailscale is on and Tailscale runs), any other a local address.
    public static func mayCall(_ host: String, tailnet: Bool) -> Bool {
        isTailscale(host) ? tailnet : isLocal(host)
    }

    // MARK: OpenAI-style chat types

    public enum JSONValue: Equatable, Sendable {
        case null, bool(Bool), int(Int), double(Double), string(String)
        case uint(UInt64)   // only whole numbers above Int.max (64-bit IDs and hashes)
        case array([JSONValue]), object([String: JSONValue])

        public init?(any: Any) {
            if any is NSNull {
                self = .null
            } else if let n = any as? NSNumber {
                // Check CFBoolean before numeric access: on Darwin, NSNumber(value: 1) bridges to Bool.
                if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) }
                else if CFNumberIsFloatType(n) {
                    guard n.doubleValue.isFinite else { return nil }
                    self = .double(n.doubleValue)
                } else if NSNumber(value: n.intValue).compare(n) == .orderedSame { self = .int(n.intValue) }
                else { self = .uint(n.uint64Value) }
            } else if let s = any as? String {
                self = .string(s)
            } else if let a = any as? [Any] {
                var out: [JSONValue] = []
                out.reserveCapacity(a.count)
                for item in a {
                    guard let v = JSONValue(any: item) else { return nil }
                    out.append(v)
                }
                self = .array(out)
            } else if let d = any as? [String: Any] {
                var out: [String: JSONValue] = [:]
                out.reserveCapacity(d.count)
                for (k, v) in d {
                    guard let jv = JSONValue(any: v) else { return nil }
                    out[k] = jv
                }
                self = .object(out)
            } else { return nil }
        }

        public func toFoundation() -> Any {
            switch self {
            case .null: return NSNull()
            case .bool(let b): return NSNumber(value: b)
            case .int(let i): return NSNumber(value: i)
            case .uint(let u): return NSNumber(value: u)
            case .double(let d): return NSNumber(value: d)
            case .string(let s): return s
            case .array(let a): return a.map { $0.toFoundation() }
            case .object(let o): return o.mapValues { $0.toFoundation() }
            }
        }

        public func jsonString() -> String {
            switch self {
            case .null: return "null"
            case .bool(let b): return b ? "true" : "false"
            case .int(let i): return String(i)
            case .uint(let u): return String(u)
            case .double(let d): return d.isFinite ? Self.encodeFragment([d]) ?? "null" : "null"
            case .string(let s): return Self.encodeFragment([s]) ?? "\"\""
            case .array(let a): return "[" + a.map { $0.jsonString() }.joined(separator: ",") + "]"
            case .object(let o):
                return "{" + o.keys.sorted().map { "\(JSONValue.string($0).jsonString()):\(o[$0]!.jsonString())" }
                    .joined(separator: ",") + "}"
            }
        }

        private static func encodeFragment(_ box: [Any]) -> String? {
            guard let data = try? JSONSerialization.data(withJSONObject: box, options: [.withoutEscapingSlashes]),
                  let text = String(data: data, encoding: .utf8) else { return nil }
            return String(text.dropFirst().dropLast())
        }
    }

    public struct ToolDefinition: Equatable, Sendable {
        public let name: String
        public let description: String?
        public let parameters: [String: JSONValue]?

        public init(name: String, description: String? = nil, parameters: [String: JSONValue]? = nil) {
            self.name = name
            self.description = description
            self.parameters = parameters
        }
    }

    public enum ToolChoice: Equatable, Sendable { case auto, none, required, function(String) }

    public struct ToolCall: Equatable, Sendable {
        public let id: String
        public let name: String
        public let arguments: String

        public init(id: String, name: String, arguments: String) {
            self.id = id
            self.name = name
            self.arguments = arguments
        }
    }

    public struct Message: Equatable, Sendable {
        public let role: String
        public let content: String
        public let toolCallID: String?
        public let name: String?
        public let toolCalls: [ToolCall]

        public init(role: String, content: String, toolCallID: String? = nil, name: String? = nil,
                    toolCalls: [ToolCall] = []) {
            self.role = role
            self.content = content
            self.toolCallID = toolCallID
            self.name = name
            self.toolCalls = toolCalls
        }
    }

    public struct ChatRequest: Equatable, Sendable {
        public let messages: [Message]
        public let maxTokens: Int
        public let temperature: Float
        public let stream: Bool
        public let tools: [ToolDefinition]
        public let toolChoice: ToolChoice

        public init(messages: [Message], maxTokens: Int, temperature: Float, stream: Bool,
                    tools: [ToolDefinition] = [], toolChoice: ToolChoice = .auto) {
            self.messages = messages
            self.maxTokens = maxTokens
            self.temperature = temperature
            self.stream = stream
            self.tools = tools
            self.toolChoice = toolChoice
        }
    }

    public struct APIError: Error, Equatable, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    /// Longest reply a request may ask for (the app's own replies are 768).
    public static let maxReplyTokens = 2048

    // MARK: Request validation & decoding

    private static func isNonEmpty(_ s: String) -> Bool {
        !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func isStringArray(_ value: JSONValue, nonEmptyItems: Bool = false) -> Bool {
        guard case .array(let entries) = value else { return false }
        return entries.allSatisfy {
            if case .string(let s) = $0 { return !nonEmptyItems || isNonEmpty(s) }
            return false
        }
    }

    private static func validateSchemaType(_ raw: JSONValue?, path: String) -> APIError? {
        guard let raw, raw != .null else { return nil }
        if case .string(let v) = raw, isNonEmpty(v) { return nil }
        if case .array(let a) = raw, !a.isEmpty, isStringArray(raw, nonEmptyItems: true) { return nil }
        return APIError("\(path) must be a non-empty string or array of strings.")
    }

    private static func validateParametersSchema(_ schema: [String: JSONValue], path: String) -> APIError? {
        if let rawType = schema["type"], rawType != .null, rawType != .string("object") {
            return APIError("\(path).type must be \"object\".")
        }
        if let rawRequired = schema["required"], rawRequired != .null, !isStringArray(rawRequired) {
            return APIError("\(path).required must be an array of strings.")
        }
        guard let rawProps = schema["properties"], rawProps != .null else { return nil }
        guard case .object(let props) = rawProps else {
            return APIError("\(path).properties must be an object.")
        }
        for name in props.keys.sorted() {
            guard isNonEmpty(name) else { return APIError("\(path).properties cannot contain an empty property name.") }
            if case .bool = props[name] { continue }
            guard case .object(let prop) = props[name] else {
                return APIError("\(path).properties.\(name) must be an object.")
            }
            let pPath = "\(path).properties.\(name)"
            if let err = validateSchemaType(prop["type"], path: "\(pPath).type") { return err }
            if let desc = prop["description"], desc != .null {
                guard case .string = desc else { return APIError("\(pPath).description must be a string.") }
            }
            if let rawEnum = prop["enum"], rawEnum != .null {
                guard case .array(let vals) = rawEnum, !vals.isEmpty else { return APIError("\(pPath).enum must be a non-empty array.") }
            }
            if let rawItems = prop["items"], rawItems != .null {
                if case .object(let items) = rawItems {
                    if let err = validateSchemaType(items["type"], path: "\(pPath).items.type") { return err }
                } else if case .bool = rawItems { } else if case .array = rawItems { }
                else { return APIError("\(pPath).items must be an object.") }
            }
        }
        return nil
    }

    private static func parseTools(_ raw: Any?) -> Result<[ToolDefinition], APIError> {
        guard let raw, !(raw is NSNull) else { return .success([]) }
        guard let entries = raw as? [Any] else { return .failure(APIError("tools must be an array.")) }
        var tools: [ToolDefinition] = []
        var names = Set<String>()
        for (i, entry) in entries.enumerated() {
            let prefix = "tools[\(i)]"
            guard let dict = entry as? [String: Any] else {
                return .failure(APIError("\(prefix) must be a JSON object."))
            }
            guard (dict["type"] as? String) == "function" else {
                return .failure(APIError("\(prefix).type must be \"function\"."))
            }
            guard let fn = dict["function"] as? [String: Any] else {
                return .failure(APIError("\(prefix).function must be an object."))
            }
            guard let name = fn["name"] as? String, isNonEmpty(name) else {
                return .failure(APIError("\(prefix).function.name must be a non-empty string."))
            }
            guard names.insert(name).inserted else {
                return .failure(APIError("tools contains duplicate function name \"\(name)\"."))
            }
            var description: String?
            if let rawDesc = fn["description"], !(rawDesc is NSNull) {
                guard let desc = rawDesc as? String else {
                    return .failure(APIError("\(prefix).function.description must be a string."))
                }
                description = desc
            }
            var parameters: [String: JSONValue]?
            if let rawParams = fn["parameters"], !(rawParams is NSNull) {
                guard let paramsObj = rawParams as? [String: Any],
                      case .object(let converted)? = JSONValue(any: paramsObj) else {
                    return .failure(APIError("\(prefix).function.parameters must be an object."))
                }
                if let err = validateParametersSchema(converted, path: "\(prefix).function.parameters") {
                    return .failure(err)
                }
                parameters = converted
            }
            tools.append(ToolDefinition(name: name, description: description, parameters: parameters))
        }
        return .success(tools)
    }

    private static func parseToolChoice(_ raw: Any?, tools: [ToolDefinition]) -> Result<ToolChoice, APIError> {
        guard let raw, !(raw is NSNull) else { return .success(.auto) }
        if let s = raw as? String {
            switch s {
            case "auto": return .success(.auto)
            case "none": return .success(.none)
            case "required":
                guard !tools.isEmpty else { return .failure(APIError("tool_choice \"required\" requires at least one tool.")) }
                return .success(.required)
            default:
                return .failure(APIError("Invalid tool_choice \"\(s)\". Use auto, none, required, or a function object."))
            }
        }
        guard let dict = raw as? [String: Any] else {
            return .failure(APIError("tool_choice must be a string or an object."))
        }
        guard (dict["type"] as? String) == "function" else {
            return .failure(APIError("tool_choice.type must be \"function\" when tool_choice is an object."))
        }
        guard let fn = dict["function"] as? [String: Any] else {
            return .failure(APIError("tool_choice.function must be an object."))
        }
        guard let name = fn["name"] as? String, isNonEmpty(name) else {
            return .failure(APIError("tool_choice.function.name must be a non-empty string."))
        }
        guard tools.contains(where: { $0.name == name }) else {
            return .failure(APIError("tool_choice names function \"\(name)\" which is not present in tools."))
        }
        return .success(.function(name))
    }

    private static func parseMessageToolCalls(_ raw: Any?, role: String, idx: Int) -> Result<[ToolCall], APIError> {
        guard let raw, !(raw is NSNull) else { return .success([]) }
        guard let entries = raw as? [Any] else { return .failure(APIError("messages[\(idx)].tool_calls must be an array.")) }
        if entries.isEmpty { return .success([]) }
        guard role == "assistant" else { return .failure(APIError("messages[\(idx)].tool_calls are only allowed on assistant messages.")) }
        var calls: [ToolCall] = []
        for (i, entry) in entries.enumerated() {
            let p = "messages[\(idx)].tool_calls[\(i)]"
            guard let dict = entry as? [String: Any] else { return .failure(APIError("\(p) must be an object.")) }
            guard let id = dict["id"] as? String, isNonEmpty(id) else {
                return .failure(APIError("\(p).id must be a non-empty string."))
            }
            guard (dict["type"] as? String) == "function" else {
                return .failure(APIError("\(p).type must be \"function\"."))
            }
            guard let fn = dict["function"] as? [String: Any] else {
                return .failure(APIError("\(p).function must be an object."))
            }
            guard let name = fn["name"] as? String, isNonEmpty(name) else {
                return .failure(APIError("\(p).function.name must be a non-empty string."))
            }
            let arguments: String
            if let rawArgs = fn["arguments"], !(rawArgs is NSNull) {
                if let str = rawArgs as? String { arguments = str }
                else if let obj = rawArgs as? [String: Any], let jv = JSONValue(any: obj) { arguments = jv.jsonString() }
                else { return .failure(APIError("\(p).function.arguments must be a JSON string or object.")) }
            } else {
                return .failure(APIError("\(p).function.arguments is required."))
            }
            calls.append(ToolCall(id: id, name: name, arguments: arguments))
        }
        return .success(calls)
    }

    private static func decodeMessageContent(_ raw: Any?, role: String, path: String) -> Result<String, APIError> {
        guard let raw, !(raw is NSNull) else {
            return role == "tool" ? .failure(APIError("\(path).content is required for tool messages.")) : .success("")
        }
        if let text = raw as? String { return .success(text) }
        guard let parts = raw as? [[String: Any]] else {
            return .failure(APIError("\(path).content must be a string or an array of text parts."))
        }
        var text = ""
        for (i, part) in parts.enumerated() {
            guard let type = part["type"] as? String else {
                return .failure(APIError("\(path).content[\(i)].type must be a string."))
            }
            if type == "text" {
                guard let value = part["text"] as? String else {
                    return .failure(APIError("\(path).content[\(i)].text must be a string."))
                }
                text += value
            } else if type == "image_url" {
                return .failure(APIError("Images are not supported by the local API yet."))
            }
        }
        return .success(text)
    }

    public static func chatRequest(_ body: Data) -> Result<ChatRequest, APIError> {
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return .failure(APIError("The body is not a JSON object."))
        }
        guard let raw = obj["messages"] as? [[String: Any]], !raw.isEmpty else {
            return .failure(APIError("messages must be a non-empty array."))
        }
        let tools: [ToolDefinition]
        switch parseTools(obj["tools"]) {
        case .success(let t): tools = t
        case .failure(let e): return .failure(e)
        }
        let toolChoice: ToolChoice
        switch parseToolChoice(obj["tool_choice"], tools: tools) {
        case .success(let c): toolChoice = c
        case .failure(let e): return .failure(e)
        }
        var messages: [Message] = []
        for (i, m) in raw.enumerated() {
            guard let role = m["role"] as? String else { return .failure(APIError("messages[\(i)] needs a role.")) }
            let content: String
            switch decodeMessageContent(m["content"], role: role, path: "messages[\(i)]") {
            case .success(let text): content = text
            case .failure(let e): return .failure(e)
            }
            var toolCallID: String?
            if role == "tool" {
                guard let rawID = m["tool_call_id"] as? String, isNonEmpty(rawID) else {
                    return .failure(APIError("messages[\(i)] (role \"tool\") needs a non-empty tool_call_id."))
                }
                toolCallID = rawID
            }
            var name: String?
            if let rawName = m["name"], !(rawName is NSNull) {
                guard let s = rawName as? String, role != "tool" || isNonEmpty(s) else {
                    return .failure(APIError("messages[\(i)].name must be a non-empty string."))
                }
                name = s
            }
            let toolCalls: [ToolCall]
            switch parseMessageToolCalls(m["tool_calls"], role: role, idx: i) {
            case .success(let c): toolCalls = c
            case .failure(let e): return .failure(e)
            }
            messages.append(Message(role: role, content: content, toolCallID: toolCallID, name: name, toolCalls: toolCalls))
        }
        guard let lastRole = messages.last?.role, lastRole == "user" || lastRole == "tool" else {
            return .failure(APIError("The last message must be from the user or a tool."))
        }
        let requested = (obj["max_completion_tokens"] as? Int) ?? (obj["max_tokens"] as? Int) ?? 768
        let temperature = (obj["temperature"] as? NSNumber)?.floatValue ?? 0.7
        return .success(ChatRequest(messages: messages, maxTokens: max(1, min(requested, maxReplyTokens)),
                                    temperature: max(0, min(temperature, 2)), stream: (obj["stream"] as? Bool) ?? false,
                                    tools: tools, toolChoice: toolChoice))
    }

    // MARK: Responses & SSE chunks

    /// Why the caller's tools cannot be used now, or nil. `blocked`: the model still sees the phone's own tools and would mix
    /// the two up. Said before anything is generated, so no wrong call is ever sent.
    public static func toolsProblem(_ request: ChatRequest, blocked: Bool) -> String? {
        guard blocked else { return nil }
        let offered = !request.tools.isEmpty && request.toolChoice != .none
        let used = request.messages.contains { !$0.toolCalls.isEmpty || $0.toolCallID != nil || $0.role == "tool" }
        guard offered || used else { return nil }
        return "Tools from a caller do not work while Phone tools is on: this version of the model engine would mix them up. "
            + "In LocalFrontier, turn off Settings > Phone tools and send the request again. Requests without tools work."
    }

    /// How a turn ended, for the caller: `finished` with its finish_reason, `cut` (stopped on the phone with words still to
    /// come) or `failed`. Half an answer is not called finished.
    public enum Ending: Equatable, Sendable { case finished(String), cut, failed }

    public static func ending(rc: Int32, stopped: Bool, tokens: Int, maxTokens: Int,
                              contextTokens: Int = 0, contextWindow: Int = .max) -> Ending {
        if rc != 0 { return .failed }
        if tokens >= maxTokens || contextTokens >= contextWindow { return .finished("length") }
        return stopped ? .cut : .finished("stop")
    }

    public static let modelID = "qwen4-35b-a3b"   // the name when the caller of these gives none

    public static func models(created: Int, model: String = modelID, contextWindow: Int? = nil, tools: Bool = true) -> [String: Any] {
        var limits: [String: Any] = ["tools": tools]
        var entry: [String: Any] = ["id": model, "object": "model", "created": created, "owned_by": "localfrontier"]
        if let contextWindow {
            entry["context_length"] = contextWindow
            entry["max_model_len"] = contextWindow
            limits["context_window"] = contextWindow
        }
        entry["capabilities"] = ["text_generation": true, "limits": limits] as [String: Any]
        return ["object": "list", "data": [entry]]
    }

    public static func completion(id: String, created: Int, model: String = modelID, text: String, finish: String,
                                  promptTokens: Int, completionTokens: Int) -> [String: Any] {
        ["id": id, "object": "chat.completion", "created": created, "model": model,
         "choices": [["index": 0, "message": ["role": "assistant", "content": text], "finish_reason": finish]],
         "usage": ["prompt_tokens": promptTokens, "completion_tokens": completionTokens,
                   "total_tokens": promptTokens + completionTokens]]
    }

    public static func completion(id: String, created: Int, model: String = modelID, text: String?, toolCalls: [ToolCall], finish: String,
                                  promptTokens: Int, completionTokens: Int) -> [String: Any] {
        guard !toolCalls.isEmpty else {
            return completion(id: id, created: created, model: model, text: text ?? "", finish: finish,
                              promptTokens: promptTokens, completionTokens: completionTokens)
        }
        let contentValue: Any = (text?.isEmpty == false) ? text! : NSNull()
        let wireCalls: [[String: Any]] = toolCalls.map {
            ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.arguments]]
        }
        let message: [String: Any] = ["role": "assistant", "content": contentValue, "tool_calls": wireCalls]
        let finishReason = (finish == "length") ? "length" : "tool_calls"
        return ["id": id, "object": "chat.completion", "created": created, "model": model,
                "choices": [["index": 0, "message": message, "finish_reason": finishReason]],
                "usage": ["prompt_tokens": promptTokens, "completion_tokens": completionTokens,
                          "total_tokens": promptTokens + completionTokens]]
    }

    public static func chunk(id: String, created: Int, model: String = modelID, delta: String?, finish: String?) -> [String: Any] {
        var d: [String: Any] = [:]
        if let delta { d["content"] = delta }
        return ["id": id, "object": "chat.completion.chunk", "created": created, "model": model,
                "choices": [["index": 0, "delta": d, "finish_reason": (finish as Any?) ?? NSNull()]]]
    }

    public static func roleChunk(id: String, created: Int, model: String = modelID) -> [String: Any] {
        ["id": id, "object": "chat.completion.chunk", "created": created, "model": model,
         "choices": [["index": 0, "delta": ["role": "assistant"], "finish_reason": NSNull()]]]
    }

    public static func toolCallChunk(id: String, created: Int, model: String = modelID, index: Int,
                                     callID: String?, name: String?, arguments: String) -> [String: Any] {
        var fn: [String: Any] = ["arguments": arguments]
        if let name { fn["name"] = name }
        var tc: [String: Any] = ["index": index, "function": fn]
        if let callID { tc["id"] = callID; tc["type"] = "function" }
        return ["id": id, "object": "chat.completion.chunk", "created": created, "model": model,
                "choices": [["index": 0, "delta": ["tool_calls": [tc]], "finish_reason": NSNull()]]]
    }
}
