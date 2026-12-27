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
    ///
    /// `precedingCharacter` is the character before `reply` when `reply` is the rest of a longer text (nil at its start):
    /// backticks open a fence only at the start of a line.
    public static func parseToolCalls(
        from reply: String,
        tools: [ToolDefinition],
        toolChoice: ToolChoice = .auto,
        allowRepair: Bool = true,
        allowWholeReplyFallback: Bool = true,
        precedingCharacter: Character? = nil,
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
        var justClosedToolCall = false
        var index = reply.startIndex
        var prevChar = precedingCharacter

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

            // 2. Markdown fenced code blocks (including indented, quoted, and list-prefixed fences).
            let atLineStart = (prevChar == nil || prevChar == "\n")
            if atLineStart, let open = fenceOpen(in: reply, from: index) {
                let end = closingFenceEnd(in: reply, from: open.afterFence, char: open.char, minCount: open.count) ?? reply.endIndex
                prose.append(contentsOf: reply[index..<end])
                prevChar = end > index ? reply[reply.index(before: end)] : prevChar
                index = end
                continue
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

            // 4. Stop at hallucinated <tool_result> directly after a closed tool call.
            if justClosedToolCall {
                let ws = skipWhitespace(in: reply, from: index)
                if reply[ws...].hasPrefix("<tool_result>") || reply[ws...].hasPrefix("<tool_result ") {
                    break
                }
            }

            if let openLen = toolCallOpenLength(in: slice, prevChar: prevChar) {
                var afterOpen = skipWhitespace(in: reply, from: reply.index(index, offsetBy: openLen))
                // Qwen4 occasionally doubles the opening tag as "<tool_call>tool_call>" or "<tool_call><tool_call>".
                while afterOpen < reply.endIndex,
                      let dupLen = toolCallOpenLength(
                        in: reply[afterOpen...],
                        prevChar: afterOpen > reply.startIndex ? reply[reply.index(before: afterOpen)] : nil
                      ) {
                    afterOpen = skipWhitespace(in: reply, from: reply.index(afterOpen, offsetBy: dupLen))
                }
                let isXMLCandidate: Bool = {
                    guard afterOpen < reply.endIndex else { return false }
                    if reply[afterOpen...].hasPrefix("<function=") {
                        let nameStart = reply.index(afterOpen, offsetBy: 10)
                        let headerEnd = reply[nameStart...].firstIndex(where: { $0 == ">" || $0 == "\n" }) ?? reply.endIndex
                        let header = reply[nameStart..<headerEnd]
                        return !header.contains("(") || header.hasSuffix("()")
                    }
                    let firstLine = reply[afterOpen...].prefix(while: { $0 != "\n" })
                    if reply[afterOpen...].hasPrefix("function=") && !firstLine.contains("(") { return true }
                    if reply[afterOpen] == ">" { return true }
                    if reply[afterOpen] == "<" && !reply[afterOpen...].hasPrefix("</")
                        && !reply[afterOpen...].hasPrefix("<tool ") {
                        let headerEnd = reply[afterOpen...].firstIndex(where: { $0 == ">" || $0 == "\n" }) ?? reply.endIndex
                        return !reply[afterOpen..<headerEnd].contains("(")
                    }
                    let trimmedLine = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    let bareName = trimmedLine.hasSuffix(">")
                        ? String(trimmedLine.dropLast()).trimmingCharacters(in: .whitespaces) : trimmedLine
                    return !bareName.isEmpty && !bareName.hasPrefix("{") && !bareName.hasPrefix("[")
                        && !bareName.contains("(") && allowed[bareName] != nil
                }()
                if isXMLCandidate {
                    if let payload = scanQwenXML(
                        in: reply, from: afterOpen, allowMissingFunctionClose: allowRepair, allowBareTag: true, allowed: allowed
                    ), let tool = allowed[payload.name] {
                        let args = payload.jsonObject.map { coerceObject($0, tool: tool) }
                            ?? coerceXMLArguments(payload.parameters, tool: tool)
                        calls.append(ToolCall(id: idGenerator(), name: payload.name, arguments: args.jsonString()))
                        let next = consumeOptionalClosingTags(in: reply, from: payload.end, allowTruncatedClose: allowRepair)
                        justClosedToolCall = true
                        prevChar = next > index ? reply[reply.index(before: next)] : prevChar
                        index = next
                        continue
                    }
                } else if afterOpen < reply.endIndex, reply[afterOpen] == "{" || reply[afterOpen] == "[" {
                    let jsonEnd = reply[afterOpen] == "{"
                        ? balancedJSONObjectEnd(in: reply, from: afterOpen)
                        : balancedJSONArrayEnd(in: reply, from: afterOpen)
                    if let jsonEnd {
                        let ws = skipWhitespace(in: reply, from: jsonEnd)
                        let hasClose = reply[ws...].hasPrefix("</tool_calls>")
                            || reply[ws...].hasPrefix("</tool_call>") || reply[ws...].hasPrefix("</tool>")
                        if allowRepair || hasClose {
                            let jsonSlice = String(reply[afterOpen..<jsonEnd])
                            let next = consumeOptionalClosingTags(in: reply, from: jsonEnd, allowTruncatedClose: allowRepair)
                            let jsonCalls = parseJSONCalls(
                                jsonSlice, allowed: allowed, requireArgumentsKey: false, idGenerator: idGenerator
                            )
                            if !jsonCalls.isEmpty {
                                calls.append(contentsOf: jsonCalls)
                                justClosedToolCall = true
                                prevChar = next > index ? reply[reply.index(before: next)] : prevChar
                                index = next
                                continue
                            }
                        }
                    }
                } else if afterOpen < reply.endIndex,
                          (reply[afterOpen] == "*" || reply[afterOpen] == "_" || reply[afterOpen...].hasPrefix("<tool ")),
                          let (tagCalls, next) = scanToolTagCalls(
                            in: reply, from: afterOpen, allowed: allowed, allowRepair: allowRepair, idGenerator: idGenerator
                          ) {
                    calls.append(contentsOf: tagCalls)
                    justClosedToolCall = true
                    prevChar = next > index ? reply[reply.index(before: next)] : prevChar
                    index = next
                    continue
                } else if let (parsedCalls, next) = scanFunctionCallList(
                    in: reply, from: afterOpen, allowed: allowed, allowRepair: allowRepair, idGenerator: idGenerator
                ) {
                    calls.append(contentsOf: parsedCalls)
                    justClosedToolCall = true
                    prevChar = next > index ? reply[reply.index(before: next)] : prevChar
                    index = next
                    continue
                }
                // Rejected or cut <tool_call> block: treat plain prose mentions as text, and skip a
                // rejected call to its matching </tool_call> (counting nesting depth) so nested examples
                // inside a broken or cut call are never executed.
                let openEnd = reply.index(index, offsetBy: openLen)
                let looksLikeCallBody: Bool = {
                    if isXMLCandidate { return true }
                    guard afterOpen < reply.endIndex else { return false }
                    let ch = reply[afterOpen]
                    if ch == "{" || ch == "[" || ch == "*" || ch == "_" || ch == "/" || ch == "<" { return true }
                    let rem = reply[afterOpen...]
                    if rem.hasPrefix("<tool ") || rem.hasPrefix("<function=")
                        || rem.hasPrefix("function=") || rem.hasPrefix("functions.") {
                        return true
                    }
                    let nameEnd = rem.firstIndex(where: { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "-" && $0 != "." }) ?? reply.endIndex
                    let candidateName = String(reply[afterOpen..<nameEnd])
                    if !candidateName.isEmpty, tools.contains(where: { $0.name == candidateName }) {
                        let afterName = skipWhitespace(in: reply, from: nameEnd)
                        if afterName < reply.endIndex && (reply[afterName] == "(" || reply[afterName] == "{") {
                            return true
                        }
                    }
                    return false
                }()
                if !looksLikeCallBody {
                    justClosedToolCall = false
                    prose.append(contentsOf: reply[index..<openEnd])
                    prevChar = reply[reply.index(before: openEnd)]
                    index = openEnd
                    continue
                }
                if allowRepair, let fallbackEnd = matchingToolCallCloseEnd(in: reply, from: afterOpen) {
                    justClosedToolCall = false
                    prose.append(contentsOf: reply[index..<fallbackEnd])
                    prevChar = reply[reply.index(before: fallbackEnd)]
                    index = fallbackEnd
                    continue
                }
                if !calls.isEmpty { break }
                prose.append(contentsOf: reply[index..<reply.endIndex])
                break
            }

            // 5. Bare <function=NAME>...</function> (if engine stripped <tool_call>).
            if slice.hasPrefix("<function=") {
                if let payload = scanQwenXML(in: reply, from: index, allowMissingFunctionClose: allowRepair, allowed: allowed),
                   let tool = allowed[payload.name] {
                    let args = payload.jsonObject.map { coerceObject($0, tool: tool) }
                        ?? coerceXMLArguments(payload.parameters, tool: tool)
                    calls.append(ToolCall(id: idGenerator(), name: payload.name, arguments: args.jsonString()))
                    let next = consumeOptionalClosingTags(in: reply, from: payload.end, allowTruncatedClose: allowRepair)
                    justClosedToolCall = true
                    prevChar = next > index ? reply[reply.index(before: next)] : prevChar
                    index = next
                    continue
                }
                let afterOpen = reply.index(index, offsetBy: 10)
                if allowRepair, let close = reply.range(of: "</function>", range: afterOpen..<reply.endIndex) {
                    let end = close.upperBound
                    justClosedToolCall = false
                    prose.append(contentsOf: reply[index..<end])
                    prevChar = reply[reply.index(before: end)]
                    index = end
                    continue
                }
                if !calls.isEmpty { break }
                prose.append(contentsOf: reply[index..<reply.endIndex])
                break
            }

            let ch = reply[index]
            if !ch.isWhitespace { justClosedToolCall = false }
            prose.append(ch)
            prevChar = ch
            index = reply.index(after: index)
        }

        // 6. Whole-reply bare-backtick XML unwrap, bare JSON, or fenced JSON fallback.
        if calls.isEmpty && allowWholeReplyFallback {
            let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("```\n") {
                let afterOpen = trimmed.index(trimmed.startIndex, offsetBy: 4)
                let closeEnd = closingFenceEnd(in: trimmed, from: afterOpen, char: "`", minCount: 3)
                let isWholeReply: Bool
                var innerTrim = ""
                if let closeEnd {
                    let trailing = trimmed[closeEnd...].trimmingCharacters(in: .whitespacesAndNewlines)
                    isWholeReply = trailing.isEmpty
                    if isWholeReply,
                       let closeStart = trimmed.range(of: "```", options: .backwards, range: afterOpen..<closeEnd)?.lowerBound {
                        innerTrim = trimmed[afterOpen..<closeStart].trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                } else {
                    isWholeReply = allowRepair
                    innerTrim = trimmed[afterOpen...].trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if isWholeReply && (innerTrim.hasPrefix("<tool_calls>") || innerTrim.hasPrefix("<tool_call>")
                    || innerTrim.hasPrefix("tool_call>") || innerTrim.hasPrefix("<function=")) {
                    let unwrapped = parseToolCalls(from: innerTrim, tools: tools, toolChoice: toolChoice,
                                                   allowRepair: allowRepair, idGenerator: idGenerator)
                    if !unwrapped.toolCalls.isEmpty { return unwrapped }
                }
            }
            if let fallback = parseFallbackJSONCalls(reply, allowed: allowed, idGenerator: idGenerator) {
                return fallback
            }
        }

        if calls.isEmpty {
            return ParsedReply(text: reply, toolCalls: [])
        }
        return ParsedReply(text: prose.trimmingCharacters(in: .whitespacesAndNewlines), toolCalls: calls)
    }

    // MARK: - Structural Qwen XML Scanner

    private static let reasoningTags: [(String, String)] = [("<thinking>", "</thinking>"), ("<think>", "</think>")]
    private struct XMLPayload {
        let name: String
        let parameters: [(name: String, value: Substring)]
        let jsonObject: [String: JSONValue]?
        let end: String.Index

        init(name: String, parameters: [(name: String, value: Substring)], jsonObject: [String: JSONValue]? = nil, end: String.Index) {
            self.name = name
            self.parameters = parameters
            self.jsonObject = jsonObject
            self.end = end
        }
    }

    private static func scanQwenXML(
        in text: String, from start: String.Index, allowMissingFunctionClose: Bool,
        allowBareTag: Bool = false, allowed: [String: ToolDefinition] = [:]
    ) -> XMLPayload? {
        let functionOpen = "<function=", functionClose = "</function>", funcCloseAlt = "</func>"
        let parameterOpen = "<parameter=", parameterClose = "</parameter>"

        var index: String.Index
        var rawName: String
        if text[start...].hasPrefix(functionOpen) {
            index = text.index(start, offsetBy: functionOpen.count)
            guard let nameEnd = text[index...].firstIndex(of: ">") else { return nil }
            rawName = text[index..<nameEnd].trimmingCharacters(in: .whitespacesAndNewlines)
            index = text.index(after: nameEnd)
        } else if allowBareTag && text[start...].hasPrefix("function=") {
            index = text.index(start, offsetBy: 9)
            let nameEnd = text[index...].firstIndex(where: { $0 == ">" || $0 == "\n" }) ?? text.endIndex
            rawName = text[index..<nameEnd].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawName.contains("(") else { return nil }
            index = (nameEnd < text.endIndex && text[nameEnd] == ">") ? text.index(after: nameEnd) : nameEnd
        } else if allowBareTag && start < text.endIndex && (text[start] == "<" || text[start] == ">") && !text[start...].hasPrefix("</") {
            index = text.index(after: start)
            guard let nameEnd = text[index...].firstIndex(of: ">") else { return nil }
            rawName = text[index..<nameEnd].trimmingCharacters(in: .whitespacesAndNewlines)
            index = text.index(after: nameEnd)
        } else if allowBareTag && start < text.endIndex {
            let nameEnd = text[start...].firstIndex(where: { $0 == ">" || $0 == "\n" }) ?? text.endIndex
            rawName = text[start..<nameEnd].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawName.isEmpty, !rawName.contains("("), !rawName.contains("{"),
                  !rawName.contains(where: \.isWhitespace) else { return nil }
            index = (nameEnd < text.endIndex && text[nameEnd] == ">") ? text.index(after: nameEnd) : nameEnd
        } else {
            return nil
        }
        let selfClosing = rawName.hasSuffix("/")
        if selfClosing { rawName = String(rawName.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) }
        if rawName.hasSuffix("()") { rawName = String(rawName.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines) }
        if (rawName.hasPrefix("\"") && rawName.hasSuffix("\"")) || (rawName.hasPrefix("'") && rawName.hasSuffix("'")),
           rawName.count >= 2 { rawName = String(rawName.dropFirst().dropLast()) }
        guard !rawName.isEmpty, !rawName.contains(where: \.isWhitespace) else { return nil }
        let funcName = rawName
        let allowedParamNames: Set<String>? = {
            guard let props = allowed[funcName]?.parameters?["properties"],
                  case .object(let map) = props, !map.isEmpty else { return nil }
            return Set(map.keys.map { $0.lowercased() })
        }()
        let selfCloseTag = "</\(funcName)>"
        if selfClosing { return XMLPayload(name: funcName, parameters: [], end: index) }

        var parameters: [(name: String, value: Substring)] = []
        var sawInlineSpaceParam = false

        while true {
            index = skipWhitespace(in: text, from: index)
            guard index < text.endIndex else {
                return allowMissingFunctionClose ? XMLPayload(name: funcName, parameters: parameters, end: index) : nil
            }
            // Skip stray duplicate </parameter> tags emitted before </function>.
            if text[index...].hasPrefix(parameterClose) {
                index = text.index(index, offsetBy: parameterClose.count)
                continue
            }
            if text[index...].hasPrefix(functionClose) || text[index...].hasPrefix(funcCloseAlt) {
                let len = text[index...].hasPrefix(functionClose) ? functionClose.count : funcCloseAlt.count
                return XMLPayload(name: funcName, parameters: parameters, end: text.index(index, offsetBy: len))
            }
            if allowBareTag && text[index...].hasPrefix(selfCloseTag) {
                return XMLPayload(name: funcName, parameters: parameters, end: text.index(index, offsetBy: selfCloseTag.count))
            }
            if text[index...].hasPrefix("</tool_calls>") || text[index...].hasPrefix("</tool_call>") || text[index...].hasPrefix("</tool>") {
                return XMLPayload(name: funcName, parameters: parameters, end: index)
            }
            if allowMissingFunctionClose {
                let rem = text[index...]
                if functionClose.hasPrefix(rem) || funcCloseAlt.hasPrefix(rem) || "</tool_calls>".hasPrefix(rem)
                    || "</tool_call>".hasPrefix(rem) || "</tool>".hasPrefix(rem) {
                    return XMLPayload(name: funcName, parameters: parameters, end: text.endIndex)
                }
            }
            if parameters.isEmpty, index < text.endIndex {
                var jsonStart: String.Index?
                var wrapperClose: String?
                if text[index] == "{" {
                    jsonStart = index
                } else if text[index...].hasPrefix("<{") {
                    jsonStart = text.index(after: index)
                    wrapperClose = ">"
                } else if text[index...].hasPrefix("<arg_list>") {
                    let after = skipWhitespace(in: text, from: text.index(index, offsetBy: 10))
                    if after < text.endIndex, text[after] == "{" {
                        jsonStart = after
                        wrapperClose = "</arg_list>"
                    }
                }
                if let jStart = jsonStart {
                    guard let jsonEnd = balancedJSONObjectEnd(in: text, from: jStart),
                          let data = String(text[jStart..<jsonEnd]).data(using: .utf8),
                          let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                          case .object(let dict)? = JSONValue(any: raw) else {
                        return nil
                    }
                    var afterWS = skipWhitespace(in: text, from: jsonEnd)
                    if let wc = wrapperClose, text[afterWS...].hasPrefix(wc) {
                        afterWS = skipWhitespace(in: text, from: text.index(afterWS, offsetBy: wc.count))
                    }
                    if afterWS < text.endIndex, text[afterWS...].hasPrefix(functionClose) || text[afterWS...].hasPrefix(funcCloseAlt) {
                        let len = text[afterWS...].hasPrefix(functionClose) ? functionClose.count : funcCloseAlt.count
                        return XMLPayload(name: funcName, parameters: [], jsonObject: dict,
                                          end: text.index(afterWS, offsetBy: len))
                    }
                    let hasCloseTag = afterWS < text.endIndex && (
                        text[afterWS...].hasPrefix("</tool_calls>")
                            || text[afterWS...].hasPrefix("</tool_call>")
                            || text[afterWS...].hasPrefix("</tool>")
                    )
                    if hasCloseTag {
                        return XMLPayload(name: funcName, parameters: [], jsonObject: dict, end: afterWS)
                    }
                    guard allowMissingFunctionClose else { return nil }
                    let rem = text[afterWS...]
                    let endIdx = (!rem.isEmpty && (functionClose.hasPrefix(rem) || funcCloseAlt.hasPrefix(rem))) ? text.endIndex : afterWS
                    return XMLPayload(name: funcName, parameters: [], jsonObject: dict, end: endIdx)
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

            // Depth-tracking scan so nested <tool_call>/<function=...>/<parameter=...> stay verbatim inside values.
            var cur = valueStart
            var paramDepth = 1
            var funcDepth = 0
            var toolDepth = 0
            var closedParam = false
            var skippedUnpairedParamClose = false
            var inlineOpens = 0
            while cur < text.endIndex {
                let rem = text[cur...]
                if rem.hasPrefix("<tool_calls>") || rem.hasPrefix("<tool_call>") {
                    toolDepth += 1
                    cur = text.index(cur, offsetBy: rem.hasPrefix("<tool_calls>") ? 12 : 11)
                } else if rem.hasPrefix(functionOpen) {
                    funcDepth += 1
                    cur = text.index(cur, offsetBy: functionOpen.count)
                } else if rem.hasPrefix(functionClose) || rem.hasPrefix(funcCloseAlt) {
                    let closeLen = rem.hasPrefix(functionClose) ? functionClose.count : funcCloseAlt.count
                    if funcDepth > 0 {
                        funcDepth -= 1
                        cur = text.index(cur, offsetBy: closeLen)
                    } else if toolDepth == 0 && paramDepth == 1 {
                        let after = skipWhitespace(in: text, from: text.index(cur, offsetBy: closeLen))
                        let tail = text[after...]
                        let hasParamCloseAhead = firstTagDistance(in: text, from: after, target: parameterClose,
                                                                  stops: [functionOpen, "<tool_call>", "<tool_calls>"]) != nil
                        let endsCall = !hasParamCloseAhead && (
                            (allowMissingFunctionClose && after == text.endIndex)
                            || tail.hasPrefix("</tool_calls>") || tail.hasPrefix("</tool_call>")
                            || tail.hasPrefix("</tool>") || tail.hasPrefix("<tool_calls>")
                            || tail.hasPrefix("<tool_call>") || tail.hasPrefix("<function=")
                        )
                        if endsCall {
                            if skippedUnpairedParamClose { return nil }
                            parameters.append((name: paramName, value: text[valueStart..<cur]))
                            index = cur
                            closedParam = true
                            break
                        }
                        cur = text.index(cur, offsetBy: closeLen)
                    } else {
                        cur = text.index(cur, offsetBy: closeLen)
                    }
                } else if rem.hasPrefix(parameterOpen) {
                    let afterPOpen = text.index(cur, offsetBy: parameterOpen.count)
                    let nextName: String? = text[afterPOpen...].firstIndex(of: ">").map {
                        text[afterPOpen..<$0].trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    let isRealTag = nextName.map { !$0.isEmpty && !$0.contains(where: \.isWhitespace) } ?? false
                    let precededByNewline = cur > valueStart && text[text.index(before: cur)] == "\n"
                    let precededByWhitespace = cur > valueStart && text[text.index(before: cur)].isWhitespace
                    let matchesSchema = isRealTag && (nextName.map { name in
                        allowedParamNames == nil || allowedParamNames!.contains(name.lowercased())
                    } ?? false)
                    let isSpaceSeparatedSibling: Bool = {
                        guard !precededByNewline, precededByWhitespace, allowedParamNames != nil,
                              funcDepth == 0, toolDepth == 0, paramDepth == 1, matchesSchema else { return false }
                        let stops = [parameterOpen, functionClose, funcCloseAlt, "</tool_calls>", "</tool_call>", "</tool>"]
                        return firstTagDistance(in: text, from: afterPOpen, target: parameterClose, stops: stops) == nil
                    }()
                    if funcDepth == 0 && toolDepth == 0 && paramDepth == 1 && matchesSchema && (precededByNewline || isSpaceSeparatedSibling) {
                        if skippedUnpairedParamClose { return nil }
                        var val = text[valueStart..<cur]
                        if isSpaceSeparatedSibling {
                            sawInlineSpaceParam = true
                            while let first = val.first, first == " " || first == "\t" { val = val.dropFirst() }
                            while let last = val.last, last == " " || last == "\t" { val = val.dropLast() }
                        }
                        parameters.append((name: paramName, value: val))
                        index = cur
                        closedParam = true
                        break
                    }
                    if isRealTag {
                        let tagEnd = text[afterPOpen...].firstIndex(of: ">")!
                        let next = text.index(after: tagEnd)
                        let ownLine = precededByNewline && next < text.endIndex && text[next] == "\n"
                        // Paired only if, after the first close ahead, this value still has its own close.
                        let paired = ownLine && !matchesSchema && text.range(of: parameterClose, range: next..<text.endIndex).map { close in
                            firstTagDistance(in: text, from: close.upperBound, target: parameterClose,
                                             stops: [functionOpen, "<tool_call>", "<tool_calls>"]
                                                + (allowedParamNames ?? []).map { "\(parameterOpen)\($0)>" }) != nil
                        } ?? false
                        if funcDepth > 0 || toolDepth > 0 || paired { paramDepth += 1 } else { inlineOpens += 1 }
                    }
                    cur = afterPOpen
                } else if rem.hasPrefix(parameterClose) {
                    let closeEnd = text.index(cur, offsetBy: parameterClose.count)
                    if paramDepth > 1 {
                        paramDepth -= 1
                        cur = closeEnd
                    } else {
                        let afterClose = skipWhitespace(in: text, from: closeEnd)
                        if inlineOpens > 0, text[afterClose...].hasPrefix(parameterClose) { inlineOpens -= 1; cur = closeEnd; continue }
                        if afterClose == text.endIndex || text[afterClose] == "<" {
                            parameters.append((name: paramName, value: text[valueStart..<cur]))
                            index = closeEnd
                            closedParam = true
                            break
                        }
                        if inlineOpens > 0 { inlineOpens -= 1 } else { skippedUnpairedParamClose = true }
                        cur = closeEnd
                    }
                } else if rem.hasPrefix("</tool_calls>") || rem.hasPrefix("</tool_call>") || rem.hasPrefix("</tool>") {
                    let tagLen = rem.hasPrefix("</tool_calls>") ? 13 : (rem.hasPrefix("</tool_call>") ? 12 : 7)
                    if toolDepth > 0 && tagLen >= 12 {
                        toolDepth -= 1
                        cur = text.index(cur, offsetBy: tagLen)
                    } else if funcDepth == 0 && toolDepth == 0 && paramDepth == 1 {
                        let after = skipWhitespace(in: text, from: text.index(cur, offsetBy: tagLen))
                        let tail = text[after...]
                        let hasParamCloseAhead = firstTagDistance(in: text, from: after, target: parameterClose,
                                                                  stops: [functionOpen, "<tool_call>", "<tool_calls>"]) != nil
                        let endsFrame = !hasParamCloseAhead && (
                            (allowMissingFunctionClose && after == text.endIndex)
                            || tail.hasPrefix("<tool_calls>") || tail.hasPrefix("<tool_call>")
                            || tail.hasPrefix("<tool_result>") || tail.hasPrefix("<tool_result ")
                        )
                        if endsFrame {
                            if skippedUnpairedParamClose { return nil }
                            parameters.append((name: paramName, value: text[valueStart..<cur]))
                            index = cur
                            closedParam = true
                            break
                        }
                        cur = text.index(cur, offsetBy: tagLen)
                    } else {
                        cur = text.index(cur, offsetBy: tagLen)
                    }
                } else {
                    cur = text.index(after: cur)
                }
            }
            if !closedParam {
                guard allowMissingFunctionClose && !skippedUnpairedParamClose else { return nil }
                var val = text[valueStart..<text.endIndex]
                let isInlineSpaced = sawInlineSpaceParam
                    || (!val.contains("\n") && (val.first == " " || val.first == "\t"))
                if isInlineSpaced {
                    while let first = val.first, first == " " || first == "\t" { val = val.dropFirst() }
                    while let last = val.last, last == " " || last == "\t" { val = val.dropLast() }
                }
                parameters.append((name: paramName, value: val))
                index = text.endIndex
            }
        }
    }

    // MARK: - Small String Helpers

    private static func toolCallOpenLength(in slice: Substring, prevChar: Character?) -> Int? {
        if slice.hasPrefix("<tool_calls>") { return 12 }
        if slice.hasPrefix("<tool_call>") { return 11 }
        let allowBare = prevChar == nil || prevChar!.isWhitespace || prevChar == ">"
        if allowBare {
            if slice.hasPrefix("tool_calls>") { return 11 }
            if slice.hasPrefix("tool_call>") { return 10 }
        }
        return nil
    }

    private static func matchingToolCallCloseEnd(in text: String, from start: String.Index) -> String.Index? {
        var depth = 1
        var cur = start
        while cur < text.endIndex {
            let rem = text[cur...]
            if rem.hasPrefix("<tool_calls>") {
                depth += 1
                cur = text.index(cur, offsetBy: 12)
            } else if rem.hasPrefix("<tool_call>") {
                depth += 1
                cur = text.index(cur, offsetBy: 11)
            } else if rem.hasPrefix("</tool_calls>") {
                depth -= 1
                let end = text.index(cur, offsetBy: 13)
                if depth == 0 { return end }
                cur = end
            } else if rem.hasPrefix("</tool_call>") {
                depth -= 1
                let end = text.index(cur, offsetBy: 12)
                if depth == 0 { return end }
                cur = end
            } else {
                cur = text.index(after: cur)
            }
        }
        return nil
    }

    static func skipWhitespace(in text: String, from start: String.Index) -> String.Index {
        var i = start
        while i < text.endIndex, text[i].isWhitespace { i = text.index(after: i) }
        return i
    }
    static func consumeOptionalClosingTags(in text: String, from start: String.Index, allowTruncatedClose: Bool = false) -> String.Index {
        var cur = start
        while true {
            let i = skipWhitespace(in: text, from: cur)
            if text[i...].hasPrefix("</tool_calls>") { cur = text.index(i, offsetBy: 13) }
            else if text[i...].hasPrefix("</tool_call>") { cur = text.index(i, offsetBy: 12) }
            else if text[i...].hasPrefix("</func>") || text[i...].hasPrefix("</tool>") { cur = text.index(i, offsetBy: 7) }
            else if allowTruncatedClose {
                let rem = text[i...]
                if !rem.isEmpty && ("</tool_calls>".hasPrefix(rem) || "</tool_call>".hasPrefix(rem)
                    || "</function>".hasPrefix(rem) || "</func>".hasPrefix(rem) || "</tool>".hasPrefix(rem)) {
                    cur = text.endIndex
                }
                break
            } else { break }
        }
        return cur
    }

    /// Strips leaked raw `<tool_call>` / `<tool_calls>` / `<function=` / `<invoke>` blocks outside
    /// reasoning tags, fenced code blocks, and inline code spans. Preserves plain prose mentions
    /// of `<tool_call>` when there is no closing tag or call-like body.
    public static func stripLeakedToolMarkup(_ text: String) -> String {
        guard text.contains("<tool_call") || text.contains("tool_call>")
                || text.contains("tool_calls>") || text.contains("<function=")
                || text.contains("<invoke>") else {
            return text
        }
        var out = ""
        var stripped = false
        var index = text.startIndex
        var prevChar: Character?

        while index < text.endIndex {
            let slice = text[index...]

            if let (openTag, closeTag) = reasoningTags.first(where: { slice.hasPrefix($0.0) }) {
                let afterOpen = text.index(index, offsetBy: openTag.count)
                if let closeRange = text.range(of: closeTag, range: afterOpen..<text.endIndex) {
                    out.append(contentsOf: text[index..<closeRange.upperBound])
                    prevChar = text[text.index(before: closeRange.upperBound)]
                    index = closeRange.upperBound
                    continue
                }
                out.append(contentsOf: slice)
                break
            }

            let atLineStart = (prevChar == nil || prevChar == "\n")
            if atLineStart, let open = fenceOpen(in: text, from: index) {
                let end = closingFenceEnd(in: text, from: open.afterFence, char: open.char, minCount: open.count) ?? text.endIndex
                out.append(contentsOf: text[index..<end])
                prevChar = end > index ? text[text.index(before: end)] : prevChar
                index = end
                continue
            }

            if slice.first == "`" {
                let count = runLength(in: text, from: index, matching: "`")
                let afterOpen = text.index(index, offsetBy: count)
                if let closeEnd = closingCodeSpanEnd(in: text, from: afterOpen, count: count) {
                    out.append(contentsOf: text[index..<closeEnd])
                    prevChar = text[text.index(before: closeEnd)]
                    index = closeEnd
                    continue
                }
            }

            if let openLen = toolCallOpenLength(in: slice, prevChar: prevChar) {
                let openEnd = text.index(index, offsetBy: openLen)
                let afterOpen = skipWhitespace(in: text, from: openEnd)
                if let closeEnd = matchingToolCallCloseEnd(in: text, from: afterOpen) {
                    stripped = true
                    prevChar = text[text.index(before: closeEnd)]
                    index = closeEnd
                    continue
                }
                let looksLikeCallBody: Bool = {
                    guard afterOpen < text.endIndex else { return true }
                    let ch = text[afterOpen]
                    if ch == "{" || ch == "[" || ch == "*" || ch == "_" || ch == "/" || ch == "<" { return true }
                    let rem = text[afterOpen...]
                    if rem.hasPrefix("<tool ") || rem.hasPrefix("<function=")
                        || rem.hasPrefix("function=") || rem.hasPrefix("functions.") {
                        return true
                    }
                    let nameEnd = rem.firstIndex(where: { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "-" && $0 != "." }) ?? text.endIndex
                    if nameEnd > afterOpen {
                        let afterName = skipWhitespace(in: text, from: nameEnd)
                        if afterName < text.endIndex && (text[afterName] == "(" || text[afterName] == "{") {
                            return true
                        }
                    }
                    return false
                }()
                if looksLikeCallBody {
                    stripped = true
                    break
                }
                out.append(contentsOf: text[index..<openEnd])
                prevChar = text[text.index(before: openEnd)]
                index = openEnd
                continue
            }

            if slice.hasPrefix("<invoke>") {
                let afterOpen = text.index(index, offsetBy: 8)
                if let closeRange = text.range(of: "</invoke>", range: afterOpen..<text.endIndex) {
                    stripped = true
                    prevChar = text[text.index(before: closeRange.upperBound)]
                    index = closeRange.upperBound
                    continue
                }
                let bodyStart = skipWhitespace(in: text, from: afterOpen)
                let looksLikeCall: Bool = {
                    guard bodyStart < text.endIndex else { return true }
                    let ch = text[bodyStart]
                    if ch == "<" || ch == "{" || ch == "[" { return true }
                    let rem = text[bodyStart...]
                    let nameEnd = rem.firstIndex(where: { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "-" && $0 != "." }) ?? text.endIndex
                    if nameEnd > bodyStart {
                        let afterName = skipWhitespace(in: text, from: nameEnd)
                        if afterName == text.endIndex || text[afterName] == "(" || text[afterName] == "{" || text[afterName] == "<" {
                            return true
                        }
                    }
                    return false
                }()
                if looksLikeCall {
                    stripped = true
                    break
                }
                out.append(contentsOf: text[index..<afterOpen])
                prevChar = text[text.index(before: afterOpen)]
                index = afterOpen
                continue
            }

            if slice.hasPrefix("<function=") {
                let afterOpen = text.index(index, offsetBy: 10)
                let rem = text[afterOpen...]
                let nameEnd = rem.firstIndex(where: { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "-" && $0 != "." }) ?? text.endIndex
                let hasName = nameEnd > afterOpen
                let afterName = hasName ? skipWhitespace(in: text, from: nameEnd) : afterOpen
                let looksLikeCall = hasName && afterName < text.endIndex
                    && (text[afterName] == ">" || text[afterName] == "(" || text[afterName] == "{")
                let closeEnd = ["</function>", "</func>"]
                    .compactMap { text.range(of: $0, range: afterOpen..<text.endIndex)?.upperBound }
                    .min()
                if let closeEnd, looksLikeCall {
                    stripped = true
                    prevChar = text[text.index(before: closeEnd)]
                    index = closeEnd
                    continue
                }
                if looksLikeCall {
                    stripped = true
                    break
                }
                out.append(contentsOf: text[index..<afterOpen])
                prevChar = text[text.index(before: afterOpen)]
                index = afterOpen
                continue
            }

            let ch = text[index]
            out.append(ch)
            prevChar = ch
            index = text.index(after: index)
        }
        return stripped ? out.trimmingCharacters(in: .whitespacesAndNewlines) : text
    }
    private static func runLength(in text: String, from start: String.Index, matching ch: Character) -> Int {
        var count = 0, i = start
        while i < text.endIndex, text[i] == ch { count += 1; i = text.index(after: i) }
        return count
    }
    private static func firstTagDistance(
        in text: String, from start: String.Index, target: String, stops: [String]
    ) -> String.Index? {
        guard let found = text.range(of: target, range: start..<text.endIndex)?.lowerBound else { return nil }
        for stop in stops {
            if let s = text.range(of: stop, range: start..<found)?.lowerBound, s < found { return nil }
        }
        return found
    }
    private static func closingFenceEnd(in text: String, from start: String.Index, char: Character, minCount: Int) -> String.Index? {
        var i = start, lineStart = false
        while i < text.endIndex {
            if lineStart, let open = fenceOpen(in: text, from: i), open.char == char, open.count >= minCount {
                var end = open.afterFence
                while end < text.endIndex, text[end] == " " || text[end] == "\t" { end = text.index(after: end) }
                if end == text.endIndex || text[end] == "\n" { return end < text.endIndex ? text.index(after: end) : end }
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
