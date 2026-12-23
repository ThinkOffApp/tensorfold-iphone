import Foundation

extension LocalAPICore {
    // MARK: - Balanced JSON Scanning & Call-Style Helpers

    static func balancedJSONObjectEnd(in text: String, from start: String.Index) -> String.Index? {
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

    static func parseFallbackJSONCalls(
        _ reply: String, allowed: [String: ToolDefinition], idGenerator: () -> String
    ) -> ParsedReply? {
        let body = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("{"), body.hasSuffix("}") {
            let calls = parseJSONCalls(body, allowed: allowed, requireArgumentsKey: true, idGenerator: idGenerator)
            return calls.isEmpty ? nil : ParsedReply(text: "", toolCalls: calls)
        }
        guard let open = reply.range(of: "```") else { return nil }
        let afterTicks = open.upperBound
        let lineEnd = reply[afterTicks...].firstIndex(of: "\n") ?? reply.endIndex
        let info = reply[afterTicks..<lineEnd].trimmingCharacters(in: .whitespaces).lowercased()
        guard info.isEmpty || info == "json", lineEnd < reply.endIndex else { return nil }
        let contentStart = reply.index(after: lineEnd)
        guard let close = reply.range(of: "```", options: .backwards, range: contentStart..<reply.endIndex) else {
            return nil
        }
        let inner = reply[contentStart..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard inner.hasPrefix("{"), inner.hasSuffix("}") else { return nil }
        let calls = parseJSONCalls(inner, allowed: allowed, requireArgumentsKey: true, idGenerator: idGenerator)
        guard !calls.isEmpty else { return nil }
        var lead = reply[..<open.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let leadLow = lead.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "#:* \t"))
        if leadLow == "tool call" { lead = "" }
        let tail = reply[close.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = [lead, tail].filter { !$0.isEmpty }.joined(separator: "\n")
        return ParsedReply(text: rest, toolCalls: calls)
    }

    /// Parses one or more call-style entries (`name({...})`, optionally prefixed with `1. `, `<function=`, or `/`).
    static func scanFunctionCallList(
        in text: String, from start: String.Index, allowed: [String: ToolDefinition],
        allowRepair: Bool, idGenerator: () -> String
    ) -> ([ToolCall], String.Index)? {
        var cur = start
        var out: [ToolCall] = []
        while cur < text.endIndex {
            let ws = skipWhitespace(in: text, from: cur)
            let itemStart = skipListMarker(in: text, from: ws)
            guard let (call, next) = scanSingleFunctionCall(
                in: text, from: itemStart, allowed: allowed, idGenerator: idGenerator
            ) else { break }
            out.append(call)
            cur = next
        }
        guard !out.isEmpty else { return nil }
        let afterClose = consumeOptionalClosingTags(in: text, from: cur, allowTruncatedClose: allowRepair)
        if !allowRepair {
            let ws = skipWhitespace(in: text, from: cur)
            guard ws < text.endIndex,
                  text[ws...].hasPrefix("</tool_calls>") || text[ws...].hasPrefix("</tool_call>")
                      || text[ws...].hasPrefix("</tool>") else { return nil }
        }
        return (out, afterClose)
    }

    private static func skipListMarker(in text: String, from start: String.Index) -> String.Index {
        var i = start
        while i < text.endIndex, text[i].isNumber { i = text.index(after: i) }
        guard i > start, i < text.endIndex, text[i] == "." else { return start }
        return skipWhitespace(in: text, from: text.index(after: i))
    }

    private static func scanSingleFunctionCall(
        in text: String, from start: String.Index, allowed: [String: ToolDefinition], idGenerator: () -> String
    ) -> (ToolCall, String.Index)? {
        var nameStart = start
        if text[nameStart...].hasPrefix("<function=") { nameStart = text.index(nameStart, offsetBy: 10) }
        else if text[nameStart...].hasPrefix("function=") { nameStart = text.index(nameStart, offsetBy: 9) }
        else if nameStart < text.endIndex, text[nameStart] == "/" { nameStart = text.index(after: nameStart) }
        var i = nameStart
        while i < text.endIndex {
            let ch = text[i]
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == "." { i = text.index(after: i) }
            else { break }
        }
        guard i > nameStart, let tool = allowed[String(text[nameStart..<i])] else { return nil }
        let name = tool.name
        let parenIdx = skipWhitespace(in: text, from: i)
        guard parenIdx < text.endIndex, text[parenIdx] == "(" else { return nil }
        let argStart = skipWhitespace(in: text, from: text.index(after: parenIdx))
        guard argStart < text.endIndex else { return nil }
        let args: [String: JSONValue]
        var afterParen: String.Index
        if text[argStart] == ")" {
            args = [:]; afterParen = text.index(after: argStart)
        } else if text[argStart] == "{" {
            guard let jsonEnd = balancedJSONObjectEnd(in: text, from: argStart),
                  let data = String(text[argStart..<jsonEnd]).data(using: .utf8),
                  let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  case .object(let dict)? = JSONValue(any: raw) else { return nil }
            let closeParen = skipWhitespace(in: text, from: jsonEnd)
            guard closeParen < text.endIndex, text[closeParen] == ")" else { return nil }
            args = dict; afterParen = text.index(after: closeParen)
        } else if let kv = parseKeyValueCallArgs(in: text, from: argStart) {
            args = kv.args; afterParen = kv.afterParen
        } else { return nil }
        // Consume optional stray closing brace/angle-bracket after `<function=name({...})}`.
        if afterParen < text.endIndex, text[afterParen] == "}" || text[afterParen] == ">" {
            afterParen = text.index(after: afterParen)
        }
        return (ToolCall(id: idGenerator(), name: name, arguments: coerceObject(args, tool: tool).jsonString()), afterParen)
    }

    private static func parseKeyValueCallArgs(
        in text: String, from start: String.Index
    ) -> (args: [String: JSONValue], afterParen: String.Index)? {
        var i = start, depth = 0, inStr = false, escaped = false, args: [String: JSONValue] = [:]
        var pairStart = start
        while i < text.endIndex {
            let ch = text[i]
            if inStr {
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inStr = false }
            } else if ch == "\"" { inStr = true }
            else if ch == "{" || ch == "[" || ch == "(" { depth += 1 }
            else if ch == "}" || ch == "]" { depth -= 1; if depth < 0 { return nil } }
            else if ch == "," && depth == 0 || (ch == ")" && depth == 0) {
                let seg = text[pairStart..<i].trimmingCharacters(in: .whitespacesAndNewlines)
                if !seg.isEmpty {
                    guard let sep = seg.firstIndex(where: { $0 == ":" || $0 == "=" }) else { return nil }
                    let key = seg[..<sep].trimmingCharacters(in: .whitespacesAndNewlines)
                        .trimmingCharacters(in: .init(charactersIn: "\"'"))
                    let val = seg[seg.index(after: sep)...].trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !key.isEmpty else { return nil }
                    if let d = val.data(using: .utf8),
                       let raw = try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed),
                       let jv = JSONValue(any: raw) { args[key] = jv } else { args[key] = .string(val) }
                }
                if ch == ")" { return args.isEmpty ? nil : (args, text.index(after: i)) }
                pairStart = text.index(after: i)
            } else if ch == ")" { depth -= 1 }
            i = text.index(after: i)
        }
        return nil
    }

    static func parseJSONCalls(
        _ jsonText: String, allowed: [String: ToolDefinition], requireArgumentsKey: Bool, idGenerator: () -> String
    ) -> [ToolCall] {
        guard let data = jsonText.data(using: .utf8),
              let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        if let list = raw["tool_calls"] as? [[String: Any]] {
            let parsed = list.compactMap {
                parseJSONCallDict($0, allowed: allowed, requireArgumentsKey: false, idGenerator: idGenerator)
            }
            return parsed.count == list.count ? parsed : []
        }
        return parseJSONCallDict(
            raw, allowed: allowed, requireArgumentsKey: requireArgumentsKey, idGenerator: idGenerator
        ).map { [$0] } ?? []
    }

    private static func parseJSONCallDict(
        _ raw: [String: Any], allowed: [String: ToolDefinition], requireArgumentsKey: Bool, idGenerator: () -> String
    ) -> ToolCall? {
        guard let name = (raw["name"] as? String) ?? (raw["tool"] as? String) ?? (raw["tool_name"] as? String),
              let tool = allowed[name] else { return nil }
        let rawArgs = raw["arguments"] ?? raw["parameters"] ?? raw["params"]
        if requireArgumentsKey && rawArgs == nil { return nil }
        let argsObject: [String: JSONValue]
        if let dict = rawArgs as? [String: Any], case .object(let converted)? = JSONValue(any: dict) {
            argsObject = converted
        } else if let str = rawArgs as? String, let d = str.data(using: .utf8),
                  let parsed = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  case .object(let converted)? = JSONValue(any: parsed) {
            argsObject = converted
        } else if rawArgs == nil || rawArgs is NSNull {
            argsObject = [:]
        } else {
            return nil
        }
        return ToolCall(id: idGenerator(), name: name, arguments: coerceObject(argsObject, tool: tool).jsonString())
    }
}
