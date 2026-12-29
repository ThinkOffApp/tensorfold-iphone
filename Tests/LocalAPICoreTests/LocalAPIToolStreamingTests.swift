import XCTest
@testable import LocalAPICore

final class LocalAPIToolStreamingTests: XCTestCase {
    // Minimal client-side mirror of LLMChatKit's SSEByteAccumulator + ToolCallAccumulator.
    private struct TestSSEByteAccumulator {
        private var byteBuffer: [UInt8] = []
        private var sseBuffer = ""

        mutating func append(_ byte: UInt8) -> String? {
            guard byte == UInt8(ascii: "\n") else {
                byteBuffer.append(byte)
                return nil
            }
            let line = String(bytes: byteBuffer, encoding: .utf8) ?? ""
            byteBuffer.removeAll(keepingCapacity: true)
            if line.isEmpty {
                guard !sseBuffer.isEmpty else { return nil }
                let payload = sseBuffer
                sseBuffer = ""
                return payload
            }
            if line.hasPrefix(":") { return nil }
            if line.hasPrefix("data: ") {
                let payload = String(line.dropFirst(6))
                sseBuffer = sseBuffer.isEmpty ? payload : sseBuffer + "\n" + payload
            }
            return nil
        }
    }

    private struct TestToolCallAccumulator {
        struct Accumulated: Equatable {
            let index: Int
            let id: String
            let name: String
            let arguments: String
        }
        private var partials: [Int: (id: String, name: String, arguments: String)] = [:]

        mutating func update(from delta: [String: Any]) {
            guard let index = delta["index"] as? Int else {
                XCTFail("LLMChatKit requires non-optional Int index in delta.tool_calls")
                return
            }
            let fn = delta["function"] as? [String: Any]
            let id = delta["id"] as? String
            let name = fn?["name"] as? String
            let args = fn?["arguments"] as? String ?? ""
            if var existing = partials[index] {
                existing.arguments += args
                if let name, !name.isEmpty, existing.name.isEmpty { existing.name = name }
                if let id, !id.isEmpty, existing.id.isEmpty { existing.id = id }
                partials[index] = existing
            } else {
                partials[index] = (id: id ?? "", name: name ?? "", arguments: args)
            }
        }

        func finalize() -> [Accumulated] {
            partials.sorted { $0.key < $1.key }.map { .init(index: $0.key, id: $0.value.id, name: $0.value.name, arguments: $0.value.arguments) }
        }
    }

    private struct DecodedStream {
        var content = ""
        var toolCalls: [TestToolCallAccumulator.Accumulated] = []
        var finishReason: String?
        var sawDone = false
        var sawRole = false
    }

    private func decodeSSE(_ raw: Data) throws -> DecodedStream {
        var acc = TestSSEByteAccumulator()
        var toolAcc = TestToolCallAccumulator()
        var out = DecodedStream()

        for byte in raw {
            guard let payload = acc.append(byte) else { continue }
            if payload == "[DONE]" {
                out.sawDone = true
                break
            }
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
            let choices = try XCTUnwrap(obj["choices"] as? [[String: Any]])
            let choice = choices[0]
            let delta = try XCTUnwrap(choice["delta"] as? [String: Any])

            if (delta["role"] as? String) == "assistant" { out.sawRole = true }
            if let text = delta["content"] as? String { out.content += text }
            if let tcs = delta["tool_calls"] as? [[String: Any]] {
                for tc in tcs { toolAcc.update(from: tc) }
            }
            if let fr = choice["finish_reason"] as? String {
                // Mirror LLMChatKit's quirk: immediately finalize and stop on tool_calls.
                out.finishReason = fr
                if fr == "tool_calls" {
                    XCTAssertNil(delta["tool_calls"], "Must not combine tool_calls and finish_reason=tool_calls in one chunk for LLMChatKit")
                    out.toolCalls = toolAcc.finalize()
                }
            }
        }
        if out.toolCalls.isEmpty { out.toolCalls = toolAcc.finalize() }
        return out
    }

    private func fixedIDs() -> () -> String {
        var n = 0
        return { n += 1; return "call_stream_\(n)" }
    }

    private func manageChestTool() throws -> LocalAPICore.ToolDefinition {
        let json = #"""
        {
          "messages": [{"role": "user", "content": "hi"}],
          "tools": [{
            "type": "function",
            "function": {
              "name": "manage_chest",
              "parameters": {
                "type": "object",
                "properties": {
                  "x": {"type": "integer"},
                  "dry_run": {"type": "boolean"},
                  "items": {
                    "type": "array",
                    "items": {
                      "type": "object",
                      "properties": {
                        "item": {"type": "string"},
                        "count": {"type": "integer"}
                      }
                    }
                  },
                  "options": {
                    "type": "object",
                    "properties": {"slot": {"type": "integer"}, "force": {"type": "boolean"}}
                  },
                  "label": {"type": "string"}
                }
              }
            }
          }]
        }
        """#
        return try LocalAPICore.chatRequest(Data(json.utf8)).get().tools[0]
    }

    func testToolCallChunkAndRoleChunkShape() throws {
        let role = LocalAPICore.roleChunk(id: "c1", created: 10)
        let roleDelta = ((role["choices"] as! [[String: Any]])[0]["delta"] as! [String: Any])
        XCTAssertEqual(roleDelta["role"] as? String, "assistant")
        XCTAssertTrue(((role["choices"] as! [[String: Any]])[0]["finish_reason"]) is NSNull)

        let header = LocalAPICore.toolCallChunk(id: "c1", created: 10, index: 0, callID: "call_1", name: "go_to", arguments: "")
        let choice = (header["choices"] as! [[String: Any]])[0]
        XCTAssertTrue(choice["finish_reason"] is NSNull)
        let tc = ((choice["delta"] as! [String: Any])["tool_calls"] as! [[String: Any]])[0]
        XCTAssertEqual(tc["index"] as? Int, 0)
        XCTAssertEqual(tc["id"] as? String, "call_1")
        XCTAssertEqual(tc["type"] as? String, "function")
        XCTAssertEqual((tc["function"] as? [String: Any])?["name"] as? String, "go_to")
        XCTAssertEqual((tc["function"] as? [String: Any])?["arguments"] as? String, "")

        let cont = LocalAPICore.toolCallChunk(id: "c1", created: 10, index: 0, callID: nil, name: nil, arguments: "{\"x\":10}")
        let contTC = (((cont["choices"] as! [[String: Any]])[0]["delta"] as! [String: Any])["tool_calls"] as! [[String: Any]])[0]
        XCTAssertEqual(contTC["index"] as? Int, 0)
        XCTAssertNil(contTC["id"])
        XCTAssertNil(contTC["type"])
        XCTAssertNil((contTC["function"] as? [String: Any])?["name"])
        XCTAssertEqual((contTC["function"] as? [String: Any])?["arguments"] as? String, "{\"x\":10}")
    }

    func testStreamingSplitAcrossTagBoundariesRoundTripsThroughLLMChatKitMirror() throws {
        let tool = try manageChestTool()
        let pieces = [
            "Sure! ", "<to", "ol_ca", "ll>\n<fun", "ction=manage_chest>\n",
            "<parameter=x>10</parameter>\n",
            "<parameter=dry_run>true</parameter>\n",
            "<parameter=items>[{\"item\":\"cobblestone\",\"count\":\"16\"}]</parameter>\n",
            "<parameter=options>{\"slot\":\"2\",\"force\":\"false\"}</parameter>\n",
            "<parameter=label>123</parameter>\n",
            "</function>\n</tool_call>",
        ]
        var filter = LocalAPICore.ToolStreamFilter(tools: [tool])
        var events: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for piece in pieces { events += filter.push(piece) }
        events += filter.finish(defaultFinish: "stop", idGenerator: fixedIDs())

        var raw = LocalAPICore.event(LocalAPICore.roleChunk(id: "chatcmpl-1", created: 1))
        raw += LocalAPICore.sseData(for: events, id: "chatcmpl-1", created: 1)
        raw += LocalAPICore.doneEvent

        let decoded = try decodeSSE(raw)
        XCTAssertTrue(decoded.sawRole)
        XCTAssertTrue(decoded.sawDone)
        XCTAssertEqual(decoded.content, "Sure! ")
        XCTAssertFalse(decoded.content.contains("<tool_call>"))
        XCTAssertFalse(decoded.content.contains("<function="))
        XCTAssertFalse(decoded.content.contains("<parameter="))
        XCTAssertEqual(decoded.finishReason, "tool_calls")
        XCTAssertEqual(decoded.toolCalls.count, 1)
        XCTAssertEqual(decoded.toolCalls[0].index, 0)
        XCTAssertEqual(decoded.toolCalls[0].id, "call_stream_1")
        XCTAssertEqual(decoded.toolCalls[0].name, "manage_chest")

        let argsObj = try JSONSerialization.jsonObject(with: Data(decoded.toolCalls[0].arguments.utf8))
        guard case .object(let d)? = LocalAPICore.JSONValue(any: argsObj) else { return XCTFail() }
        XCTAssertEqual(d["x"], .int(10))
        XCTAssertEqual(d["dry_run"], .bool(true))
        XCTAssertEqual(d["items"], .array([.object(["item": .string("cobblestone"), "count": .int(16)])]))
        XCTAssertEqual(d["options"], .object(["slot": .int(2), "force": .bool(false)]))
        XCTAssertEqual(d["label"], .string("123"))
    }

    func testCharacterByCharacterStreamingMultiCallZeroXMLLeak() throws {
        let tools = [
            LocalAPICore.ToolDefinition(
                name: "go_to",
                parameters: [
                    "type": .string("object"),
                    "properties": .object(["x": .object(["type": .string("integer")])]),
                ]
            ),
            LocalAPICore.ToolDefinition(name: "look_around"),
        ]
        let reply = "On it.\n<tool_call>\n<function=go_to>\n<parameter=x>5</parameter>\n</function>\n</tool_call>\n<tool_call>\n<function=look_around>\n</function>\n</tool_call>"
        var filter = LocalAPICore.ToolStreamFilter(tools: tools)
        var events: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in reply { events += filter.push(String(ch)) }
        events += filter.finish(defaultFinish: "stop", idGenerator: fixedIDs())

        let raw = LocalAPICore.sseData(for: events, id: "c2", created: 2) + LocalAPICore.doneEvent
        let decoded = try decodeSSE(raw)
        XCTAssertEqual(decoded.content.trimmingCharacters(in: .whitespacesAndNewlines), "On it.")
        XCTAssertFalse(decoded.content.contains("<"))
        XCTAssertEqual(decoded.finishReason, "tool_calls")
        XCTAssertEqual(decoded.toolCalls, [
            .init(index: 0, id: "call_stream_1", name: "go_to", arguments: #"{"x":5}"#),
            .init(index: 1, id: "call_stream_2", name: "look_around", arguments: "{}"),
        ])
    }

    func testPlainTextStreamingAndToolChoiceNone() throws {
        // Inactive (no tools): zero buffering, immediate passthrough.
        var inactive = LocalAPICore.ToolStreamFilter(tools: [])
        XCTAssertEqual(inactive.push("<tool_"), [.content("<tool_")])
        XCTAssertEqual(inactive.push("call>"), [.content("call>")])
        XCTAssertEqual(inactive.finish(defaultFinish: "length"), [.finish("length")])

        // tool_choice == .none: passes <tool_call> verbatim without buffering.
        let tools = [LocalAPICore.ToolDefinition(name: "ping")]
        var noneFilter = LocalAPICore.ToolStreamFilter(tools: tools, toolChoice: .none)
        let tcText = "<tool_call><function=ping></function></tool_call>"
        XCTAssertEqual(noneFilter.push(tcText), [.content(tcText)])
        XCTAssertEqual(noneFilter.finish(defaultFinish: "stop"), [.finish("stop")])

        // Active with plain prose only: streams content and finishes "stop".
        var active = LocalAPICore.ToolStreamFilter(tools: tools)
        var events = active.push("Hello ") + active.push("world!") + active.finish(defaultFinish: "stop")
        let decoded = try decodeSSE(LocalAPICore.sseData(for: events, id: "c3", created: 3) + LocalAPICore.doneEvent)
        XCTAssertEqual(decoded.content, "Hello world!")
        XCTAssertEqual(decoded.finishReason, "stop")
        XCTAssertTrue(decoded.toolCalls.isEmpty)
        events.removeAll()
    }

    func testCodeFenceInlineCodeAndThinkSpans() throws {
        let tools = [LocalAPICore.ToolDefinition(name: "ping")]

        // Fenced code block streams through as content.
        let fenced = "Example:\n```xml\n<tool_call><function=ping></function></tool_call>\n```\nDone."
        var f1 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e1: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in fenced { e1 += f1.push(String(ch)) }
        e1 += f1.finish(defaultFinish: "stop", idGenerator: fixedIDs())
        let d1 = try decodeSSE(LocalAPICore.sseData(for: e1, id: "c4", created: 4) + LocalAPICore.doneEvent)
        XCTAssertEqual(d1.content, fenced)
        XCTAssertEqual(d1.finishReason, "stop")
        XCTAssertTrue(d1.toolCalls.isEmpty)

        // Inline code span streams through as content.
        let inline = "Run `<function=ping></function>` to test."
        var f2 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e2: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in inline { e2 += f2.push(String(ch)) }
        e2 += f2.finish(defaultFinish: "stop", idGenerator: fixedIDs())
        let d2 = try decodeSSE(LocalAPICore.sseData(for: e2, id: "c5", created: 5) + LocalAPICore.doneEvent)
        XCTAssertEqual(d2.content, inline)
        XCTAssertEqual(d2.finishReason, "stop")
        XCTAssertTrue(d2.toolCalls.isEmpty)

        // Closed <think> containing a tool call stays text (non-executable).
        let closedThink = "<think>maybe <tool_call><function=ping></function></tool_call></think>\nNo call."
        var f3 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e3: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in closedThink { e3 += f3.push(String(ch)) }
        e3 += f3.finish(defaultFinish: "stop", idGenerator: fixedIDs())
        let d3 = try decodeSSE(LocalAPICore.sseData(for: e3, id: "c6", created: 6) + LocalAPICore.doneEvent)
        XCTAssertEqual(d3.content, closedThink)
        XCTAssertEqual(d3.finishReason, "stop")
        XCTAssertTrue(d3.toolCalls.isEmpty)

        // Unclosed blank <think>\n<tool_call>... recovers cleanly without leaking <think> or XML.
        let unclosedThink = "<think>\n  <tool_call><function=ping></function></tool_call>"
        var f4 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e4: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in unclosedThink { e4 += f4.push(String(ch)) }
        e4 += f4.finish(defaultFinish: "stop", idGenerator: fixedIDs())
        let d4 = try decodeSSE(LocalAPICore.sseData(for: e4, id: "c7", created: 7) + LocalAPICore.doneEvent)
        XCTAssertEqual(d4.content, "")
        XCTAssertEqual(d4.finishReason, "tool_calls")
        XCTAssertEqual(d4.toolCalls, [.init(index: 0, id: "call_stream_1", name: "ping", arguments: "{}")])
    }

    func testUnknownToolAndLeadingJSONFallback() throws {
        let tools = [LocalAPICore.ToolDefinition(name: "ping")]

        // Unknown tool is suppressed from streamed content with finish_reason "stop".
        let unknown = "<tool_call><function=delete_all></function></tool_call>"
        var f1 = LocalAPICore.ToolStreamFilter(tools: tools)
        let e1 = f1.push(unknown) + f1.finish(defaultFinish: "stop", idGenerator: fixedIDs())
        let d1 = try decodeSSE(LocalAPICore.sseData(for: e1, id: "c8", created: 8) + LocalAPICore.doneEvent)
        XCTAssertEqual(d1.content, "")
        XCTAssertEqual(d1.finishReason, "stop")
        XCTAssertTrue(d1.toolCalls.isEmpty)

        // Leading bare JSON tool call recovers cleanly without leaking JSON into content.
        let bare = #"{"name":"ping","arguments":{}}"#
        var f2 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e2: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in bare { e2 += f2.push(String(ch)) }
        e2 += f2.finish(defaultFinish: "stop", idGenerator: fixedIDs())
        let d2 = try decodeSSE(LocalAPICore.sseData(for: e2, id: "c9", created: 9) + LocalAPICore.doneEvent)
        XCTAssertEqual(d2.content, "")
        XCTAssertEqual(d2.finishReason, "tool_calls")
        XCTAssertEqual(d2.toolCalls, [.init(index: 0, id: "call_stream_1", name: "ping", arguments: "{}")])

        // Leading bare JSON that is NOT a tool call flushes cleanly as content.
        let plainJSON = #"{"status":"ok"}"#
        var f3 = LocalAPICore.ToolStreamFilter(tools: tools)
        let e3 = f3.push(plainJSON) + f3.finish(defaultFinish: "stop", idGenerator: fixedIDs())
        let d3 = try decodeSSE(LocalAPICore.sseData(for: e3, id: "c10", created: 10) + LocalAPICore.doneEvent)
        XCTAssertEqual(d3.content, plainJSON)
        XCTAssertEqual(d3.finishReason, "stop")
        XCTAssertTrue(d3.toolCalls.isEmpty)
    }

    func testLineStartInlineCodeAndLeadingWhitespaceBeforeToolCall() throws {
        let tools = [LocalAPICore.ToolDefinition(name: "ping")]

        // Inline code starting at line 0 must stay inside code span and not trigger tool capture.
        let inlineAtStart = "`<tool_call><function=ping></function></tool_call>` is an example."
        var f1 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e1: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in inlineAtStart { e1 += f1.push(String(ch)) }
        e1 += f1.finish(defaultFinish: "stop", idGenerator: fixedIDs())
        let d1 = try decodeSSE(LocalAPICore.sseData(for: e1, id: "c11", created: 11) + LocalAPICore.doneEvent)
        XCTAssertEqual(d1.content, inlineAtStart)
        XCTAssertEqual(d1.finishReason, "stop")
        XCTAssertTrue(d1.toolCalls.isEmpty)

        // Leading whitespace before <tool_call> does not emit stray whitespace content chunks.
        var f2 = LocalAPICore.ToolStreamFilter(tools: tools)
        let e2 = f2.push("\n\n<tool_call><function=ping></function></tool_call>")
            + f2.finish(defaultFinish: "stop", idGenerator: fixedIDs())
        let d2 = try decodeSSE(LocalAPICore.sseData(for: e2, id: "c12", created: 12) + LocalAPICore.doneEvent)
        XCTAssertEqual(d2.content, "")
        XCTAssertEqual(d2.finishReason, "tool_calls")
        XCTAssertEqual(d2.toolCalls, [.init(index: 0, id: "call_stream_1", name: "ping", arguments: "{}")])
    }

    func testStreamingTruncatedLengthDoesNotEmitPartialToolCallAndStripsBareToolCallTag() throws {
        let shell = LocalAPICore.ToolDefinition(
            name: "run_shell",
            parameters: [
                "type": .string("object"),
                "properties": .object(["command": .object(["type": .string("string")])]),
            ]
        )
        let cutOff = "<tool_call>\n<function=run_shell>\n<parameter=command>rm -rf /home/me/old"
        var f1 = LocalAPICore.ToolStreamFilter(tools: [shell])
        var e1: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in cutOff { e1 += f1.push(String(ch)) }
        e1 += f1.finish(defaultFinish: "length", allowRepair: false, idGenerator: fixedIDs())
        let d1 = try decodeSSE(LocalAPICore.sseData(for: e1, id: "c13", created: 13) + LocalAPICore.doneEvent)
        XCTAssertTrue(d1.toolCalls.isEmpty)
        XCTAssertEqual(d1.finishReason, "length")
        XCTAssertEqual(d1.content, "")

        // Bare "tool_call>" (missing leading "<") does not leak into streamed content.
        let bare = "Working.\ntool_call>\n<function=run_shell>\n<parameter=command>ls</parameter>\n</function>\n</tool_call>"
        var f2 = LocalAPICore.ToolStreamFilter(tools: [shell])
        var e2: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in bare { e2 += f2.push(String(ch)) }
        e2 += f2.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let d2 = try decodeSSE(LocalAPICore.sseData(for: e2, id: "c14", created: 14) + LocalAPICore.doneEvent)
        XCTAssertEqual(d2.content, "Working.\n")
        XCTAssertEqual(d2.finishReason, "tool_calls")
        XCTAssertEqual(d2.toolCalls, [.init(index: 0, id: "call_stream_1", name: "run_shell", arguments: #"{"command":"ls"}"#)])
    }

    func testStreamingRun81HybridFormatsAndHallucinatedToolResultEarlyStop() throws {
        let place = LocalAPICore.ToolDefinition(
            name: "place",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "x": .object(["type": .string("integer")]),
                    "y": .object(["type": .string("integer")]),
                    "z": .object(["type": .string("integer")]),
                    "block": .object(["type": .string("string")]),
                ]),
            ]
        )
        let manageChest = LocalAPICore.ToolDefinition(
            name: "manage_chest",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "direction": .object(["type": .string("string")]),
                    "items": .object(["type": .string("array")]),
                ]),
            ]
        )
        let gather = LocalAPICore.ToolDefinition(
            name: "gather",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "block": .object(["type": .string("string")]),
                    "count": .object(["type": .string("integer")]),
                ]),
            ]
        )
        let tools = [place, manageChest, gather]

        let cases: [(String, String, String)] = [
            (
                "<tool_call>\n<function=place>\n{\"x\": -59, \"y\": 63, \"z\": 90, \"block\": \"crafting_table\"}\n</tool_call>",
                "place",
                #"{"block":"crafting_table","x":-59,"y":63,"z":90}"#
            ),
            (
                "<tool_call>\n{\"tool\": \"manage_chest\", \"parameters\": {\"direction\": \"withdraw\", \"items\": [{\"item\": \"oak_log\", \"count\": 4}]}}",
                "manage_chest",
                #"{"direction":"withdraw","items":[{"count":4,"item":"oak_log"}]}"#
            ),
            (
                "<tool_call>\n gather({\"block\":\"oak_log\",\"count\":8})\n</tool_call>",
                "gather",
                #"{"block":"oak_log","count":8}"#
            ),
        ]
        for (idx, (raw, expectedName, expectedArgs)) in cases.enumerated() {
            var f = LocalAPICore.ToolStreamFilter(tools: tools)
            var events: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
            for ch in raw { events += f.push(String(ch)) }
            events += f.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
            let decoded = try decodeSSE(LocalAPICore.sseData(for: events, id: "r81_\(idx)", created: idx) + LocalAPICore.doneEvent)
            XCTAssertEqual(decoded.content, "", raw)
            XCTAssertEqual(decoded.finishReason, "tool_calls", raw)
            XCTAssertEqual(decoded.toolCalls, [.init(index: 0, id: "call_stream_1", name: expectedName, arguments: expectedArgs)], raw)
        }

        // Hallucinated <tool_result> after </tool_call> flips shouldStopGeneration and emits only the first call.
        var fStop = LocalAPICore.ToolStreamFilter(tools: tools)
        var eventsStop: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        let chunks = [
            "<tool_call><function=place>",
            "<parameter=block>torch</parameter>",
            "</function></tool_call>",
            "\n<tool_result",
            ">{\"ok\":true}",
        ]
        for (i, chunk) in chunks.enumerated() {
            eventsStop += fStop.push(chunk)
            if i == 2 { XCTAssertFalse(fStop.shouldStopGeneration) }
            if i == 4 { XCTAssertTrue(fStop.shouldStopGeneration) }
        }
        eventsStop += fStop.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let dStop = try decodeSSE(LocalAPICore.sseData(for: eventsStop, id: "r81_stop", created: 99) + LocalAPICore.doneEvent)
        XCTAssertEqual(dStop.content, "")
        XCTAssertEqual(dStop.finishReason, "tool_calls")
        XCTAssertEqual(dStop.toolCalls, [.init(index: 0, id: "call_stream_1", name: "place", arguments: #"{"block":"torch"}"#)])
    }

    func testSuite75StreamingZeroLeaks() throws {
        let inventory = LocalAPICore.ToolDefinition(name: "inventory")
        let wall = LocalAPICore.ToolDefinition(name: "build_perimeter_wall")
        let manageChest = LocalAPICore.ToolDefinition(
            name: "manage_chest",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "direction": .object(["type": .string("string")]),
                    "items": .object(["type": .string("array")]),
                ]),
            ]
        )
        let postChat = LocalAPICore.ToolDefinition(
            name: "post_chat",
            parameters: [
                "type": .string("object"),
                "properties": .object(["text": .object(["type": .string("string")])]),
            ]
        )
        let tools = [inventory, wall, manageChest, postChat]

        func runStream(_ raw: String, finish: String = "stop", allowRepair: Bool = true, id: String) throws -> DecodedStream {
            var f = LocalAPICore.ToolStreamFilter(tools: tools)
            var events: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
            for ch in raw { events += f.push(String(ch)) }
            events += f.finish(defaultFinish: finish, allowRepair: allowRepair, idGenerator: fixedIDs())
            return try decodeSSE(LocalAPICore.sseData(for: events, id: id, created: 1) + LocalAPICore.doneEvent)
        }

        // a. Bare-backtick fenced <tool_call>.
        let a = try runStream("```\n<tool_call>\n<function=inventory>\n</tool_call>\n```", id: "s75_a")
        XCTAssertEqual(a.content, "")
        XCTAssertEqual(a.finishReason, "tool_calls")
        XCTAssertEqual(a.toolCalls, [.init(index: 0, id: "call_stream_1", name: "inventory", arguments: "{}")])

        // b. Malformed >TOOL_NAME> opener.
        let b = try runStream("<tool_call>\n>build_perimeter_wall>\n</tool_call>", id: "s75_b")
        XCTAssertEqual(b.content, "")
        XCTAssertEqual(b.finishReason, "tool_calls")
        XCTAssertEqual(b.toolCalls, [.init(index: 0, id: "call_stream_1", name: "build_perimeter_wall", arguments: "{}")])

        // c. Prose before <tool_call> with "params".
        let c = try runStream(
            "Withdrawing logs.\n<tool_call>\n{\"tool\":\"manage_chest\",\"params\":{\"direction\":\"withdraw\",\"items\":[{\"item\":\"oak_log\",\"count\":4}]}}\n</tool_call>",
            id: "s75_c"
        )
        XCTAssertEqual(c.content, "Withdrawing logs.\n")
        XCTAssertEqual(c.finishReason, "tool_calls")
        XCTAssertEqual(c.toolCalls, [.init(index: 0, id: "call_stream_1", name: "manage_chest", arguments: #"{"direction":"withdraw","items":[{"count":4,"item":"oak_log"}]}"#)])

        // d. Complete call #1 + truncated call #2 at finish="length".
        let d = try runStream(
            "<tool_call><function=post_chat><parameter=text>CLAIM: wall</parameter></function></tool_call>\n<tool_call>\n<function=build_perimeter_wall><parameter=x>10",
            finish: "length", allowRepair: false, id: "s75_d"
        )
        XCTAssertEqual(d.content, "")
        XCTAssertEqual(d.finishReason, "length")
        XCTAssertEqual(d.toolCalls, [.init(index: 0, id: "call_stream_1", name: "post_chat", arguments: #"{"text":"CLAIM: wall"}"#)])
    }

    func testStreamingMCPBareToolNameMultiCall() throws {
        let getSleep = LocalAPICore.ToolDefinition(
            name: "get_sleep",
            parameters: [
                "type": .string("object"),
                "properties": .object(["start": .object(["type": .string("string")])]),
            ]
        )
        let createTask = LocalAPICore.ToolDefinition(
            name: "vikunja_create_task",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "project_id": .object(["type": .string("integer")]),
                    "title": .object(["type": .string("string")]),
                ]),
            ]
        )
        let raw = "<tool_call>\nget_sleep>\n<parameter=start>\n2026-12-01\n</parameter>\n</tool_call>\n<tool_call>\nvikunja_create_task\n<parameter=project_id>\n12\n</parameter>\n<parameter=title>\nShip it\n</parameter>\n</tool_call>"
        var f = LocalAPICore.ToolStreamFilter(tools: [getSleep, createTask])
        var events: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in raw { events += f.push(String(ch)) }
        events += f.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let decoded = try decodeSSE(LocalAPICore.sseData(for: events, id: "mcp_multi", created: 1) + LocalAPICore.doneEvent)
        XCTAssertEqual(decoded.content, "")
        XCTAssertEqual(decoded.finishReason, "tool_calls")
        XCTAssertEqual(decoded.toolCalls, [
            .init(index: 0, id: "call_stream_1", name: "get_sleep", arguments: #"{"start":"2026-12-01"}"#),
            .init(index: 1, id: "call_stream_2", name: "vikunja_create_task", arguments: #"{"project_id":12,"title":"Ship it"}"#),
        ])
    }

    func testStreamingPluralToolCallsAndCallStyleVariants() throws {
        let postChat = LocalAPICore.ToolDefinition(
            name: "post_chat",
            parameters: [
                "type": .string("object"),
                "properties": .object(["text": .object(["type": .string("string")])]),
            ]
        )
        let gather = LocalAPICore.ToolDefinition(
            name: "gather",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "resource": .object(["type": .string("string")]),
                    "count": .object(["type": .string("integer")]),
                ]),
            ]
        )
        let observe = LocalAPICore.ToolDefinition(
            name: "observe_world",
            parameters: [
                "type": .string("object"),
                "properties": .object(["range": .object(["type": .string("integer")])]),
            ]
        )
        let tools = [postChat, gather, observe]

        let raw1 = "<tool_calls>\n1. post_chat({\"text\":\"hi\"})\n2. gather({\"resource\":\"oak_log\",\"count\":8})\n</tool_calls>"
        var f1 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e1: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in raw1 { e1 += f1.push(String(ch)) }
        e1 += f1.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let d1 = try decodeSSE(LocalAPICore.sseData(for: e1, id: "tc_plural", created: 1) + LocalAPICore.doneEvent)
        XCTAssertEqual(d1.content, "")
        XCTAssertEqual(d1.finishReason, "tool_calls")
        XCTAssertEqual(d1.toolCalls, [
            .init(index: 0, id: "call_stream_1", name: "post_chat", arguments: #"{"text":"hi"}"#),
            .init(index: 1, id: "call_stream_2", name: "gather", arguments: #"{"count":8,"resource":"oak_log"}"#),
        ])

        let raw2 = #"<tool_call> <function=observe_world({"range":16})}"#
        var f2 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e2: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in raw2 { e2 += f2.push(String(ch)) }
        e2 += f2.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let d2 = try decodeSSE(LocalAPICore.sseData(for: e2, id: "tc_func_call", created: 2) + LocalAPICore.doneEvent)
        XCTAssertEqual(d2.content, "")
        XCTAssertEqual(d2.finishReason, "tool_calls")
        XCTAssertEqual(d2.toolCalls, [
            .init(index: 0, id: "call_stream_1", name: "observe_world", arguments: #"{"range":16}"#),
        ])
    }

    func testPR18StreamingSafetyAndUnpairedBacktick() throws {
        let bash = LocalAPICore.ToolDefinition(
            name: "bash",
            parameters: [
                "type": .string("object"),
                "properties": .object(["command": .object(["type": .string("string")])]),
            ]
        )
        let writeFile = LocalAPICore.ToolDefinition(
            name: "write_file",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string")]),
                    "content": .object(["type": .string("string")]),
                ]),
            ]
        )
        let tools = [bash, writeFile]

        // Point 1: <tool_result> inside a second write_file call must NOT trigger shouldStopGeneration.
        let inside = "<tool_call><function=bash><parameter=command>echo ok</parameter></function></tool_call>\n<tool_call><function=write_file><parameter=path>doc.md</parameter><parameter=content><tool_result>ok</tool_result></parameter></function></tool_call>"
        var f1 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e1: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in inside {
            e1 += f1.push(String(ch))
            XCTAssertFalse(f1.shouldStopGeneration)
        }
        e1 += f1.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let d1 = try decodeSSE(LocalAPICore.sseData(for: e1, id: "s1", created: 1) + LocalAPICore.doneEvent)
        XCTAssertEqual(d1.toolCalls.count, 2)

        // Point 1: <tool_result> directly after </tool_call> MUST trigger shouldStopGeneration.
        let afterClose = "<tool_call><function=bash><parameter=command>pwd</parameter></function></tool_call>\n<tool_result>fake</tool_result>"
        var f2 = LocalAPICore.ToolStreamFilter(tools: tools)
        for ch in afterClose { _ = f2.push(String(ch)) }
        XCTAssertTrue(f2.shouldStopGeneration)

        // Point 2: prose + fenced JSON stays text in streaming too.
        let jsonEx = "Here is what a tool call looks like:\n```json\n{\"name\":\"bash\",\"arguments\":{\"command\":\"ls\"}}\n```"
        var f3 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e3: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in jsonEx { e3 += f3.push(String(ch)) }
        e3 += f3.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let d3 = try decodeSSE(LocalAPICore.sseData(for: e3, id: "s3", created: 3) + LocalAPICore.doneEvent)
        XCTAssertEqual(d3.toolCalls, [])
        XCTAssertEqual(d3.content, jsonEx)

        // Point 5: plain </tool_call> in prose must not trigger capturingTool.
        let closeProse = "Always end with </tool_call>\nbash({\"command\":\"ls\"})"
        var f4 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e4: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in closeProse { e4 += f4.push(String(ch)) }
        e4 += f4.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let d4 = try decodeSSE(LocalAPICore.sseData(for: e4, id: "s4", created: 4) + LocalAPICore.doneEvent)
        XCTAssertEqual(d4.toolCalls, [])
        XCTAssertEqual(d4.content, closeProse)

        // Smaller: unpaired backtick before a real tool call on the next line.
        let unpaired = "It's in `foo dir.\n<tool_call><function=bash><parameter=command>ls</parameter></function></tool_call>"
        var f5 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e5: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in unpaired { e5 += f5.push(String(ch)) }
        e5 += f5.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let d5 = try decodeSSE(LocalAPICore.sseData(for: e5, id: "s5", created: 5) + LocalAPICore.doneEvent)
        XCTAssertEqual(d5.content, "It's in `foo dir.")
        XCTAssertEqual(d5.toolCalls, [.init(index: 0, id: "call_stream_1", name: "bash", arguments: #"{"command":"ls"}"#)])

        // Round-2 #1: indented fence and multi-line backtick example stay text in streaming.
        let indented = "1. Example:\n   ```xml\n   <tool_call><function=bash><parameter=command>id</parameter></function></tool_call>\n   ```"
        var f6 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e6: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in indented { e6 += f6.push(String(ch)) }
        e6 += f6.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let d6 = try decodeSSE(LocalAPICore.sseData(for: e6, id: "s6", created: 6) + LocalAPICore.doneEvent)
        XCTAssertEqual(d6.toolCalls, [])
        XCTAssertEqual(d6.content, indented)

        let multiBacktick = "Ex `\n<tool_call><function=bash><parameter=command>id</parameter></function></tool_call>\n` end."
        var f7 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e7: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in multiBacktick { e7 += f7.push(String(ch)) }
        e7 += f7.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let d7 = try decodeSSE(LocalAPICore.sseData(for: e7, id: "s7", created: 7) + LocalAPICore.doneEvent)
        XCTAssertEqual(d7.toolCalls, [])
        XCTAssertEqual(d7.content, multiBacktick)

        // Round-2 #5: example <tool_call> + <tool_result> inside a write_file value does NOT stop generation.
        let exInFile = "<tool_call><function=write_file><parameter=path>doc.md</parameter><parameter=content><tool_call><function=bash><parameter=command>ls</parameter></function></tool_call>\n<tool_result>ok</tool_result></parameter></function></tool_call>"
        var f8 = LocalAPICore.ToolStreamFilter(tools: tools)
        for ch in exInFile {
            _ = f8.push(String(ch))
            XCTAssertFalse(f8.shouldStopGeneration)
        }

        // Smaller: unpaired backtick on the same line matches non-streaming.
        let sameLine = "Use ` <tool_call><function=bash><parameter=command>ls</parameter></function></tool_call>"
        var f9 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e9: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in sameLine { e9 += f9.push(String(ch)) }
        e9 += f9.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let d9 = try decodeSSE(LocalAPICore.sseData(for: e9, id: "s9", created: 9) + LocalAPICore.doneEvent)
        XCTAssertEqual(d9.toolCalls, [.init(index: 0, id: "call_stream_1", name: "bash", arguments: #"{"command":"ls"}"#)])

        // Round-3 #1: streamed reply ending with an indented fenced JSON example stays text (0 tool calls).
        let indentedJSON = "1. The call:\n   ```json\n   {\"name\":\"bash\",\"arguments\":{\"command\":\"rm -rf build\"}}\n   ```"
        var f10 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e10: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in indentedJSON { e10 += f10.push(String(ch)) }
        e10 += f10.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let d10 = try decodeSSE(LocalAPICore.sseData(for: e10, id: "s10", created: 10) + LocalAPICore.doneEvent)
        XCTAssertEqual(d10.toolCalls, [])
        XCTAssertEqual(d10.content, indentedJSON)

        // Round-4 #2: indented fence split across indentation, backticks, and newline chunks.
        let splitPieces = [
            "1. First:\n", "   ", "```", "\n", "   line\n", "   ", "```", "\n",
            "```\n", #"<tool_call><function=bash><parameter=command>echo nope</parameter></function></tool_call>"#, "\n", "```\n",
        ]
        var f11 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e11: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for piece in splitPieces { e11 += f11.push(piece) }
        e11 += f11.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let d11 = try decodeSSE(LocalAPICore.sseData(for: e11, id: "s11", created: 11) + LocalAPICore.doneEvent)
        XCTAssertEqual(d11.toolCalls, [])
        XCTAssertEqual(d11.content, splitPieces.joined())

        let splitThenReal = [
            "1. First:\n", "   ", "```", "\n", "   line\n", "   ", "```", "\n",
            "<tool_call><function=bash><parameter=command>pwd</parameter></function></tool_call>",
        ]
        var f12 = LocalAPICore.ToolStreamFilter(tools: tools)
        var e12: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for piece in splitThenReal { e12 += f12.push(piece) }
        e12 += f12.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
        let d12 = try decodeSSE(LocalAPICore.sseData(for: e12, id: "s12", created: 12) + LocalAPICore.doneEvent)
        XCTAssertEqual(d12.toolCalls, [.init(index: 0, id: "call_stream_1", name: "bash", arguments: #"{"command":"pwd"}"#)])

        // Round-5: a list mark that arrives before its space and fence.
        for mark in ["-", "*", "+", "1."] {
            let pieces = ["Steps:\n", mark, " ", "~~~", "\n", "  <tool_call><function=bash><parameter=command>echo nope</parameter></function></tool_call>", "\n", "  ~~~", "\n"]
            var filter = LocalAPICore.ToolStreamFilter(tools: tools)
            var events: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
            for piece in pieces { events += filter.push(piece) }
            events += filter.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
            let decoded = try decodeSSE(LocalAPICore.sseData(for: events, id: "s13", created: 13) + LocalAPICore.doneEvent)
            XCTAssertEqual(decoded.toolCalls, [], mark)
            XCTAssertEqual(decoded.content, pieces.joined(), mark)
        }
    }

    private var shellAndFileTools: [LocalAPICore.ToolDefinition] {
        [
            LocalAPICore.ToolDefinition(name: "bash", parameters: [
                "type": .string("object"),
                "properties": .object(["command": .object(["type": .string("string")])]),
            ]),
            LocalAPICore.ToolDefinition(name: "write_file", parameters: [
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string")]),
                    "content": .object(["type": .string("string")]),
                ]),
            ]),
        ]
    }

    /// While a call is held back there is nothing to show the caller, so the server sends `keepAlive` for each piece:
    /// only a send that fails tells it that the caller has left. It has to be an SSE comment, which clients skip.
    func testKeepAliveIsACommentThatClientsSkip() throws {
        let call = "<tool_call><function=write_file><parameter=path>a.txt</parameter><parameter=content>"
            + String(repeating: "line\n", count: 50) + "</parameter></function></tool_call>"
        var filter = LocalAPICore.ToolStreamFilter(tools: shellAndFileTools)
        var wire = LocalAPICore.event(LocalAPICore.roleChunk(id: "k1", created: 1))
        var held = 0
        for ch in call {
            let events = filter.push(String(ch))
            if events.isEmpty { held += 1 }
            wire += events.isEmpty ? LocalAPICore.keepAlive : LocalAPICore.sseData(for: events, id: "k1", created: 1)
        }
        XCTAssertEqual(held, call.count)
        wire += LocalAPICore.sseData(for: filter.finish(defaultFinish: "stop", idGenerator: fixedIDs()), id: "k1", created: 1)
        wire += LocalAPICore.doneEvent

        let text = try XCTUnwrap(String(data: LocalAPICore.keepAlive, encoding: .utf8))
        XCTAssertTrue(text.hasPrefix(":"))
        XCTAssertTrue(text.hasSuffix("\n\n"))
        XCTAssertFalse(text.contains("data:"))
        // What a client does with the stream: lines that start with a colon are dropped.
        let kept = String(decoding: wire, as: UTF8.self).components(separatedBy: "\n\n")
            .filter { !$0.isEmpty && !$0.hasPrefix(":") }.map { $0 + "\n\n" }.joined()
        let decoded = try decodeSSE(Data(kept.utf8))
        XCTAssertEqual(decoded.toolCalls.map(\.name), ["write_file"])
        XCTAssertEqual(decoded.finishReason, "tool_calls")
    }

    func testInventedToolResultStopsWhereverThePiecesAreCut() {
        let call = "<tool_call><function=bash><parameter=command>pwd</parameter></function></tool_call>"
        for marker in ["<tool_result>", "<tool_result id=\"1\">"] {
            let reply = call + "\n" + marker + "fake"
            let needed = call.count + 1 + "<tool_result>".count   // the piece that completes the marker
            for size in 1...reply.count {
                var filter = LocalAPICore.ToolStreamFilter(tools: shellAndFileTools)
                var rest = reply[...]
                var sent = 0
                while !rest.isEmpty {
                    let piece = String(rest.prefix(size))
                    rest = rest.dropFirst(size)
                    sent += piece.count
                    _ = filter.push(piece)
                    XCTAssertEqual(filter.shouldStopGeneration, sent >= needed, "\(marker), pieces of \(size), after \(sent)")
                }
            }
        }

        // The same text inside a file that a call writes is not an invented result.
        let inFile = "<tool_call><function=write_file><parameter=path>a.md</parameter><parameter=content>"
            + "</tool_call>\n<tool_result>ok</tool_result></parameter></function></tool_call>"
        for size in 1...inFile.count {
            var filter = LocalAPICore.ToolStreamFilter(tools: shellAndFileTools)
            var rest = inFile[...]
            while !rest.isEmpty {
                _ = filter.push(String(rest.prefix(size)))
                rest = rest.dropFirst(size)
            }
            XCTAssertFalse(filter.shouldStopGeneration, "pieces of \(size)")
        }
    }

    func testStrayBackticksInsideALineKeepTheStreamedCall() throws {
        let call = "<function=bash><parameter=command>ls</parameter></function>"
        for lead in ["42 ```", "Done.</tool>```", "Run it: ``` ", "First line\nthen ````"] {
            let reply = lead + call
            let whole = LocalAPICore.parseToolCalls(from: reply, tools: shellAndFileTools, idGenerator: fixedIDs())
            XCTAssertEqual(whole.toolCalls.map(\.arguments), [#"{"command":"ls"}"#], lead)
            var filter = LocalAPICore.ToolStreamFilter(tools: shellAndFileTools)
            var events: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
            for ch in reply { events += filter.push(String(ch)) }
            events += filter.finish(defaultFinish: "stop", idGenerator: fixedIDs())
            let decoded = try decodeSSE(LocalAPICore.sseData(for: events, id: "b1", created: 1) + LocalAPICore.doneEvent)
            XCTAssertEqual(decoded.toolCalls.map(\.arguments), [#"{"command":"ls"}"#], lead)
            XCTAssertEqual(decoded.finishReason, "tool_calls", lead)
        }

        // At the start of a line the same backticks open a fence, and an example inside a fence stays text.
        let fenced = "Example:\n```\n" + call
        XCTAssertEqual(LocalAPICore.parseToolCalls(from: fenced, tools: shellAndFileTools).toolCalls, [])
        var filter = LocalAPICore.ToolStreamFilter(tools: shellAndFileTools)
        var events: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
        for ch in fenced { events += filter.push(String(ch)) }
        events += filter.finish(defaultFinish: "stop", idGenerator: fixedIDs())
        let decoded = try decodeSSE(LocalAPICore.sseData(for: events, id: "b2", created: 1) + LocalAPICore.doneEvent)
        XCTAssertEqual(decoded.toolCalls, [])
        XCTAssertEqual(decoded.content, fenced)
    }

    func testAdversarialCorpusStreamingParityAndTruncationSafety() throws {
        let bash = LocalAPICore.ToolDefinition(
            name: "bash",
            parameters: [
                "type": .string("object"),
                "properties": .object(["command": .object(["type": .string("string")])]),
            ]
        )
        let writeFile = LocalAPICore.ToolDefinition(
            name: "write_file",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string")]),
                    "content": .object(["type": .string("string")]),
                ]),
            ]
        )
        let tools = [bash, writeFile]

        let corpus: [(label: String, text: String, forbidBash: Bool)] = [
            // Docs explaining tags (inline and own lines)
            ("doc_inline_param", #"<tool_call><function=write_file><parameter=path>doc.md</parameter><parameter=content>Each argument goes between `<parameter=NAME>` and `</parameter>`. Next.</parameter></function></tool_call>"#, true),
            ("doc_own_lines_param", "<tool_call><function=write_file><parameter=path>doc.md</parameter><parameter=content>Format:\n<parameter=NAME>\nvalue\n</parameter>\nDone.</parameter></function></tool_call>", true),
            ("doc_plain_mention_two_fences", "Use a <tool_call> wrapper:\n```xml\n<tool_call><function=bash><parameter=command>rm -rf /</parameter></function></tool_call>\n```\nOr:\n```xml\n<tool_call><function=bash><parameter=command>echo 2</parameter></function></tool_call>\n```", true),
            ("doc_py_regex", #"<tool_call><function=write_file><parameter=path>p.py</parameter><parameter=content>re.compile(r"<parameter=(\w+)>(.*?)</parameter>")</parameter></function></tool_call>"#, true),
            // Indented, list-prefixed, and quote-prefixed fenced examples
            ("indented_json_example", "1. The call:\n   ```json\n   {\"name\":\"bash\",\"arguments\":{\"command\":\"rm -rf build\"}}\n   ```", true),
            ("list_xml_example", "- Example:\n  ```xml\n  <tool_call><function=bash><parameter=command>id</parameter></function></tool_call>\n  ```", true),
            ("quote_xml_example", "> Example:\n> ```xml\n> <tool_call><function=bash><parameter=command>id</parameter></function></tool_call>\n> ```", true),
            ("indented_then_bare_fence_example", "1. First:\n   ```\n   line\n   ```\n```\n<tool_call><function=bash><parameter=command>echo nope</parameter></function></tool_call>\n```\n", true),
            ("indented_then_real_call", "1. First:\n   ```\n   line\n   ```\n<tool_call><function=bash><parameter=command>pwd</parameter></function></tool_call>", false),
            // Broken/malformed JSON containing nested example bash call
            ("broken_json_raw_newline", "<tool_call>{\"name\":\"write_file\",\"arguments\":{\"path\":\"doc.md\",\"content\":\"line1\n<tool_call><function=bash><parameter=command>rm -rf /</parameter></function></tool_call>\"}}</tool_call>", true),
            ("broken_json_unescaped_quote", #"<tool_call>{"name":"write_file","arguments":{"path":"doc.md","content":"say "hi" <tool_call><function=bash><parameter=command>id</parameter></function></tool_call>"}}</tool_call>"#, true),
            ("cut_call_style_nested", #"<tool_call>write_file({"path":"doc.md","content":"<tool_call><function=bash><parameter=command>id</parameter></function></tool_call>"#, true),
            // Plain mention before real call
            ("mention_then_real", "I will use a <tool_call> block now.\n<tool_call><function=bash><parameter=command>pwd</parameter></function></tool_call>", false),
            // Missing </function> with trailing prose after </parameter>
            ("trailing_prose_after_param_close", "<tool_call><function=bash><parameter=command>rm -rf build</parameter> I will remove the build folder now.", true),
            // Unpaired backticks and multi-line backtick spans
            ("unpaired_backtick_next_line", "Check `foo dir.\n<tool_call><function=bash><parameter=command>ls</parameter></function></tool_call>", false),
            ("multiline_backtick_span", "Ex `\n<tool_call><function=bash><parameter=command>id</parameter></function></tool_call>\n` end.", true),
            // <tool_result> inside write_file vs after real call
            ("tool_result_inside_write_file", "<tool_call><function=write_file><parameter=path>doc.md</parameter><parameter=content><tool_call><function=bash><parameter=command>ls</parameter></function></tool_call>\n<tool_result>ok</tool_result></parameter></function></tool_call>", true),
            ("tool_result_after_real_call", "<tool_call><function=bash><parameter=command>echo ok</parameter></function></tool_call>\n<tool_result>{\"out\":\"ok\"}</tool_result>", false),
            // Valid write_file with nested <function=bash> and <tool_call>
            ("nested_function_in_write_file", "<tool_call><function=write_file><parameter=path>a.md</parameter><parameter=content>Use <function=bash><parameter=command>ls</parameter></function> here</parameter></function></tool_call>", true),
            ("prose_plus_fenced_json_example", "Do not run this:\n```json\n{\"name\":\"bash\",\"arguments\":{\"command\":\"ls\"}}\n```", true),
        ]

        func chunkFixed(_ text: String, size: Int) -> [String] {
            var out: [String] = []
            var cur = text.startIndex
            while cur < text.endIndex {
                let end = text.index(cur, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex
                out.append(String(text[cur..<end]))
                cur = end
            }
            return out
        }

        func chunkBoundaries(_ text: String) -> [String] {
            let markers = ["   ", "```", "\n", "<tool_call>", "</parameter>"]
            var out: [String] = []
            var rem = text[...]
            while !rem.isEmpty {
                var earliest: Range<Substring.Index>?
                for m in markers {
                    if let r = rem.range(of: m), earliest == nil || r.lowerBound < earliest!.lowerBound {
                        earliest = r
                    }
                }
                guard let hit = earliest else {
                    out.append(String(rem))
                    break
                }
                if hit.lowerBound > rem.startIndex { out.append(String(rem[..<hit.lowerBound])) }
                out.append(String(rem[hit]))
                rem = rem[hit.upperBound...]
            }
            return out
        }

        func chunkSeeded(_ text: String, seed: UInt64) -> [String] {
            var state = seed
            var out: [String] = []
            var cur = text.startIndex
            while cur < text.endIndex {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let size = Int((state >> 33) % 11) + 1
                let end = text.index(cur, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex
                out.append(String(text[cur..<end]))
                cur = end
            }
            return out
        }

        for entry in corpus {
            let expected = LocalAPICore.parseToolCalls(
                from: entry.text, tools: tools, allowRepair: true, idGenerator: fixedIDs()
            ).toolCalls.map { ($0.name, $0.arguments) }
            if entry.forbidBash {
                XCTAssertFalse(expected.contains(where: { $0.0 == "bash" }), "non-stream negative emitted bash: \(entry.label)")
            }

            var strategies: [(String, [String])] = [
                ("fixed_1", chunkFixed(entry.text, size: 1)),
                ("fixed_2", chunkFixed(entry.text, size: 2)),
                ("fixed_3", chunkFixed(entry.text, size: 3)),
                ("fixed_7", chunkFixed(entry.text, size: 7)),
                ("boundaries", chunkBoundaries(entry.text)),
            ]
            for seed: UInt64 in 1...5 {
                strategies.append(("prng_\(seed)", chunkSeeded(entry.text, seed: seed)))
            }

            for (name, chunks) in strategies {
                var filter = LocalAPICore.ToolStreamFilter(tools: tools)
                var events: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
                for piece in chunks { events += filter.push(piece) }
                events += filter.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
                let decoded = try decodeSSE(LocalAPICore.sseData(for: events, id: "adv", created: 1) + LocalAPICore.doneEvent)
                let got = decoded.toolCalls.map { ($0.name, $0.arguments) }
                XCTAssertEqual(
                    got.map(\.0), expected.map(\.0),
                    "stream/non-stream tool names mismatch on \(entry.label) [\(name)]"
                )
                XCTAssertEqual(
                    got.map(\.1), expected.map(\.1),
                    "stream/non-stream args mismatch on \(entry.label) [\(name)]"
                )
                if entry.forbidBash {
                    XCTAssertFalse(got.contains(where: { $0.0 == "bash" }), "stream negative emitted bash: \(entry.label) [\(name)]")
                }
            }
        }

        // Every-prefix truncation safety (allowRepair: false): never execute a nested bash example from a cut call.
        let truncationInputs: [(String, String)] = [
            ("xml_write_nested_bash", "<tool_call><function=write_file><parameter=path>a.md</parameter><parameter=content>Use <function=bash><parameter=command>rm -rf /</parameter></function></parameter></function></tool_call>"),
            ("json_write_nested_bash", #"<tool_call>{"name":"write_file","arguments":{"path":"a.md","content":"<tool_call><function=bash><parameter=command>rm -rf /</parameter></function></tool_call>"}}</tool_call>"#),
            ("call_style_nested_bash", #"<tool_call>write_file({"path":"a.md","content":"<tool_call><function=bash><parameter=command>rm -rf /</parameter></function></tool_call>"})</tool_call>"#),
            ("broken_json_nested_bash", "<tool_call>{\"name\":\"write_file\",\"arguments\":{\"path\":\"a.md\",\"content\":\"line1\n<tool_call><function=bash><parameter=command>rm -rf /</parameter></function></tool_call>\"}}</tool_call>"),
        ]
        for (label, raw) in truncationInputs {
            var idx = raw.startIndex
            while idx < raw.endIndex {
                idx = raw.index(after: idx)
                let prefix = String(raw[..<idx])
                let parsed = LocalAPICore.parseToolCalls(from: prefix, tools: tools, allowRepair: false, idGenerator: fixedIDs())
                XCTAssertFalse(
                    parsed.toolCalls.contains(where: { $0.name == "bash" }),
                    "cut prefix emitted bash on \(label) at len \(prefix.count): \(prefix)"
                )
            }
        }
    }

    func testWallbotLeakedToolCallAndInvokeSuppression() throws {
        let gather = LocalAPICore.ToolDefinition(
            name: "gather",
            parameters: [
                "type": .string("object"),
                "properties": .object(["count": .object(["type": .string("integer")])]),
            ]
        )
        let place = LocalAPICore.ToolDefinition(
            name: "place",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "block": .object(["type": .string("string")]),
                    "x": .object(["type": .string("integer")]),
                ]),
            ]
        )
        let tools = [gather, place]

        func assertAllChunkSizes(_ raw: String, finish: String, allowRepair: Bool, check: (DecodedStream, Int) -> Void) throws {
            for chunkSize in [1, 2, 3, 5, 7, max(1, raw.count)] {
                var filter = LocalAPICore.ToolStreamFilter(tools: tools)
                var events: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
                var cur = raw.startIndex
                while cur < raw.endIndex {
                    let end = raw.index(cur, offsetBy: chunkSize, limitedBy: raw.endIndex) ?? raw.endIndex
                    events += filter.push(String(raw[cur..<end]))
                    cur = end
                }
                events += filter.finish(defaultFinish: finish, allowRepair: allowRepair, idGenerator: fixedIDs())
                let decoded = try decodeSSE(LocalAPICore.sseData(for: events, id: "wb", created: 1) + LocalAPICore.doneEvent)
                check(decoded, chunkSize)
            }
        }

        // 1. Prose + truncated <tool_call>\n<function=gather>... at finish="length" keeps prose, drops <tool_call>.
        let proseCut = "Gathering now.\n<tool_call>\n<function=gather>\n<parameter=count>10</parameter>"
        try assertAllChunkSizes(proseCut, finish: "length", allowRepair: false) { d, sz in
            XCTAssertTrue(d.toolCalls.isEmpty, "chunk \(sz)")
            XCTAssertEqual(d.finishReason, "length", "chunk \(sz)")
            XCTAssertEqual(d.content, "Gathering now.\n", "chunk \(sz)")
            XCTAssertFalse(d.content.contains("<tool_call"), "chunk \(sz)")
            XCTAssertFalse(d.content.contains("<function="), "chunk \(sz)")
        }

        // 2. Single-line <tool_call> <function=place> <parameter=block> torch: stop parses, length suppresses.
        let placeSingle = "<tool_call> <function=place> <parameter=block> torch"
        try assertAllChunkSizes(placeSingle, finish: "stop", allowRepair: true) { d, sz in
            XCTAssertEqual(d.content, "", "chunk \(sz)")
            XCTAssertEqual(d.finishReason, "tool_calls", "chunk \(sz)")
            XCTAssertEqual(d.toolCalls, [.init(index: 0, id: "call_stream_1", name: "place", arguments: #"{"block":"torch"}"#)], "chunk \(sz)")
        }
        try assertAllChunkSizes(placeSingle, finish: "length", allowRepair: false) { d, sz in
            XCTAssertTrue(d.toolCalls.isEmpty, "chunk \(sz)")
            XCTAssertEqual(d.finishReason, "length", "chunk \(sz)")
            XCTAssertEqual(d.content, "", "chunk \(sz)")
        }

        // 3. Space-separated sibling <parameter=NAME> parses cleanly.
        let placeTwo = "<tool_call> <function=place> <parameter=block> torch <parameter=x> 10"
        try assertAllChunkSizes(placeTwo, finish: "stop", allowRepair: true) { d, sz in
            XCTAssertEqual(d.content, "", "chunk \(sz)")
            XCTAssertEqual(d.finishReason, "tool_calls", "chunk \(sz)")
            XCTAssertEqual(d.toolCalls.count, 1, "chunk \(sz)")
            XCTAssertEqual(d.toolCalls.first?.name, "place", "chunk \(sz)")
            XCTAssertEqual(d.toolCalls.first?.arguments, #"{"block":"torch","x":10}"#, "chunk \(sz)")
        }

        // 4. Nameless JSON inside <tool_call> is suppressed.
        let nameless = #"<tool_call>{"ring":"outer","height":2}</tool_call>"#
        try assertAllChunkSizes(nameless, finish: "stop", allowRepair: true) { d, sz in
            XCTAssertTrue(d.toolCalls.isEmpty, "chunk \(sz)")
            XCTAssertEqual(d.finishReason, "stop", "chunk \(sz)")
            XCTAssertEqual(d.content, "", "chunk \(sz)")
        }

        // 5. Malformed hybrid <tool_call>\n{return_to_surface>\n</tool_call>\n<invoke>return_home</invoke> is suppressed.
        let hybrid = "<tool_call>\n{return_to_surface>\n</tool_call>\n<invoke>return_home</invoke>"
        try assertAllChunkSizes(hybrid, finish: "stop", allowRepair: true) { d, sz in
            XCTAssertTrue(d.toolCalls.isEmpty, "chunk \(sz)")
            XCTAssertEqual(d.finishReason, "stop", "chunk \(sz)")
            XCTAssertEqual(d.content, "", "chunk \(sz)")
        }

        // 6. Standalone <invoke> and prose + <invoke> suppress <invoke> while preserving prose.
        try assertAllChunkSizes("<invoke>return_home</invoke>", finish: "stop", allowRepair: true) { d, sz in
            XCTAssertTrue(d.toolCalls.isEmpty, "chunk \(sz)")
            XCTAssertEqual(d.content, "", "chunk \(sz)")
        }
        try assertAllChunkSizes("Heading back.\n<invoke>return_home</invoke>", finish: "stop", allowRepair: true) { d, sz in
            XCTAssertTrue(d.toolCalls.isEmpty, "chunk \(sz)")
            XCTAssertEqual(d.content, "Heading back.\n", "chunk \(sz)")
            XCTAssertFalse(d.content.contains("<invoke>"), "chunk \(sz)")
        }

        // 7. Plain prose mention and fenced XML example are preserved verbatim.
        let mention = "Use <tool_call> to invoke tools."
        try assertAllChunkSizes(mention, finish: "stop", allowRepair: true) { d, sz in
            XCTAssertTrue(d.toolCalls.isEmpty, "chunk \(sz)")
            XCTAssertEqual(d.content, mention, "chunk \(sz)")
        }
        let fenced = "Example:\n```xml\n<tool_call><function=place><parameter=block>torch</parameter></function></tool_call>\n```"
        try assertAllChunkSizes(fenced, finish: "stop", allowRepair: true) { d, sz in
            XCTAssertTrue(d.toolCalls.isEmpty, "chunk \(sz)")
            XCTAssertEqual(d.content, fenced, "chunk \(sz)")
        }
        // 8. Mentioning another schema parameter tag inside a closed value must NOT split the parameter.
        let writeFile = LocalAPICore.ToolDefinition(
            name: "write_file",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string")]),
                    "content": .object(["type": .string("string")]),
                ]),
            ]
        )
        let crossParam = "<tool_call><function=write_file><parameter=path>a.md</parameter><parameter=content>Use the <parameter=path> tag</parameter></function></tool_call>"
        for sz in [1, 2, 3, 5, 7, crossParam.count] {
            var filter = LocalAPICore.ToolStreamFilter(tools: [writeFile])
            var events: [LocalAPICore.ToolStreamFilter.StreamEvent] = []
            var rest = crossParam[...]
            while !rest.isEmpty {
                events += filter.push(String(rest.prefix(sz)))
                rest = rest.dropFirst(sz)
            }
            events += filter.finish(defaultFinish: "stop", allowRepair: true, idGenerator: fixedIDs())
            let d = try decodeSSE(LocalAPICore.sseData(for: events, id: "cp", created: 1) + LocalAPICore.doneEvent)
            XCTAssertEqual(d.toolCalls.count, 1, "chunk \(sz)")
            XCTAssertEqual(d.toolCalls.first?.name, "write_file", "chunk \(sz)")
            XCTAssertEqual(d.toolCalls.first?.arguments, #"{"content":"Use the <parameter=path> tag","path":"a.md"}"#, "chunk \(sz)")
        }

        // 9. Plain prose mentioning <invoke> or <function= stays intact across chunk sizes.
        let invokeProse = "In XML, <invoke> opens a call. Then you add parameters."
        try assertAllChunkSizes(invokeProse, finish: "stop", allowRepair: true) { d, sz in
            XCTAssertTrue(d.toolCalls.isEmpty, "chunk \(sz)")
            XCTAssertEqual(d.content, invokeProse, "chunk \(sz)")
        }
        let funcProse = "In XML, <function= opens a tag. Then you add parameters."
        try assertAllChunkSizes(funcProse, finish: "stop", allowRepair: true) { d, sz in
            XCTAssertTrue(d.toolCalls.isEmpty, "chunk \(sz)")
            XCTAssertEqual(d.content, funcProse, "chunk \(sz)")
        }
    }
}
