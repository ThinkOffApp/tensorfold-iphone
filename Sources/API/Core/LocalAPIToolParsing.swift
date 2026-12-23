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
            if !calls.isEmpty, (slice.hasPrefix("<tool_result>") || slice.hasPrefix("<tool_result ")) {
                break
            }

            if let openLen = toolCallOpenLength(in: slice) {
                var afterOpen = skipWhitespace(in: reply, from: reply.index(index, offsetBy: openLen))
                // Qwen4 occasionally doubles the opening tag as "<tool_call>tool_call>" or "<tool_call><tool_call>".
                while afterOpen < reply.endIndex, let dupLen = toolCallOpenLength(in: reply[afterOpen...]) {
                    afterOpen = skipWhitespace(in: reply, from: reply.index(afterOpen, offsetBy: dupLen))
                }
                let isXMLCandidate: Bool = {
                    guard afterOpen < reply.endIndex else { return false }
                    let firstLine = reply[afterOpen...].prefix(while: { $0 != "\n" })
                    if reply[afterOpen...].hasPrefix("<function=") {
                        return !firstLine.contains("(") || firstLine.contains("()>")
                    }
                    if reply[afterOpen...].hasPrefix("function=") && !firstLine.contains("(") { return true }
                    if reply[afterOpen] == ">" { return true }
                    if reply[afterOpen] == "<" && !reply[afterOpen...].hasPrefix("</") { return true }
                    let trimmedLine = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    let bareName = trimmedLine.hasSuffix(">") ? String(trimmedLine.dropLast()).trimmingCharacters(in: .whitespaces) : trimmedLine
                    return !bareName.isEmpty && !bareName.hasPrefix("{") && !bareName.contains("(") && allowed[bareName] != nil
                }()
                if isXMLCandidate {
                    if let payload = scanQwenXML(
                        in: reply, from: afterOpen, allowMissingFunctionClose: allowRepair, allowBareTag: true
                    ), let tool = allowed[payload.name] {
                        let args = payload.jsonObject.map { coerceObject($0, tool: tool) }
                            ?? coerceXMLArguments(payload.parameters, tool: tool)
                        calls.append(ToolCall(id: idGenerator(), name: payload.name, arguments: args.jsonString()))
                        let next = consumeOptionalClosingTags(in: reply, from: payload.end, allowTruncatedClose: allowRepair)
                        prevChar = next > index ? reply[reply.index(before: next)] : prevChar
                        index = next
                        continue
                    }
                    let fallbackEnd = ["</tool_calls>", "</tool_call>", "</tool>"]
                        .compactMap { reply.range(of: $0, range: afterOpen..<reply.endIndex)?.upperBound }
                        .min() ?? reply.endIndex
                    if fallbackEnd == reply.endIndex && !calls.isEmpty { break }
                    prose.append(contentsOf: reply[index..<fallbackEnd])
                    prevChar = reply[reply.index(before: fallbackEnd)]
                    index = fallbackEnd
                    continue
                }
                if afterOpen < reply.endIndex, reply[afterOpen] == "{" {
                    if let jsonEnd = balancedJSONObjectEnd(in: reply, from: afterOpen) {
                        let jsonSlice = String(reply[afterOpen..<jsonEnd])
                        let next = consumeOptionalClosingTags(in: reply, from: jsonEnd, allowTruncatedClose: allowRepair)
                        let jsonCalls = parseJSONCalls(jsonSlice, allowed: allowed, requireArgumentsKey: false, idGenerator: idGenerator)
                        if !jsonCalls.isEmpty {
                            calls.append(contentsOf: jsonCalls)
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
                if let (parsedCalls, next) = scanFunctionCallList(
                    in: reply, from: afterOpen, allowed: allowed, allowRepair: allowRepair, idGenerator: idGenerator
                ) {
                    calls.append(contentsOf: parsedCalls)
                    prevChar = next > index ? reply[reply.index(before: next)] : prevChar
                    index = next
                    continue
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
                    let args = payload.jsonObject.map { coerceObject($0, tool: tool) }
                        ?? coerceXMLArguments(payload.parameters, tool: tool)
                    calls.append(ToolCall(id: idGenerator(), name: payload.name, arguments: args.jsonString()))
                    let next = consumeOptionalClosingTags(in: reply, from: payload.end, allowTruncatedClose: allowRepair)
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

        // 6. Whole-reply bare-backtick XML unwrap, bare JSON, or fenced JSON fallback.
        if calls.isEmpty {
            let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("```\n") {
                var inner = String(trimmed.dropFirst(4))
                let hadClose = inner.hasSuffix("```")
                if hadClose { inner = String(inner.dropLast(3)) }
                let innerTrim = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                if (hadClose || allowRepair) && (innerTrim.hasPrefix("<tool_call>")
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
        in text: String, from start: String.Index, allowMissingFunctionClose: Bool, allowBareTag: Bool = false
    ) -> XMLPayload? {
        let functionOpen = "<function=", functionClose = "</function>"
        let parameterOpen = "<parameter=", parameterClose = "</parameter>"
        let implicitParameterClose = "\n" + parameterOpen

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
        let selfCloseTag = "</\(funcName)>"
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
            if allowBareTag && text[index...].hasPrefix(selfCloseTag) {
                return XMLPayload(name: funcName, parameters: parameters, end: text.index(index, offsetBy: selfCloseTag.count))
            }
            if text[index...].hasPrefix("</tool_calls>") || text[index...].hasPrefix("</tool_call>") || text[index...].hasPrefix("</tool>") {
                return XMLPayload(name: funcName, parameters: parameters, end: index)
            }
            if allowMissingFunctionClose {
                let rem = text[index...]
                if functionClose.hasPrefix(rem) || "</tool_calls>".hasPrefix(rem)
                    || "</tool_call>".hasPrefix(rem) || "</tool>".hasPrefix(rem) {
                    return XMLPayload(name: funcName, parameters: parameters, end: text.endIndex)
                }
            }
            if parameters.isEmpty, index < text.endIndex, text[index] == "{" {
                guard let jsonEnd = balancedJSONObjectEnd(in: text, from: index),
                      let data = String(text[index..<jsonEnd]).data(using: .utf8),
                      let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      case .object(let dict)? = JSONValue(any: raw) else {
                    return nil
                }
                let afterWS = skipWhitespace(in: text, from: jsonEnd)
                if afterWS < text.endIndex, text[afterWS...].hasPrefix(functionClose) {
                    return XMLPayload(name: funcName, parameters: [], jsonObject: dict,
                                      end: text.index(afterWS, offsetBy: functionClose.count))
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
                let endIdx = (!rem.isEmpty && functionClose.hasPrefix(rem)) ? text.endIndex : afterWS
                return XMLPayload(name: funcName, parameters: [], jsonObject: dict, end: endIdx)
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
            let fallbackRange = [functionClose, "</tool_calls>", "</tool_call>", "</tool>"]
                .compactMap { text.range(of: $0, range: valueStart..<text.endIndex) }
                .min { $0.lowerBound < $1.lowerBound }
            let valueEnd = fallbackRange?.lowerBound ?? text.endIndex
            parameters.append((name: paramName, value: text[valueStart..<valueEnd]))
            index = valueEnd
        }
    }

    // MARK: - Small String Helpers

    private static func toolCallOpenLength(in slice: Substring) -> Int? {
        if slice.hasPrefix("<tool_calls>") { return 12 }
        if slice.hasPrefix("tool_calls>") { return 11 }
        if slice.hasPrefix("<tool_call>") { return 11 }
        if slice.hasPrefix("tool_call>") { return 10 }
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
            else if text[i...].hasPrefix("</tool>") { cur = text.index(i, offsetBy: 7) }
            else if allowTruncatedClose {
                let rem = text[i...]
                if !rem.isEmpty && ("</tool_calls>".hasPrefix(rem) || "</tool_call>".hasPrefix(rem)
                    || "</function>".hasPrefix(rem) || "</tool>".hasPrefix(rem)) {
                    cur = text.endIndex
                }
                break
            } else { break }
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
