import Foundation

extension LocalAPICore {
    /// Incremental SSE filter that streams prose before any tool call immediately,
    /// holds back partial `<tool_call>` / `<function=` / `<think>` prefixes, suppresses
    /// raw XML once a tool call starts, and delegates final parsing and schema coercion
    /// to `LocalAPICore.parseToolCalls(...)`.
    public struct ToolStreamFilter: Sendable {
        public enum StreamEvent: Equatable, Sendable {
            case content(String)
            case toolCall(index: Int, call: ToolCall)
            case finish(String)
        }

        private enum State: Sendable {
            case inactive
            case normal
            case inFence(char: Character, count: Int, lineStart: Bool)
            case inCodeSpan(count: Int)
            case inThink(closeTag: String, isBlank: Bool, pendingToolCall: Bool)
            case capturingTool
            case bufferingLeadingJSON
        }

        private static let openingMarkers = ["<thinking>", "<think>", "<tool_calls>", "tool_calls>", "<tool_call>", "tool_call>", "<function=", "<invoke>"]
        private static let toolMarkers = ["<tool_calls>", "tool_calls>", "<tool_call>", "tool_call>", "<function=", "<invoke>"]

        private let tools: [ToolDefinition]
        private let toolChoice: ToolChoice
        private var state: State
        private var buffer = ""
        private var pendingThinkOpen = ""
        private var pendingCodeOpen = ""
        private var hasNonWhitespaceContent = false
        private var emittedAnyText = false
        private var prevChar: Character?
        public private(set) var shouldStopGeneration = false

        public init(tools: [ToolDefinition], toolChoice: ToolChoice = .auto) {
            self.tools = tools
            self.toolChoice = toolChoice
            self.state = (tools.isEmpty || toolChoice == .none) ? .inactive : .normal
        }

        public mutating func push(_ piece: String) -> [StreamEvent] {
            guard !piece.isEmpty else { return [] }
            switch state {
            case .inactive:
                return [.content(piece)]
            case .capturingTool, .bufferingLeadingJSON:
                buffer += piece
                if case .capturingTool = state { checkForInventedToolResult(newCharacters: piece.count) }
                return []
            default:
                buffer += piece
                let events = drain()
                if case .capturingTool = state { checkForInventedToolResult(newCharacters: buffer.count) }
                return events
            }
        }

        /// Reads the whole call only when the new characters complete a `<tool_result` tag. Reading it for every piece
        /// made a long call slower and slower while the model wrote it.
        private mutating func checkForInventedToolResult(newCharacters: Int) {
            let tag = "<tool_result"
            // The tag counts only with the ">" or space after it, so the part before the new characters is a whole tag long.
            guard !shouldStopGeneration, buffer.suffix(newCharacters + tag.count).contains(tag) else { return }
            shouldStopGeneration = hasHallucinatedToolResultAfterClose(buffer)
        }

        public mutating func finish(
            defaultFinish: String,
            allowRepair: Bool? = nil,
            idGenerator: () -> String = LocalAPICore.newToolCallID
        ) -> [StreamEvent] {
            let repair = allowRepair ?? (defaultFinish == "stop")
            switch state {
            case .inactive:
                return [.finish(defaultFinish)]
            case .capturingTool, .bufferingLeadingJSON:
                return finishWithParse(candidate: buffer, defaultFinish: defaultFinish, allowRepair: repair, idGenerator: idGenerator)
            case .inThink(_, _, let pendingToolCall) where pendingToolCall:
                return finishWithParse(candidate: pendingThinkOpen + buffer, defaultFinish: defaultFinish, allowRepair: repair, idGenerator: idGenerator)
            case .inCodeSpan:
                return finishWithParse(candidate: pendingCodeOpen + buffer, defaultFinish: defaultFinish, allowRepair: repair, idGenerator: idGenerator)
            default:
                var events: [StreamEvent] = []
                let remainder = pendingThinkOpen + pendingCodeOpen + buffer
                pendingThinkOpen = ""
                pendingCodeOpen = ""
                buffer = ""
                if !remainder.isEmpty {
                    events.append(.content(remainder))
                }
                events.append(.finish(defaultFinish))
                return events
            }
        }

        private mutating func finishWithParse(
            candidate: String,
            defaultFinish: String,
            allowRepair: Bool,
            idGenerator: () -> String
        ) -> [StreamEvent] {
            pendingThinkOpen = ""
            pendingCodeOpen = ""
            buffer = ""
            let parsed = LocalAPICore.parseToolCalls(
                from: candidate,
                tools: tools,
                toolChoice: toolChoice,
                allowRepair: allowRepair,
                allowWholeReplyFallback: !emittedAnyText,
                precedingCharacter: prevChar,
                idGenerator: idGenerator
            )
            var events: [StreamEvent] = []
            if !parsed.toolCalls.isEmpty {
                if !parsed.text.isEmpty {
                    events.append(.content(parsed.text))
                }
                for (index, call) in parsed.toolCalls.enumerated() {
                    events.append(.toolCall(index: index, call: call))
                }
                events.append(.finish(defaultFinish == "length" ? "length" : "tool_calls"))
            } else {
                let safe = LocalAPICore.stripLeakedToolMarkup(candidate)
                if !safe.isEmpty {
                    events.append(.content(safe))
                }
                events.append(.finish(defaultFinish))
            }
            return events
        }

        private mutating func emitContent(_ text: String, into events: inout [StreamEvent]) {
            guard !text.isEmpty else { return }
            emittedAnyText = true
            if !hasNonWhitespaceContent, text.contains(where: { !$0.isWhitespace }) {
                hasNonWhitespaceContent = true
            }
            prevChar = text.last
            events.append(.content(text))
        }

        private mutating func drain() -> [StreamEvent] {
            var events: [StreamEvent] = []

            loop: while !buffer.isEmpty {
                switch state {
                case .inactive, .capturingTool, .bufferingLeadingJSON:
                    break loop

                case .inFence(let char, let count, var lineStart):
                    if let nl = buffer.firstIndex(of: "\n") {
                        let lineEnd = buffer.index(after: nl)
                        let line = String(buffer[..<lineEnd])
                        let isClosing = lineStart && isClosingFenceLine(line, char: char, minCount: count)
                        emitContent(line, into: &events)
                        buffer.removeSubrange(..<lineEnd)
                        if isClosing {
                            state = .normal
                        } else {
                            state = .inFence(char: char, count: count, lineStart: true)
                        }
                        continue loop
                    }
                    // No newline yet: flush safe partial line only if it cannot become a closing fence.
                    let afterPrefix = LocalAPICore.skipFencePrefix(in: buffer, from: buffer.startIndex)
                    if !lineStart || (afterPrefix < buffer.endIndex && !buffer[afterPrefix...].hasPrefix(String(char)) && !["-", "*", "+"].contains(String(buffer[afterPrefix...])) && !buffer[afterPrefix...].allSatisfy({ $0.isNumber || $0 == "." })) {
                        emitContent(buffer, into: &events)
                        buffer.removeAll(keepingCapacity: true)
                        lineStart = false
                        state = .inFence(char: char, count: count, lineStart: false)
                    }
                    break loop

                case .inCodeSpan(let count):
                    if let closeEnd = closingCodeSpanEnd(in: buffer, count: count) {
                        emitContent(pendingCodeOpen + String(buffer[..<closeEnd]), into: &events)
                        pendingCodeOpen = ""
                        buffer.removeSubrange(..<closeEnd)
                        state = .normal
                        continue loop
                    }
                    // Keep buffering until a matching close arrives (or finish() reparses unpaired backticks).
                    break loop

                case .inThink(let closeTag, let isBlank, let pendingToolCall):
                    if isBlank {
                        let content = buffer.drop(while: \.isWhitespace)
                        if content.isEmpty {
                            // Still whitespace after <think>: hold briefly in case a tool call starts next.
                            break loop
                        }
                        if Self.toolMarkers.contains(where: { content.hasPrefix($0) }) {
                            state = .inThink(closeTag: closeTag, isBlank: false, pendingToolCall: true)
                            continue loop
                        }
                        if Self.toolMarkers.contains(where: { $0.hasPrefix(content) }) {
                            break loop
                        }
                        // Real thinking prose: emit held opening tag and switch to normal think streaming.
                        if !pendingThinkOpen.isEmpty {
                            emitContent(pendingThinkOpen, into: &events)
                            pendingThinkOpen = ""
                        }
                        state = .inThink(closeTag: closeTag, isBlank: false, pendingToolCall: false)
                        continue loop
                    }

                    if pendingToolCall {
                        if let closeRange = buffer.range(of: closeTag) {
                            if !pendingThinkOpen.isEmpty {
                                emitContent(pendingThinkOpen, into: &events)
                                pendingThinkOpen = ""
                            }
                            emitContent(String(buffer[..<closeRange.upperBound]), into: &events)
                            buffer.removeSubrange(..<closeRange.upperBound)
                            state = .normal
                            continue loop
                        }
                        break loop
                    }

                    if let closeRange = buffer.range(of: closeTag) {
                        emitContent(String(buffer[..<closeRange.upperBound]), into: &events)
                        buffer.removeSubrange(..<closeRange.upperBound)
                        state = .normal
                        continue loop
                    }
                    let hold = longestPrefixSuffix(in: buffer, targets: [closeTag])
                    let split = buffer.index(buffer.endIndex, offsetBy: -hold)
                    if split > buffer.startIndex {
                        emitContent(String(buffer[..<split]), into: &events)
                        buffer.removeSubrange(..<split)
                    }
                    break loop

                case .normal:
                    if !hasNonWhitespaceContent {
                        let trimmed = buffer.drop(while: \.isWhitespace)
                        if trimmed.isEmpty { break loop }
                        if trimmed.hasPrefix("{") {
                            state = .bufferingLeadingJSON
                            break loop
                        }
                        if trimmed.hasPrefix("```") {
                            if let nl = trimmed.firstIndex(of: "\n") {
                                let info = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 3)..<nl]
                                    .trimmingCharacters(in: .whitespaces).lowercased()
                                if info.isEmpty || info == "json" {
                                    state = .bufferingLeadingJSON
                                    break loop
                                }
                            } else {
                                break loop
                            }
                        } else if "```".hasPrefix(trimmed) {
                            break loop
                        }
                    }

                    let earliest = findEarliestConstruct(in: buffer, prevChar: prevChar)
                    guard let match = earliest else {
                        let hold = longestNormalHoldback(in: buffer, prevChar: prevChar)
                        let split = buffer.index(buffer.endIndex, offsetBy: -hold)
                        if split > buffer.startIndex {
                            emitContent(String(buffer[..<split]), into: &events)
                            buffer.removeSubrange(..<split)
                        }
                        break loop
                    }

                    if match.start > buffer.startIndex {
                        if case .toolCall = match.kind,
                           !hasNonWhitespaceContent,
                           buffer[..<match.start].allSatisfy(\.isWhitespace) {
                            state = .capturingTool
                            break loop
                        }
                        emitContent(String(buffer[..<match.start]), into: &events)
                        buffer.removeSubrange(..<match.start)
                        continue loop
                    }

                    switch match.kind {
                    case .toolCall:
                        state = .capturingTool
                        break loop
                    case .think(let openTag, let closeTag):
                        pendingThinkOpen = openTag
                        buffer.removeFirst(openTag.count)
                        state = .inThink(closeTag: closeTag, isBlank: true, pendingToolCall: false)
                        continue loop
                    case .fence(let char):
                        let prefixEnd = LocalAPICore.skipFencePrefix(in: buffer, from: buffer.startIndex)
                        let run = leadingRunCount(in: String(buffer[prefixEnd...]), matching: char)
                        if run < 3 {
                            // Hold indentation and partial fence markers until we know whether this opens a fence.
                            if buffer.index(prefixEnd, offsetBy: run) == buffer.endIndex { break loop }
                            if prefixEnd > buffer.startIndex {
                                emitContent(String(buffer[..<prefixEnd]), into: &events)
                                buffer.removeSubrange(..<prefixEnd)
                            }
                            let opener = String(buffer.prefix(run))
                            buffer.removeFirst(run)
                            if char == "`" {
                                pendingCodeOpen = opener
                                state = .inCodeSpan(count: run)
                            } else {
                                emitContent(opener, into: &events)
                            }
                            continue loop
                        }
                        guard let nl = buffer.firstIndex(of: "\n") else {
                            // Wait for the whole opening fence line before emitting indentation or backticks.
                            break loop
                        }
                        let lineEnd = buffer.index(after: nl)
                        emitContent(String(buffer[..<lineEnd]), into: &events)
                        buffer.removeSubrange(..<lineEnd)
                        state = .inFence(char: char, count: run, lineStart: true)
                        continue loop
                    case .backtick:
                        let run = leadingRunCount(in: buffer, matching: "`")
                        if buffer.count == run { break loop }
                        pendingCodeOpen = String(buffer.prefix(run))
                        buffer.removeFirst(run)
                        state = .inCodeSpan(count: run)
                        continue loop
                    }
                }
            }

            return events
        }

        private enum ConstructKind {
            case toolCall
            case think(open: String, close: String)
            case fence(char: Character)
            case backtick
        }

        private struct ConstructMatch {
            let start: String.Index
            let kind: ConstructKind
        }

        private func findEarliestConstruct(in text: String, prevChar: Character?) -> ConstructMatch? {
            var best: ConstructMatch?
            func consider(_ start: String.Index, _ kind: ConstructKind) {
                if best == nil || start < best!.start {
                    best = ConstructMatch(start: start, kind: kind)
                }
            }

            for marker in Self.toolMarkers {
                var searchFrom = text.startIndex
                let isBare = !marker.hasPrefix("<")
                while searchFrom < text.endIndex,
                      let r = text.range(of: marker, range: searchFrom..<text.endIndex) {
                    if isBare {
                        let prev = r.lowerBound > text.startIndex ? text[text.index(before: r.lowerBound)] : prevChar
                        guard prev == nil || prev!.isWhitespace || prev == ">" else {
                            searchFrom = r.upperBound
                            continue
                        }
                    }
                    consider(r.lowerBound, .toolCall)
                    break
                }
            }
            if let r = text.range(of: "<thinking>") {
                consider(r.lowerBound, .think(open: "<thinking>", close: "</thinking>"))
            }
            if let r = text.range(of: "<think>") {
                consider(r.lowerBound, .think(open: "<think>", close: "</think>"))
            }

            var lineStart = (prevChar == nil || prevChar == "\n")
            var i = text.startIndex
            while i < text.endIndex {
                let ch = text[i]
                if lineStart {
                    let afterPrefix = LocalAPICore.skipFencePrefix(in: text, from: i)
                    if afterPrefix < text.endIndex, text[afterPrefix] == "`" || text[afterPrefix] == "~" {
                        consider(i, .fence(char: text[afterPrefix]))
                        break
                    }
                }
                if ch == "`" {
                    consider(i, .backtick)
                    break
                }
                lineStart = (ch == "\n")
                i = text.index(after: i)
            }
            return best
        }

        private func longestNormalHoldback(in text: String, prevChar: Character?) -> Int {
            var hold = longestPrefixSuffix(in: text, targets: Self.openingMarkers)
            // Also hold a trailing 1–2 char "`" or "~" at line start in case it grows into a 3-char fence.
            let lineStartIdx = text.lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
            let atLineStart = lineStartIdx > text.startIndex || prevChar == nil || prevChar == "\n"
            if atLineStart {
                let afterPrefix = LocalAPICore.skipFencePrefix(in: text, from: lineStartIdx)
                let lineTail = text[afterPrefix...]
                let digits = lineTail.drop(while: \.isNumber)
                if lineTail.isEmpty || ["-", "*", "+"].contains(String(lineTail)) || digits.isEmpty || digits == "." {
                    // Hold back a line containing only indentation or list/quote markers so a following fence stays line-aligned.
                    hold = max(hold, text.distance(from: lineStartIdx, to: text.endIndex))
                } else if lineTail.allSatisfy({ $0 == "`" || $0 == "~" }), lineTail.count < 3 {
                    hold = max(hold, text.distance(from: lineStartIdx, to: text.endIndex))
                }
            }
            return hold
        }

        private func longestPrefixSuffix(in text: String, targets: [String]) -> Int {
            let maxTarget = targets.map(\.count).max() ?? 0
            let limit = min(maxTarget - 1, text.count)
            guard limit > 0 else { return 0 }
            for len in stride(from: limit, through: 1, by: -1) {
                let suffix = text.suffix(len)
                if targets.contains(where: { $0.hasPrefix(suffix) }) {
                    return len
                }
            }
            return 0
        }

        private func leadingRunCount(in text: String, matching char: Character) -> Int {
            var count = 0
            for ch in text {
                guard ch == char else { break }
                count += 1
            }
            return count
        }

        private func trailingRunCount(in text: String, matching char: Character) -> Int {
            var count = 0
            for ch in text.reversed() {
                guard ch == char else { break }
                count += 1
            }
            return count
        }

        private func hasHallucinatedToolResultAfterClose(_ text: String) -> Bool {
            var toolDepth = 0, funcDepth = 0, inParam = false, sawClose = false
            var cur = text.startIndex
            while cur < text.endIndex {
                let rem = text[cur...]
                if rem.hasPrefix("<tool_calls>") || rem.hasPrefix("<tool_call>") {
                    toolDepth += 1; sawClose = false
                    cur = text.index(cur, offsetBy: rem.hasPrefix("<tool_calls>") ? 12 : 11)
                } else if rem.hasPrefix("</tool_calls>") || rem.hasPrefix("</tool_call>") || rem.hasPrefix("</tool>") {
                    let len = rem.hasPrefix("</tool_calls>") ? 13 : (rem.hasPrefix("</tool_call>") ? 12 : 7)
                    if toolDepth > 0 && len >= 12 { toolDepth -= 1 }
                    if toolDepth == 0 && funcDepth == 0 && !inParam { sawClose = true }
                    cur = text.index(cur, offsetBy: len)
                } else if rem.hasPrefix("<function=") {
                    funcDepth += 1; sawClose = false
                    cur = text.index(cur, offsetBy: 10)
                } else if rem.hasPrefix("</function>") {
                    if funcDepth > 0 { funcDepth -= 1 }
                    if toolDepth == 0 && funcDepth == 0 && !inParam { sawClose = true }
                    cur = text.index(cur, offsetBy: 11)
                } else if toolDepth <= 1 && funcDepth == 1 && rem.hasPrefix("<parameter=") {
                    inParam = true; cur = text.index(cur, offsetBy: 11)
                } else if toolDepth <= 1 && funcDepth == 1 && rem.hasPrefix("</parameter>") {
                    inParam = false; cur = text.index(cur, offsetBy: 12)
                } else if sawClose && toolDepth == 0 && funcDepth == 0 && !inParam {
                    if text[cur].isWhitespace { cur = text.index(after: cur); continue }
                    if rem.hasPrefix("<tool_result>") || rem.hasPrefix("<tool_result ") { return true }
                    sawClose = false; cur = text.index(after: cur)
                } else {
                    cur = text.index(after: cur)
                }
            }
            return false
        }

        private func isClosingFenceLine(_ line: String, char: Character, minCount: Int) -> Bool {
            let pos = LocalAPICore.skipFencePrefix(in: line, from: line.startIndex)
            let trimmed = String(line[pos...])
            let run = leadingRunCount(in: trimmed, matching: char)
            guard run >= minCount else { return false }
            return trimmed.dropFirst(run).allSatisfy { $0 == " " || $0 == "\t" || $0 == "\n" }
        }

        private func closingCodeSpanEnd(in text: String, count: Int) -> String.Index? {
            var i = text.startIndex
            while i < text.endIndex {
                if text[i] == "`" {
                    let run = leadingRunCount(in: String(text[i...]), matching: "`")
                    let end = text.index(i, offsetBy: run)
                    if end == text.endIndex { return nil } // Wait until run length is confirmed.
                    if run == count { return end }
                    i = end
                } else {
                    i = text.index(after: i)
                }
            }
            return nil
        }
    }

    /// Encodes a batch of `ToolStreamFilter` events as OpenAI-compatible SSE `data: {...}\n\n` frames.
    /// Does not append `doneEvent`; the caller appends `LocalAPICore.doneEvent` once after `finish(...)`.
    public static func sseData(for events: [ToolStreamFilter.StreamEvent], id: String, created: Int, model: String = modelID) -> Data {
        var out = Data()
        for ev in events {
            switch ev {
            case .content(let text):
                out.append(event(chunk(id: id, created: created, model: model, delta: text, finish: nil)))
            case .toolCall(let index, let call):
                out.append(event(toolCallChunk(
                    id: id, created: created, model: model, index: index,
                    callID: call.id, name: call.name, arguments: call.arguments
                )))
            case .finish(let reason):
                out.append(event(chunk(id: id, created: created, model: model, delta: nil, finish: reason)))
            }
        }
        return out
    }
}
