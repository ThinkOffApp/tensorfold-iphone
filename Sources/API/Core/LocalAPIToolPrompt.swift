import Foundation

extension LocalAPICore {
    /// The engine is a chat session that keeps its own history, so a request is one turn on a fresh session:
    /// the system message and the earlier turns go in front of the last user message as a quoted transcript.
    public static func prompt(for messages: [Message]) -> String {
        guard let last = messages.last else { return "" }
        let system = messages
            .filter { $0.role == "system" || $0.role == "developer" }
            .map(\.content)
            .joined(separator: "\n")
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

    /// Renders a request with caller-supplied tool definitions and multi-turn tool messages.
    /// Returns `prompt(for:)` byte-identically when no tools are active and no tool history is present.
    public static func prompt(for messages: [Message], tools: [ToolDefinition], toolChoice: ToolChoice = .auto) -> String {
        guard let last = messages.last else { return "" }
        let effectiveTools: [ToolDefinition]
        switch toolChoice {
        case .none: effectiveTools = []
        case .function(let name): effectiveTools = tools.filter { $0.name == name }
        case .auto, .required: effectiveTools = tools
        }
        let hasToolHistory = messages.contains { $0.role == "tool" || !$0.toolCalls.isEmpty }
        if effectiveTools.isEmpty && !hasToolHistory {
            return prompt(for: messages)
        }

        let system = messages
            .filter { $0.role == "system" || $0.role == "developer" }
            .map(\.content)
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        var out = ""
        if !system.isEmpty {
            out += "Instructions for this conversation:\n\(system)\n\n"
        }
        if !effectiveTools.isEmpty {
            out += toolInstructions(tools: effectiveTools, toolChoice: toolChoice) + "\n\n"
        }

        if last.role == "tool" {
            let transcript = messages.filter { $0.role == "user" || $0.role == "assistant" || $0.role == "tool" }
            if !transcript.isEmpty {
                out += "The conversation so far:\n"
                for m in transcript { out += formatTranscriptMessage(m) }
            }
            out += "\nContinue based on the tool result(s) above."
            return out
        }

        let earlier = messages.dropLast().filter { $0.role == "user" || $0.role == "assistant" || $0.role == "tool" }
        if !earlier.isEmpty {
            out += "The conversation so far:\n"
            for m in earlier { out += formatTranscriptMessage(m) }
            out += "\nReply to the user's latest message:\n"
        } else if !effectiveTools.isEmpty {
            out += "User message:\n"
        }
        return out + last.content
    }

    /// Separates the static system + tool-schema prefix (cacheable across turns) from the dynamic turn body.
    public struct SplitPrompt: Equatable, Sendable {
        public let systemPrefix: String?
        public let userPrompt: String
        public init(systemPrefix: String?, userPrompt: String) {
            self.systemPrefix = systemPrefix
            self.userPrompt = userPrompt
        }
    }

    /// Splits a request into an optional static `systemPrefix` (system instructions + tool definitions) and
    /// dynamic `userPrompt` (conversation transcript + latest message). Never includes phone-local tools.
    public static func splitPrompt(
        for messages: [Message],
        tools: [ToolDefinition] = [],
        toolChoice: ToolChoice = .auto
    ) -> SplitPrompt {
        guard let last = messages.last else { return SplitPrompt(systemPrefix: nil, userPrompt: "") }
        let effectiveTools: [ToolDefinition]
        switch toolChoice {
        case .none: effectiveTools = []
        case .function(let name): effectiveTools = tools.filter { $0.name == name }
        case .auto, .required: effectiveTools = tools
        }
        let system = messages
            .filter { $0.role == "system" || $0.role == "developer" }
            .map(\.content)
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        var prefixParts: [String] = []
        if !system.isEmpty { prefixParts.append("Instructions for this conversation:\n\(system)") }
        if !effectiveTools.isEmpty { prefixParts.append(toolInstructions(tools: effectiveTools, toolChoice: toolChoice)) }
        let prefix = prefixParts.isEmpty ? nil : prefixParts.joined(separator: "\n\n")

        let hasToolHistory = messages.contains { $0.role == "tool" || !$0.toolCalls.isEmpty }
        if last.role == "tool" {
            let transcript = messages.filter { $0.role == "user" || $0.role == "assistant" || $0.role == "tool" }
            var body = ""
            if !transcript.isEmpty {
                body += "The conversation so far:\n"
                for m in transcript { body += formatTranscriptMessage(m) }
                body += "\n"
            }
            body += "Continue based on the tool result(s) above."
            return SplitPrompt(systemPrefix: prefix, userPrompt: body)
        }

        let earlier = messages.dropLast().filter {
            hasToolHistory
                ? ($0.role == "user" || $0.role == "assistant" || $0.role == "tool")
                : ($0.role == "user" || $0.role == "assistant")
        }
        var body = ""
        if !earlier.isEmpty {
            body += "The conversation so far:\n"
            for m in earlier {
                body += hasToolHistory
                    ? formatTranscriptMessage(m)
                    : "\(m.role == "user" ? "User" : "Assistant"): \(m.content)\n"
            }
            body += "\nReply to the user's latest message:\n"
        } else if !effectiveTools.isEmpty {
            body += "User message:\n"
        }
        return SplitPrompt(systemPrefix: prefix, userPrompt: body + last.content)
    }

    private static func formatTranscriptMessage(_ message: Message) -> String {
        switch message.role {
        case "user":
            return "User: \(message.content)\n"
        case "assistant":
            let cleaned = stripRawToolCallTags(message.content)
            var line = cleaned.isEmpty ? "" : "Assistant: \(cleaned)\n"
            for call in message.toolCalls {
                line += "Assistant: [tool_call id=\(call.id) \(call.name)(\(call.arguments))]\n"
            }
            return line.isEmpty ? "Assistant: \n" : line
        case "tool":
            var meta: [String] = []
            if let name = message.name, !name.isEmpty { meta.append(name) }
            if let id = message.toolCallID, !id.isEmpty { meta.append("id=\(id)") }
            let label = meta.isEmpty ? "tool" : meta.joined(separator: ", ")
            let safe = message.content.replacingOccurrences(
                of: "</tool_result>", with: "<\\/tool_result>", options: .caseInsensitive
            )
            return "<tool_result \(label)>\n\(safe)\n</tool_result>\n"
        default:
            return ""
        }
    }

    private static func toolInstructions(tools: [ToolDefinition], toolChoice: ToolChoice) -> String {
        let directive: String
        switch toolChoice {
        case .auto:
            directive = "Call a tool only when needed; otherwise answer normally. When calling a tool, emit the <tool_call> immediately with no preamble."
        case .required:
            directive = "You MUST call at least one tool below. Reply only with tool call(s)."
        case .function(let name):
            directive = "You MUST call only the \(name) tool. Reply only with that tool call."
        case .none:
            directive = ""
        }
        let hasParameterizedTool = tools.contains { tool in
            guard let params = tool.parameters,
                  case .object(let properties) = params["properties"] else { return false }
            return !properties.isEmpty
        }
        let compactList = tools.count > 12
        var lines: [String]
        if hasParameterizedTool {
            let markerHint = compactList ? " (* = required)" : ""
            lines = [
                directive,
                "To call a tool, reply in this XML format (example only; use only tools listed below):",
                "<tool_call>",
                "<function=get_weather>",
                "<parameter=city>",
                "Paris",
                "</parameter>",
                "</function>",
                "</tool_call>",
                "Use exact tool and parameter names from Available tools\(markerHint). Omit <parameter=...> tags for zero-argument tools. Pass JSON values for integer, number, boolean, array, and object parameters.",
                "Available tools:",
            ]
        } else {
            lines = [
                directive,
                "To call a tool, reply in this XML format (example only; use only tools listed below):",
                "<tool_call>",
                "<function=check_status>",
                "</function>",
                "</tool_call>",
                "Use only the exact tool name from Available tools.",
                "Available tools:",
            ]
        }
        for tool in tools {
            lines.append(compactList ? formatCompactToolDefinition(tool) : formatToolDefinition(tool))
        }
        return lines.joined(separator: "\n")
    }

    private static func sortedParameters(in tool: ToolDefinition) -> (properties: [String: JSONValue], names: [String], required: Set<String>)? {
        guard let params = tool.parameters,
              case .object(let properties) = params["properties"],
              !properties.isEmpty else { return nil }
        var required = Set<String>()
        if case .array(let reqArr) = params["required"] {
            for item in reqArr {
                if case .string(let name) = item { required.insert(name) }
            }
        }
        let names = properties.keys.sorted { a, b in
            let ra = required.contains(a), rb = required.contains(b)
            return ra != rb ? ra : a < b
        }
        return (properties, names, required)
    }

    private static func formatCompactToolDefinition(_ tool: ToolDefinition) -> String {
        let sig: String
        if let info = sortedParameters(in: tool) {
            let args = info.names.map { name -> String in
                let propSchema: [String: JSONValue]
                if case .object(let obj) = info.properties[name] { propSchema = obj } else { propSchema = [:] }
                let typeText = compactType(propSchema, depth: 0)
                return "\(name):\(typeText)\(info.required.contains(name) ? "*" : "")"
            }.joined(separator: ", ")
            sig = "\(tool.name)(\(args))"
        } else {
            sig = "\(tool.name)()"
        }
        if let rawDesc = tool.description?.trimmingCharacters(in: .whitespacesAndNewlines), !rawDesc.isEmpty {
            let oneLine = rawDesc.replacingOccurrences(of: "\n", with: " ")
            let clipped = oneLine.count > 100 ? String(oneLine.prefix(97)) + "..." : oneLine
            return "- \(sig): \(clipped)"
        }
        return "- \(sig)"
    }

    private static func formatToolDefinition(_ tool: ToolDefinition) -> String {
        let header: String
        if let desc = tool.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
            header = "- \(tool.name): \(desc)"
        } else {
            header = "- \(tool.name)"
        }
        guard let info = sortedParameters(in: tool) else {
            return header + " (no parameters)"
        }
        var out = [header]
        for name in info.names {
            let propSchema: [String: JSONValue]
            if case .object(let obj) = info.properties[name] { propSchema = obj } else { propSchema = [:] }
            let typeText = compactType(propSchema, depth: 0)
            let reqLabel = info.required.contains(name) ? "required" : "optional"
            var line = "  - \(name): \(typeText) (\(reqLabel))"
            if case .string(let rawDesc) = propSchema["description"] {
                let desc = rawDesc.trimmingCharacters(in: .whitespacesAndNewlines)
                if !desc.isEmpty { line += " — \(desc)" }
            }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    private static func compactType(_ schema: [String: JSONValue], depth: Int) -> String {
        if case .array(let enumValues) = schema["enum"], !enumValues.isEmpty {
            let labels = enumValues.map { v -> String in
                if case .string(let s) = v { return s }
                return v.jsonString()
            }
            return "enum[" + labels.joined(separator: "|") + "]"
        }
        if let rawType = schema["type"] {
            switch rawType {
            case .string(let t):
                if t == "array" {
                    if depth < 2, case .object(let items) = schema["items"] {
                        return "array<\(compactType(items, depth: depth + 1))>"
                    }
                    return "array"
                }
                if t == "object" {
                    if depth < 2, case .object(let props) = schema["properties"], !props.isEmpty {
                        let fields = props.keys.sorted().map { k -> String in
                            let nested: [String: JSONValue]
                            if case .object(let n) = props[k] { nested = n } else { nested = [:] }
                            return "\(k):\(compactType(nested, depth: depth + 1))"
                        }
                        return "object{" + fields.joined(separator: ", ") + "}"
                    }
                    return "object"
                }
                return t
            case .array(let ts):
                let names = ts.compactMap { v -> String? in
                    if case .string(let s) = v { return s }
                    return nil
                }
                if !names.isEmpty { return names.joined(separator: "|") }
            default:
                break
            }
        }
        for unionKey in ["anyOf", "oneOf"] {
            if case .array(let branches) = schema[unionKey], !branches.isEmpty {
                var seen = Set<String>()
                var names: [String] = []
                for branch in branches {
                    guard case .object(let b) = branch else { continue }
                    let label = compactType(b, depth: depth + 1)
                    if seen.insert(label).inserted { names.append(label) }
                }
                if !names.isEmpty { return names.joined(separator: "|") }
            }
        }
        return "any"
    }

    private static func stripRawToolCallTags(_ text: String) -> String {
        guard text.contains("<tool_call") else { return text }
        var out = ""
        var cur = text.startIndex
        while cur < text.endIndex {
            guard let open = text.range(of: "<tool_call", range: cur..<text.endIndex) else {
                out.append(contentsOf: text[cur...])
                break
            }
            let close = ["</tool_calls>", "</tool_call>", "</tool>"]
                .compactMap { text.range(of: $0, range: open.upperBound..<text.endIndex)?.upperBound }
                .min()
            if let close {
                out.append(contentsOf: text[cur..<open.lowerBound])
                cur = close
                continue
            }
            let afterTag = text[open.upperBound...].firstIndex(of: ">").map { text.index(after: $0) }
            let bodyStart = afterTag.map { skipWhitespace(in: text, from: $0) }
            let looksLikeCall = bodyStart.map {
                let s = text[$0...]
                return s.hasPrefix("<function=") || s.hasPrefix("{") || s.hasPrefix("[")
            } ?? false
            if looksLikeCall {
                out.append(contentsOf: text[cur..<open.lowerBound])
                break
            }
            out.append(contentsOf: text[cur..<open.upperBound])
            cur = open.upperBound
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
