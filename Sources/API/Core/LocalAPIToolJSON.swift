import Foundation

extension LocalAPICore {
    // MARK: - Balanced JSON Scanning & Call-Style Helpers

    /// Skips optional indentation, blockquote (`>`), and list markers before a markdown fence.
    static func skipFencePrefix(in text: String, from start: String.Index) -> String.Index {
        var i = start
        while i < text.endIndex {
            let before = i
            while i < text.endIndex, text[i] == " " || text[i] == "\t" { i = text.index(after: i) }
            if i < text.endIndex, text[i] == ">" {
                i = text.index(after: i)
                while i < text.endIndex, text[i] == " " || text[i] == "\t" { i = text.index(after: i) }
                continue
            }
            if i < text.endIndex, text[i] == "-" || text[i] == "*" || text[i] == "+" {
                let next = text.index(after: i)
                if next < text.endIndex, text[next] == " " || text[next] == "\t" {
                    i = text.index(after: next)
                    continue
                }
            }
            var j = i
            while j < text.endIndex, text[j].isNumber { j = text.index(after: j) }
            if j > i, j < text.endIndex, text[j] == "." {
                let next = text.index(after: j)
                if next < text.endIndex, text[next] == " " || text[next] == "\t" {
                    i = text.index(after: next)
                    continue
                }
            }
            if i == before { break }
        }
        return i
    }

    static func fenceOpen(
        in text: String, from lineStart: String.Index
    ) -> (char: Character, count: Int, afterFence: String.Index)? {
        let pos = skipFencePrefix(in: text, from: lineStart)
        guard pos < text.endIndex, text[pos] == "`" || text[pos] == "~" else { return nil }
        let ch = text[pos]
        var end = pos
        var count = 0
        while end < text.endIndex, text[end] == ch { count += 1; end = text.index(after: end) }
        guard count >= 3 else { return nil }
        return (ch, count, end)
    }

    static func balancedJSONObjectEnd(in text: String, from start: String.Index) -> String.Index? {
        balancedJSONEnd(in: text, from: start, open: "{", close: "}")
    }

    static func balancedJSONArrayEnd(in text: String, from start: String.Index) -> String.Index? {
        balancedJSONEnd(in: text, from: start, open: "[", close: "]")
    }

    private static func balancedJSONEnd(
        in text: String, from start: String.Index, open: Character, close: Character
    ) -> String.Index? {
        guard start < text.endIndex, text[start] == open else { return nil }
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
                else if ch == open { depth += 1 }
                else if ch == close {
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
        guard body.hasPrefix("```"), body.hasSuffix("```") else { return nil }
        let afterTicks = body.index(body.startIndex, offsetBy: 3)
        guard let lineEnd = body[afterTicks...].firstIndex(of: "\n") else { return nil }
        let info = body[afterTicks..<lineEnd].trimmingCharacters(in: .whitespaces).lowercased()
        guard info.isEmpty || info == "json" else { return nil }
        let contentStart = body.index(after: lineEnd)
        let closeStart = body.index(body.endIndex, offsetBy: -3)
        guard contentStart <= closeStart else { return nil }
        // Only accept a fenced JSON block when it is the entire reply (no earlier closing fence).
        guard body[contentStart..<closeStart].range(of: "```") == nil else { return nil }
        let inner = body[contentStart..<closeStart].trimmingCharacters(in: .whitespacesAndNewlines)
        guard inner.hasPrefix("{"), inner.hasSuffix("}") else { return nil }
        let calls = parseJSONCalls(inner, allowed: allowed, requireArgumentsKey: true, idGenerator: idGenerator)
        return calls.isEmpty ? nil : ParsedReply(text: "", toolCalls: calls)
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
        guard start < text.endIndex else { return start }
        if (text[start] == "-" || text[start] == "*"),
           case let next = text.index(after: start),
           next < text.endIndex, text[next] == " " || text[next] == "\t" {
            return skipWhitespace(in: text, from: next)
        }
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
        else if text[nameStart...].hasPrefix("functions.") { nameStart = text.index(nameStart, offsetBy: 10) }
        else if nameStart < text.endIndex, text[nameStart] == "/" || text[nameStart] == "<" { nameStart = text.index(after: nameStart) }
        var i = nameStart
        while i < text.endIndex {
            let ch = text[i]
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == "." { i = text.index(after: i) }
            else { break }
        }
        guard i > nameStart else { return nil }
        let rawName = String(text[nameStart..<i])
        let matchedTool: ToolDefinition
        if let exact = allowed[rawName] {
            matchedTool = exact
        } else if rawName.hasPrefix("function_"), let stripped = allowed[String(rawName.dropFirst(9))] {
            matchedTool = stripped
        } else {
            return nil
        }
        let name = matchedTool.name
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
        } else if let (kwArgs, closeEnd) = scanKeywordCallArgs(in: text, from: argStart) {
            args = kwArgs; afterParen = closeEnd
        } else {
            return nil
        }
        // Consume optional stray closing brace/angle-bracket after `<function=name({...})}`.
        if afterParen < text.endIndex, text[afterParen] == "}" || text[afterParen] == ">" {
            afterParen = text.index(after: afterParen)
        }
        return (ToolCall(id: idGenerator(), name: name, arguments: coerceObject(args, tool: matchedTool).jsonString()), afterParen)
    }

    /// Parses comma-separated `key=value` arguments up to the matching `)`, rejecting positional args.
    private static func scanKeywordCallArgs(
        in text: String, from start: String.Index
    ) -> ([String: JSONValue], String.Index)? {
        var cur = start
        var out: [String: JSONValue] = [:]
        while cur < text.endIndex {
            cur = skipWhitespace(in: text, from: cur)
            guard cur < text.endIndex, text[cur].isLetter || text[cur] == "_" else { return nil }
            let keyStart = cur
            while cur < text.endIndex, text[cur].isLetter || text[cur].isNumber || text[cur] == "_" || text[cur] == "-" {
                cur = text.index(after: cur)
            }
            let key = String(text[keyStart..<cur])
            cur = skipWhitespace(in: text, from: cur)
            guard cur < text.endIndex, text[cur] == "=" else { return nil }
            cur = skipWhitespace(in: text, from: text.index(after: cur))
            guard cur < text.endIndex else { return nil }
            let valText: String
            let afterVal: String.Index
            if text[cur] == "{" {
                guard let end = balancedJSONObjectEnd(in: text, from: cur) else { return nil }
                valText = String(text[cur..<end]); afterVal = end
            } else if text[cur] == "[" {
                guard let end = balancedJSONArrayEnd(in: text, from: cur) else { return nil }
                valText = String(text[cur..<end]); afterVal = end
            } else if text[cur] == "\"" {
                guard let end = balancedJSONStringEnd(in: text, from: cur) else { return nil }
                valText = String(text[cur..<end]); afterVal = end
            } else {
                var end = cur
                while end < text.endIndex, text[end] != "," && text[end] != ")" { end = text.index(after: end) }
                let rawToken = text[cur..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                switch rawToken {
                case "True": valText = "true"
                case "False": valText = "false"
                case "None": valText = "null"
                default: valText = rawToken
                }
                afterVal = end
            }
            guard !valText.isEmpty,
                  let data = valText.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed),
                  let jsonVal = JSONValue(any: obj) else { return nil }
            out[key] = jsonVal
            cur = skipWhitespace(in: text, from: afterVal)
            guard cur < text.endIndex else { return nil }
            if text[cur] == ")" { return (out, text.index(after: cur)) }
            guard text[cur] == "," else { return nil }
            cur = text.index(after: cur)
        }
        return nil
    }

    private static func balancedJSONStringEnd(in text: String, from start: String.Index) -> String.Index? {
        guard start < text.endIndex, text[start] == "\"" else { return nil }
        var i = text.index(after: start), escaped = false
        while i < text.endIndex {
            let ch = text[i]
            if escaped { escaped = false }
            else if ch == "\\" { escaped = true }
            else if ch == "\"" { return text.index(after: i) }
            i = text.index(after: i)
        }
        return nil
    }

    /// Parses sequential `<tool name="..."><param key|name="...">val</param></tool>` blocks inside `<tool_call>`.
    static func scanToolTagCalls(
        in text: String, from start: String.Index, allowed: [String: ToolDefinition],
        allowRepair: Bool, idGenerator: () -> String
    ) -> ([ToolCall], String.Index)? {
        var cur = start
        var out: [ToolCall] = []
        while cur < text.endIndex {
            var pos = skipWhitespace(in: text, from: cur)
            while pos < text.endIndex, text[pos] == "*" || text[pos] == "_" { pos = text.index(after: pos) }
            guard text[pos...].hasPrefix("<tool ") else { break }
            let attrStart = text.index(pos, offsetBy: 6)
            guard let openEnd = text[attrStart...].firstIndex(of: ">") else { break }
            guard let name = xmlAttrValue(in: text[attrStart..<openEnd], keys: ["name"]),
                  let tool = allowed[name] else { break }
            var body = text.index(after: openEnd)
            var params: [(name: String, value: Substring)] = []
            var closed = false
            while body < text.endIndex {
                body = skipWhitespace(in: text, from: body)
                if text[body...].hasPrefix("</tool>") {
                    body = text.index(body, offsetBy: 7)
                    closed = true
                    break
                }
                guard text[body...].hasPrefix("<param ") else { break }
                let pAttrStart = text.index(body, offsetBy: 7)
                guard let pOpenEnd = text[pAttrStart...].firstIndex(of: ">"),
                      let key = xmlAttrValue(in: text[pAttrStart..<pOpenEnd], keys: ["key", "name"]) else { break }
                let valStart = text.index(after: pOpenEnd)
                var cur = valStart
                var pDepth = 1
                var pEnd: String.Index?
                var nextBody: String.Index?
                while cur < text.endIndex {
                    if text[cur...].hasPrefix("<param ") || text[cur...].hasPrefix("<param>") {
                        pDepth += 1
                        cur = text.index(cur, offsetBy: 7)
                    } else if text[cur...].hasPrefix("</param>") {
                        pDepth -= 1
                        if pDepth == 0 {
                            pEnd = cur
                            nextBody = text.index(cur, offsetBy: 8)
                            break
                        }
                        cur = text.index(cur, offsetBy: 8)
                    } else {
                        cur = text.index(after: cur)
                    }
                }
                guard let valEnd = pEnd, let afterParam = nextBody else { break }
                params.append((name: key, value: text[valStart..<valEnd]))
                body = afterParam
            }
            guard closed else { break }
            out.append(ToolCall(id: idGenerator(), name: name, arguments: coerceXMLArguments(params, tool: tool).jsonString()))
            cur = body
        }
        guard !out.isEmpty else { return nil }
        let afterClose = consumeOptionalClosingTags(in: text, from: cur, allowTruncatedClose: allowRepair)
        return (out, afterClose)
    }

    private static func xmlAttrValue(in attrs: Substring, keys: [String]) -> String? {
        for key in keys {
            if let r = attrs.range(of: "\(key)=\"") {
                let s = r.upperBound
                if let e = attrs[s...].firstIndex(of: "\"") { return String(attrs[s..<e]) }
            }
            if let r = attrs.range(of: "\(key)='") {
                let s = r.upperBound
                if let e = attrs[s...].firstIndex(of: "'") { return String(attrs[s..<e]) }
            }
        }
        return nil
    }

    static func parseJSONCalls(
        _ jsonText: String, allowed: [String: ToolDefinition], requireArgumentsKey: Bool, idGenerator: () -> String
    ) -> [ToolCall] {
        guard let data = jsonText.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) else { return [] }
        if let list = parsed as? [[String: Any]] {
            let calls = list.compactMap {
                parseJSONCallDict($0, allowed: allowed, requireArgumentsKey: false, idGenerator: idGenerator)
            }
            return (!list.isEmpty && calls.count == list.count) ? calls : []
        }
        guard let raw = parsed as? [String: Any] else { return [] }
        if let list = raw["tool_calls"] as? [[String: Any]] {
            let calls = list.compactMap {
                parseJSONCallDict($0, allowed: allowed, requireArgumentsKey: false, idGenerator: idGenerator)
            }
            return (!list.isEmpty && calls.count == list.count) ? calls : []
        }
        return parseJSONCallDict(
            raw, allowed: allowed, requireArgumentsKey: requireArgumentsKey, idGenerator: idGenerator
        ).map { [$0] } ?? []
    }

    private static func parseJSONCallDict(
        _ raw: [String: Any], allowed: [String: ToolDefinition], requireArgumentsKey: Bool, idGenerator: () -> String
    ) -> ToolCall? {
        guard let name = (raw["name"] as? String) ?? (raw["function_name"] as? String)
                  ?? (raw["function"] as? String) ?? (raw["tool"] as? String) ?? (raw["tool_name"] as? String),
              let tool = allowed[name] else { return nil }
        let rawArgs = raw["arguments"] ?? raw["parameters"] ?? raw["params"]
        if requireArgumentsKey && rawArgs == nil { return nil }
        if rawArgs == nil {
            let metaKeys: Set<String> = ["name", "tool", "tool_name", "function", "function_name", "type", "id"]
            if raw.keys.contains(where: { !metaKeys.contains($0) }) { return nil }
        }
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
