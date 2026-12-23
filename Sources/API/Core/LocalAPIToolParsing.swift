import Foundation

extension LocalAPICore {
    public struct ParsedReply: Equatable, Sendable {
        public let text: String
        public let toolCalls: [ToolCall]
        public init(text: String, toolCalls: [ToolCall]) { self.text = text; self.toolCalls = toolCalls }
    }

    /// Generates an OpenAI-compatible tool call ID matching macOS TensorFold (`call_` + 24 lowercase hex chars).
    public static func newToolCallID() -> String {
        "call_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(24)
    }

    /// Parses Qwen XML (`<tool_call><function=...></function></tool_call>` or bare `<function=...>`)
    /// and Hermes JSON (`<tool_call>{"name":...,"arguments":...}</tool_call>`, bare or fenced JSON)
    /// tool calls from model output, coercing argument values against the caller's JSON schemas.
    ///
    /// Never references phone-local tool lists: only caller-supplied `tools` (further narrowed by
    /// `toolChoice == .function(name)`) are accepted.
    public static func parseToolCalls(
        from reply: String,
        tools: [ToolDefinition],
        toolChoice: ToolChoice = .auto,
        allowRepair: Bool = true,
        idGenerator: () -> String = LocalAPICore.newToolCallID
    ) -> ParsedReply {
        guard !tools.isEmpty, toolChoice != .none else {
            return ParsedReply(text: reply, toolCalls: [])
        }
        let allowed: [String: ToolDefinition]
        switch toolChoice {
        case .none:
            return ParsedReply(text: reply, toolCalls: [])
        case .function(let name):
            guard let def = tools.first(where: { $0.name == name }) else {
                return ParsedReply(text: reply, toolCalls: [])
            }
            allowed = [name: def]
        case .auto, .required:
            var map: [String: ToolDefinition] = [:]
            for tool in tools where map[tool.name] == nil {
                map[tool.name] = tool
            }
            allowed = map
        }

        var prose = ""
        var calls: [ToolCall] = []
        var index = reply.startIndex
        var prevChar: Character?

        while index < reply.endIndex {
            let slice = reply[index...]

            // 1. Reasoning spans (<thinking> / <think>): ignore calls inside closed spans;
            //    recover unclosed blank spans that jump straight to a tool call at EOS.
            if let (openTag, closeTag) = reasoningTags.first(where: { slice.hasPrefix($0.0) }) {
                let afterOpen = reply.index(index, offsetBy: openTag.count)
                if let closeRange = reply.range(of: closeTag, range: afterOpen..<reply.endIndex) {
                    prose.append(contentsOf: reply[index..<closeRange.upperBound])
                    prevChar = reply[reply.index(before: closeRange.upperBound)]
                    index = closeRange.upperBound
                    continue
                }
                let content = reply[afterOpen...].drop(while: \.isWhitespace)
                if content.hasPrefix("<tool_call>") || content.hasPrefix("<function=") {
                    prevChar = content.startIndex > reply.startIndex ? reply[reply.index(before: content.startIndex)] : nil
                    index = content.startIndex
                    continue
                }
                prose.append(contentsOf: slice)
                break
            }

            // 2. Markdown fenced code blocks (``` or ~~~ at line start).
            let atLineStart = (prevChar == nil || prevChar == "\n")
            if atLineStart, let ch = slice.first, ch == "`" || ch == "~" {
                let count = runLength(in: reply, from: index, matching: ch)
                if count >= 3 {
                    let afterOpen = reply.index(index, offsetBy: count)
                    let end = closingFenceEnd(in: reply, from: afterOpen, char: ch, minCount: count) ?? reply.endIndex
                    prose.append(contentsOf: reply[index..<end])
                    prevChar = end > index ? reply[reply.index(before: end)] : prevChar
                    index = end
                    continue
                }
            }

            // 3. Inline code spans (`...`).
            if slice.first == "`" {
                let count = runLength(in: reply, from: index, matching: "`")
                let afterOpen = reply.index(index, offsetBy: count)
                if let closeEnd = closingCodeSpanEnd(in: reply, from: afterOpen, count: count) {
                    prose.append(contentsOf: reply[index..<closeEnd])
                    prevChar = reply[reply.index(before: closeEnd)]
                    index = closeEnd
                    continue
                }
            }

            // 4. Framed <tool_call>...</tool_call> (or bare tool_call> when engine drops "<").
            if slice.hasPrefix("<tool_call>") || slice.hasPrefix("tool_call>") {
                let openLen = slice.hasPrefix("<tool_call>") ? 11 : 10
                var afterOpen = skipWhitespace(in: reply, from: reply.index(index, offsetBy: openLen))
                // Qwen4 occasionally doubles the opening tag as "<tool_call>tool_call>" or "<tool_call><tool_call>".
                while afterOpen < reply.endIndex {
                    if reply[afterOpen...].hasPrefix("<tool_call>") {
                        afterOpen = skipWhitespace(in: reply, from: reply.index(afterOpen, offsetBy: 11))
                    } else if reply[afterOpen...].hasPrefix("tool_call>") {
                        afterOpen = skipWhitespace(in: reply, from: reply.index(afterOpen, offsetBy: 10))
                    } else {
                        break
                    }
                }
                if afterOpen < reply.endIndex, reply[afterOpen...].hasPrefix("<function=") {
                    if let payload = scanQwenXML(in: reply, from: afterOpen, allowMissingFunctionClose: allowRepair),
                       let tool = allowed[payload.name] {
                        let args = coerceXMLArguments(payload.parameters, tool: tool)
                        calls.append(ToolCall(id: idGenerator(), name: payload.name, arguments: args.jsonString()))
                        let next = consumeOptionalClosingTags(in: reply, from: payload.end)
                        prevChar = next > index ? reply[reply.index(before: next)] : prevChar
                        index = next
                        continue
                    }
                    let fallbackEnd = reply.range(of: "</tool_call>", range: afterOpen..<reply.endIndex)?.upperBound ?? reply.endIndex
                    prose.append(contentsOf: reply[index..<fallbackEnd])
                    prevChar = reply[reply.index(before: fallbackEnd)]
                    index = fallbackEnd
                    continue
                }
                if afterOpen < reply.endIndex, reply[afterOpen] == "{" {
                    if let jsonEnd = balancedJSONObjectEnd(in: reply, from: afterOpen) {
                        let jsonSlice = String(reply[afterOpen..<jsonEnd])
                        let next = consumeOptionalClosingTags(in: reply, from: jsonEnd)
                        if let call = parseJSONCallObject(jsonSlice, allowed: allowed, requireArgumentsKey: false, idGenerator: idGenerator) {
                            calls.append(call)
                            prevChar = next > index ? reply[reply.index(before: next)] : prevChar
                            index = next
                            continue
                        }
                        prose.append(contentsOf: reply[index..<next])
                        prevChar = reply[reply.index(before: next)]
                        index = next
                        continue
                    }
                    prose.append(contentsOf: reply[index..<reply.endIndex])
                    break
                }
                let tagEnd = reply.index(index, offsetBy: openLen)
                prose.append(contentsOf: reply[index..<tagEnd])
                prevChar = ">"
                index = tagEnd
                continue
            }

            // 5. Bare <function=NAME>...</function> (if engine stripped <tool_call>).
            if slice.hasPrefix("<function=") {
                if let payload = scanQwenXML(in: reply, from: index, allowMissingFunctionClose: allowRepair),
                   let tool = allowed[payload.name] {
                    let args = coerceXMLArguments(payload.parameters, tool: tool)
                    calls.append(ToolCall(id: idGenerator(), name: payload.name, arguments: args.jsonString()))
                    let next = consumeOptionalClosingTags(in: reply, from: payload.end)
                    prevChar = next > index ? reply[reply.index(before: next)] : prevChar
                    index = next
                    continue
                }
                let end = reply.index(index, offsetBy: 10)
                prose.append(contentsOf: reply[index..<end])
                prevChar = "="
                index = end
                continue
            }

            let ch = reply[index]
            prose.append(ch)
            prevChar = ch
            index = reply.index(after: index)
        }

        // 6. Whole-reply bare JSON or fenced ```json fallback.
        if calls.isEmpty,
           let jsonCall = parseFallbackJSONCall(reply, allowed: allowed, idGenerator: idGenerator) {
            return ParsedReply(text: "", toolCalls: [jsonCall])
        }

        if calls.isEmpty {
            return ParsedReply(text: reply, toolCalls: [])
        }
        return ParsedReply(text: prose.trimmingCharacters(in: .whitespacesAndNewlines), toolCalls: calls)
    }

    // MARK: - Structural Qwen XML Scanner

    private static let reasoningTags: [(String, String)] = [("<thinking>", "</thinking>"), ("<think>", "</think>")]
    private struct XMLPayload { let name: String; let parameters: [(name: String, value: Substring)]; let end: String.Index }

    private static func scanQwenXML(in text: String, from start: String.Index, allowMissingFunctionClose: Bool) -> XMLPayload? {
        let functionOpen = "<function=", functionClose = "</function>"
        let parameterOpen = "<parameter=", parameterClose = "</parameter>"
        let implicitParameterClose = "\n" + parameterOpen

        guard text[start...].hasPrefix(functionOpen) else { return nil }
        var index = text.index(start, offsetBy: functionOpen.count)
        guard let nameEnd = text[index...].firstIndex(of: ">") else { return nil }
        var rawName = text[index..<nameEnd].trimmingCharacters(in: .whitespacesAndNewlines)
        let selfClosing = rawName.hasSuffix("/")
        if selfClosing { rawName = String(rawName.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) }
        if rawName.hasSuffix("()") { rawName = String(rawName.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines) }
        if (rawName.hasPrefix("\"") && rawName.hasSuffix("\"")) || (rawName.hasPrefix("'") && rawName.hasSuffix("'")),
           rawName.count >= 2 { rawName = String(rawName.dropFirst().dropLast()) }
        guard !rawName.isEmpty, !rawName.contains(where: \.isWhitespace) else { return nil }
        let funcName = rawName
        index = text.index(after: nameEnd)
        if selfClosing { return XMLPayload(name: funcName, parameters: [], end: index) }

        var parameters: [(name: String, value: Substring)] = []

        while true {
            index = skipWhitespace(in: text, from: index)
            guard index < text.endIndex else {
                return allowMissingFunctionClose ? XMLPayload(name: funcName, parameters: parameters, end: index) : nil
            }
            if text[index...].hasPrefix(functionClose) {
                return XMLPayload(name: funcName, parameters: parameters, end: text.index(index, offsetBy: functionClose.count))
            }
            if allowMissingFunctionClose {
                let rem = text[index...]
                if rem.hasPrefix("</tool_call>") { return XMLPayload(name: funcName, parameters: parameters, end: index) }
                if functionClose.hasPrefix(rem) || "</tool_call>".hasPrefix(rem) {
                    return XMLPayload(name: funcName, parameters: parameters, end: text.endIndex)
                }
            }
            if !text[index...].hasPrefix(parameterOpen) {
                guard text[index] == "<", let tagEnd = text[text.index(after: index)...].firstIndex(of: ">") else { return nil }
                let tag = text[text.index(after: index)..<tagEnd].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tag.isEmpty, !tag.hasPrefix("/"), !tag.contains(where: \.isWhitespace) else { return nil }
                let valueStart = text.index(after: tagEnd)
                guard let close = text.range(of: "</\(tag)>", range: valueStart..<text.endIndex) else { return nil }
                parameters.append((name: tag, value: text[valueStart..<close.lowerBound]))
                index = close.upperBound
                continue
            }
            index = text.index(index, offsetBy: parameterOpen.count)

            guard let paramNameEnd = text[index...].firstIndex(of: ">") else { return nil }
            let paramName = text[index..<paramNameEnd].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !paramName.isEmpty, !paramName.contains(where: \.isWhitespace) else { return nil }
            let valueStart = text.index(after: paramNameEnd)

            let explicitClose = text.range(of: parameterClose, range: valueStart..<text.endIndex)
            let searchLimit = explicitClose?.lowerBound ?? text.endIndex
            if let implicitClose = text.range(of: implicitParameterClose, range: valueStart..<searchLimit) {
                let nextParam = text.index(after: implicitClose.lowerBound)
                parameters.append((name: paramName, value: text[valueStart..<nextParam]))
                index = nextParam
                continue
            }
            if let valueEnd = explicitClose {
                parameters.append((name: paramName, value: text[valueStart..<valueEnd.lowerBound]))
                index = valueEnd.upperBound
                continue
            }
            // No </parameter> found anywhere ahead: EOS repair closes at </function>, </tool_call>, or EOF.
            guard allowMissingFunctionClose else { return nil }
            let fallbackRange = [functionClose, "</tool_call>"]
                .compactMap { text.range(of: $0, range: valueStart..<text.endIndex) }
                .min { $0.lowerBound < $1.lowerBound }
            let valueEnd = fallbackRange?.lowerBound ?? text.endIndex
            parameters.append((name: paramName, value: text[valueStart..<valueEnd]))
            index = valueEnd
        }
    }

    // MARK: - Balanced JSON Scanning & Fallback

    private static func balancedJSONObjectEnd(in text: String, from start: String.Index) -> String.Index? {
        guard start < text.endIndex, text[start] == "{" else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var i = start
        while i < text.endIndex {
            let ch = text[i]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
            } else {
                if ch == "\"" { inString = true }
                else if ch == "{" { depth += 1 }
                else if ch == "}" {
                    depth -= 1
                    if depth == 0 { return text.index(after: i) }
                }
            }
            i = text.index(after: i)
        }
        return nil
    }

    private static func parseFallbackJSONCall(_ reply: String, allowed: [String: ToolDefinition], idGenerator: () -> String) -> ToolCall? {
        var body = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("```") {
            let firstLineEnd = body.firstIndex(of: "\n") ?? body.endIndex
            let info = body[body.index(body.startIndex, offsetBy: 3)..<firstLineEnd]
                .trimmingCharacters(in: .whitespaces).lowercased()
            guard info.isEmpty || info == "json", firstLineEnd < body.endIndex else { return nil }
            body = String(body[body.index(after: firstLineEnd)...])
            if let close = body.range(of: "```", options: .backwards) {
                let tail = body[close.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                guard tail.isEmpty else { return nil }
                body = String(body[..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                return nil
            }
        }
        guard body.hasPrefix("{"), body.hasSuffix("}") else { return nil }
        return parseJSONCallObject(body, allowed: allowed, requireArgumentsKey: true, idGenerator: idGenerator)
    }

    private static func parseJSONCallObject(_ jsonText: String, allowed: [String: ToolDefinition], requireArgumentsKey: Bool, idGenerator: () -> String) -> ToolCall? {
        guard let data = jsonText.data(using: .utf8),
              let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let name = raw["name"] as? String,
              let tool = allowed[name] else { return nil }

        let hasArgsKey = raw["arguments"] != nil || raw["parameters"] != nil
        if requireArgumentsKey && !hasArgsKey { return nil }

        let rawArgs = raw["arguments"] ?? raw["parameters"]
        let argsObject: [String: JSONValue]
        if let dict = rawArgs as? [String: Any], case .object(let converted)? = JSONValue(any: dict) {
            argsObject = converted
        } else if let str = rawArgs as? String,
                  let argData = str.data(using: .utf8),
                  let parsed = (try? JSONSerialization.jsonObject(with: argData)) as? [String: Any],
                  case .object(let converted)? = JSONValue(any: parsed) {
            argsObject = converted
        } else if rawArgs == nil || rawArgs is NSNull {
            argsObject = [:]
        } else {
            return nil
        }
        let normalized = coerceObject(argsObject, tool: tool)
        return ToolCall(id: idGenerator(), name: name, arguments: normalized.jsonString())
    }

    // MARK: - Schema-Aware Parameter Coercion

    private static func coerceXMLArguments(_ params: [(name: String, value: Substring)], tool: ToolDefinition) -> JSONValue {
        var rawDict: [String: JSONValue] = [:]
        for (name, slice) in params {
            var value = String(slice)
            // Trim at most one leading and one trailing newline (matches Qwen3 Coder reference parser).
            if value.hasPrefix("\n") { value.removeFirst() }
            if value.hasSuffix("\n") { value.removeLast() }
            rawDict[name] = .string(value)
        }
        return coerceObject(rawDict, tool: tool)
    }

    private static func coerceObject(_ values: [String: JSONValue], tool: ToolDefinition) -> JSONValue {
        guard let schema = tool.parameters, case .object(let properties) = schema["properties"] else { return .object(values) }
        let defs: [String: JSONValue]? = if case .object(let d) = schema["$defs"] { d } else { nil }
        return .object(coerceProperties(values, properties: properties, extra: nil, defs: defs, depth: 0))
    }

    /// Maps keys case-insensitively to unique schema property names (exact matches always win) and coerces values.
    private static func coerceProperties(
        _ values: [String: JSONValue], properties: [String: JSONValue],
        extra: [String: JSONValue]?, defs: [String: JSONValue]?, depth: Int
    ) -> [String: JSONValue] {
        var lowerMap: [String: String?] = [:]
        for propKey in properties.keys {
            let low = propKey.lowercased()
            lowerMap[low] = lowerMap.keys.contains(low) ? nil : propKey
        }
        var out: [String: JSONValue] = [:]
        out.reserveCapacity(values.count)
        for (key, value) in values {
            let resolved: String
            if properties[key] != nil {
                resolved = key
            } else if let canonical = lowerMap[key.lowercased()] ?? nil, values[canonical] == nil {
                resolved = canonical
            } else {
                resolved = key
            }
            let propSchema: [String: JSONValue]? = if case .object(let ps) = properties[resolved] { ps } else { extra }
            out[resolved] = coerceValue(value, schema: propSchema, defs: defs, depth: depth)
        }
        return out
    }

    private static func coerceValue(
        _ value: JSONValue,
        schema: [String: JSONValue]?,
        defs: [String: JSONValue]?,
        depth: Int
    ) -> JSONValue {
        guard depth < 32, var schema else { return value }
        if case .string(let ref) = schema["$ref"], ref.hasPrefix("#/$defs/"),
           let def = defs?[String(ref.dropFirst("#/$defs/".count))],
           case .object(let defObj) = def {
            schema = defObj
        }
        guard let types = declaredTypes(in: schema, depth: depth) else { return value }

        var result = value
        if case .string(let text) = value {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if types.contains("null"), ["null", "none", "nil"].contains(trimmed.lowercased()) {
                return .null
            }
            // String guard: preserve raw text when the schema permits "string".
            if types.contains("string") {
                return value
            }
            var nonNull = types.subtracting(["null"])
            if nonNull.contains("number") { nonNull.remove("integer") }
            guard nonNull.count == 1, let target = nonNull.first else { return value }

            switch target {
            case "integer":
                result = parseNumber(trimmed, integerOnly: true) ?? value
            case "number":
                result = parseNumber(trimmed, integerOnly: false) ?? value
            case "boolean":
                switch trimmed.lowercased() {
                case "true", "1", "yes", "on": result = .bool(true)
                case "false", "0", "no", "off": result = .bool(false)
                default: break
                }
            case "object":
                if let data = trimmed.data(using: .utf8),
                   let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   let jv = JSONValue(any: raw), case .object = jv {
                    result = jv
                }
            case "array":
                if let data = trimmed.data(using: .utf8),
                   let raw = (try? JSONSerialization.jsonObject(with: data)) as? [Any],
                   let jv = JSONValue(any: raw), case .array = jv {
                    result = jv
                }
            default:
                break
            }
        }

        switch result {
        case .object(let obj):
            let properties: [String: JSONValue] = if case .object(let p) = schema["properties"] { p } else { [:] }
            let extra: [String: JSONValue]? = if case .object(let e) = schema["additionalProperties"] { e } else { nil }
            guard !properties.isEmpty || extra != nil else { return result }
            return .object(coerceProperties(obj, properties: properties, extra: extra, defs: defs, depth: depth + 1))
        case .array(let arr):
            guard case .object(let itemsSchema) = schema["items"] else { return result }
            return .array(arr.map { coerceValue($0, schema: itemsSchema, defs: defs, depth: depth + 1) })
        default:
            return result
        }
    }

    private static func declaredTypes(in schema: [String: JSONValue], depth: Int) -> Set<String>? {
        guard depth < 32 else { return nil }
        for unsupported in ["$ref", "$dynamicRef", "not", "if", "then", "else"] where schema[unsupported] != nil {
            return nil
        }
        var result: Set<String>?
        if let rawType = schema["type"] {
            switch rawType {
            case .string(let s):
                result = [s.lowercased()]
            case .array(let arr):
                let names = arr.compactMap { v -> String? in
                    if case .string(let s) = v { return s.lowercased() }
                    return nil
                }
                guard !names.isEmpty, names.count == arr.count else { return nil }
                result = Set(names)
            default:
                return nil
            }
            if result?.contains("number") == true { result?.insert("integer") }
        }
        for key in ["anyOf", "oneOf", "allOf"] {
            guard case .array(let branches) = schema[key], !branches.isEmpty else { continue }
            let branchTypes = branches.compactMap { b -> Set<String>? in
                guard case .object(let obj) = b else { return nil }
                return declaredTypes(in: obj, depth: depth + 1)
            }
            guard branchTypes.count == branches.count else { return nil }
            let combined = branchTypes.dropFirst().reduce(branchTypes[0]) {
                key == "allOf" ? $0.intersection($1) : $0.union($1)
            }
            result = result.map { $0.intersection(combined) } ?? combined
        }
        return result
    }

    private static func parseNumber(_ text: String, integerOnly: Bool) -> JSONValue? {
        if let i = Int(text) { return .int(i) }
        guard let d = Double(text), d.isFinite else { return nil }
        if let i = decimalInteger(text) { return .int(i) }
        return integerOnly ? nil : .double(d)
    }

    /// Parses exact integral decimals/exponents (e.g. "10.0", "1e2") without floating-point rounding.
    private static func decimalInteger(_ text: String) -> Int? {
        var body = text[...]
        let negative = body.first == "-"
        if body.first == "-" || body.first == "+" { body.removeFirst() }
        let parts = body.split(omittingEmptySubsequences: false) { $0 == "e" || $0 == "E" }
        guard parts.count <= 2 else { return nil }
        let exponent: Int
        if parts.count == 2 {
            guard let parsed = Int(parts[1]) else { return nil }
            exponent = parsed
        } else { exponent = 0 }
        let mantissa = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard mantissa.count <= 2 else { return nil }
        let fracCount = mantissa.count == 2 ? mantissa[1].count : 0
        var digits = mantissa.joined()
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        digits = String(digits.drop(while: { $0 == "0" }))
        if digits.isEmpty { return 0 }
        let (scale, overflow) = exponent.subtractingReportingOverflow(fracCount)
        guard !overflow else { return nil }
        if scale >= 0 {
            guard scale <= 19, digits.count <= 19 - scale else { return nil }
            digits += String(repeating: "0", count: scale)
        } else {
            guard scale > -digits.count, digits.suffix(-scale).allSatisfy({ $0 == "0" }) else { return nil }
            digits.removeLast(-scale)
        }
        return Int((negative ? "-" : "") + digits)
    }

    // MARK: - Small String Helpers

    private static func skipWhitespace(in text: String, from start: String.Index) -> String.Index {
        var i = start
        while i < text.endIndex, text[i].isWhitespace { i = text.index(after: i) }
        return i
    }
    private static func consumeOptionalClosingTags(in text: String, from start: String.Index) -> String.Index {
        var cur = start
        while true {
            let i = skipWhitespace(in: text, from: cur)
            if text[i...].hasPrefix("</tool_call>") { cur = text.index(i, offsetBy: 12) }
            else if text[i...].hasPrefix("</tool>") { cur = text.index(i, offsetBy: 7) }
            else { break }
        }
        return cur
    }
    private static func runLength(in text: String, from start: String.Index, matching ch: Character) -> Int {
        var count = 0, i = start
        while i < text.endIndex, text[i] == ch { count += 1; i = text.index(after: i) }
        return count
    }
    private static func closingFenceEnd(in text: String, from start: String.Index, char: Character, minCount: Int) -> String.Index? {
        var i = start, lineStart = false
        while i < text.endIndex {
            if lineStart && text[i] == char {
                let count = runLength(in: text, from: i, matching: char)
                if count >= minCount {
                    var end = text.index(i, offsetBy: count)
                    while end < text.endIndex, text[end] == " " || text[end] == "\t" { end = text.index(after: end) }
                    if end == text.endIndex || text[end] == "\n" { return end < text.endIndex ? text.index(after: end) : end }
                }
            }
            lineStart = (text[i] == "\n"); i = text.index(after: i)
        }
        return nil
    }
    private static func closingCodeSpanEnd(in text: String, from start: String.Index, count: Int) -> String.Index? {
        var i = start
        while i < text.endIndex {
            if text[i] == "`" {
                let run = runLength(in: text, from: i, matching: "`")
                if run == count { return text.index(i, offsetBy: run) }
                i = text.index(i, offsetBy: run)
            } else { i = text.index(after: i) }
        }
        return nil
    }
}
