import XCTest
@testable import LocalAPICore

final class LocalAPIToolParsingTests: XCTestCase {
    private func fixedIDs(_ prefix: String = "call_test_") -> () -> String {
        var n = 0
        return {
            n += 1
            return "\(prefix)\(n)"
        }
    }

    private func decodeJSON(_ s: String) throws -> LocalAPICore.JSONValue {
        let obj = try JSONSerialization.jsonObject(with: Data(s.utf8))
        return try XCTUnwrap(LocalAPICore.JSONValue(any: obj))
    }

    private func manageChestTool() throws -> LocalAPICore.ToolDefinition {
        let json = #"""
        {
          "messages": [{"role": "user", "content": "hi"}],
          "tools": [
            {
              "type": "function",
              "function": {
                "name": "manage_chest",
                "description": "Move items into or out of a chest",
                "parameters": {
                  "type": "object",
                  "properties": {
                    "x": {"type": "integer"},
                    "y": {"type": "integer"},
                    "z": {"type": "integer"},
                    "dry_run": {"type": "boolean"},
                    "items": {
                      "type": "array",
                      "items": {
                        "type": "object",
                        "properties": {
                          "item": {"type": "string"},
                          "count": {"type": "integer"}
                        },
                        "required": ["item", "count"]
                      }
                    },
                    "options": {
                      "type": "object",
                      "properties": {
                        "slot": {"type": "integer"},
                        "force": {"type": "boolean"}
                      }
                    },
                    "label": {"type": "string"},
                    "note": {"type": ["string", "null"], "default": null},
                    "ratio": {"type": "number", "default": 0.5}
                  },
                  "required": ["x", "y", "z", "items"]
                }
              }
            }
          ]
        }
        """#
        return try LocalAPICore.chatRequest(Data(json.utf8)).get().tools[0]
    }

    func testNewToolCallIDFormat() {
        let id = LocalAPICore.newToolCallID()
        XCTAssertTrue(id.hasPrefix("call_"))
        XCTAssertEqual(id.count, 29) // "call_" + 24 hex chars
        let hex = id.dropFirst(5)
        XCTAssertTrue(hex.allSatisfy { $0.isHexDigit && ($0.isNumber || $0.isLowercase) })
    }

    func testManageChestXMLFullTypedCoercion() throws {
        let tool = try manageChestTool()
        let reply = """
        <tool_call>
        <function=manage_chest>
        <parameter=x>
        10
        </parameter>
        <parameter=y>
        64
        </parameter>
        <parameter=z>
        -5
        </parameter>
        <parameter=dry_run>
        true
        </parameter>
        <parameter=items>
        [{"item": "cobblestone", "count": "16"}]
        </parameter>
        <parameter=options>
        {"slot": "2", "force": "false"}
        </parameter>
        <parameter=label>
        123
        </parameter>
        <parameter=note>
        null
        </parameter>
        <parameter=ratio>
        0.5
        </parameter>
        </function>
        </tool_call>
        """
        let parsed = LocalAPICore.parseToolCalls(from: reply, tools: [tool], idGenerator: fixedIDs())
        XCTAssertEqual(parsed.text, "")
        XCTAssertEqual(parsed.toolCalls.count, 1)
        let call = parsed.toolCalls[0]
        XCTAssertEqual(call.id, "call_test_1")
        XCTAssertEqual(call.name, "manage_chest")

        let args = try decodeJSON(call.arguments)
        guard case .object(let d) = args else { return XCTFail("Expected object arguments") }
        XCTAssertEqual(d["x"], .int(10))
        XCTAssertEqual(d["y"], .int(64))
        XCTAssertEqual(d["z"], .int(-5))
        XCTAssertEqual(d["dry_run"], .bool(true))
        XCTAssertEqual(d["items"], .array([.object(["item": .string("cobblestone"), "count": .int(16)])]))
        XCTAssertEqual(d["options"], .object(["slot": .int(2), "force": .bool(false)]))
        XCTAssertEqual(d["label"], .string("123")) // String guard: must NOT coerce to Int
        XCTAssertEqual(d["note"], .null)
        XCTAssertEqual(d["ratio"], .double(0.5))
    }

    func testIntegerExponentAndBooleanSynonymsAndStringPreservation() throws {
        let tool = LocalAPICore.ToolDefinition(
            name: "cfg",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "a": .object(["type": .string("integer")]),
                    "b": .object(["type": .string("integer")]),
                    "bad_int": .object(["type": .string("integer")]),
                    "flag_on": .object(["type": .string("boolean")]),
                    "flag_no": .object(["type": .string("boolean")]),
                    "code": .object(["type": .string("string")]),
                    "maybe": .object(["type": .array([.string("string"), .string("null")])]),
                ]),
            ]
        )
        let reply = """
        <function=cfg>
        <parameter=a>10.0</parameter>
        <parameter=b>1e2</parameter>
        <parameter=bad_int>3.14</parameter>
        <parameter=flag_on>yes</parameter>
        <parameter=flag_no>0</parameter>
        <parameter=code>001</parameter>
        <parameter=maybe>007</parameter>
        </function>
        """
        let parsed = LocalAPICore.parseToolCalls(from: reply, tools: [tool], idGenerator: fixedIDs())
        XCTAssertEqual(parsed.toolCalls.count, 1)
        guard case .object(let d) = try decodeJSON(parsed.toolCalls[0].arguments) else { return XCTFail() }
        XCTAssertEqual(d["a"], .int(10))
        XCTAssertEqual(d["b"], .int(100))
        XCTAssertEqual(d["bad_int"], .string("3.14"))
        XCTAssertEqual(d["flag_on"], .bool(true))
        XCTAssertEqual(d["flag_no"], .bool(false))
        XCTAssertEqual(d["code"], .string("001"))
        XCTAssertEqual(d["maybe"], .string("007"))
    }

    func testMultiCallXMLAndMultiCallJSON() throws {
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
        let xmlReply = """
        Heading over.
        <tool_call>
        <function=go_to>
        <parameter=x>42</parameter>
        </function>
        </tool_call>
        <tool_call>
        <function=look_around>
        </function>
        </tool_call>
        """
        let xml = LocalAPICore.parseToolCalls(from: xmlReply, tools: tools, idGenerator: fixedIDs())
        XCTAssertEqual(xml.text, "Heading over.")
        XCTAssertEqual(xml.toolCalls, [
            .init(id: "call_test_1", name: "go_to", arguments: #"{"x":42}"#),
            .init(id: "call_test_2", name: "look_around", arguments: "{}"),
        ])

        let jsonReply = """
        <tool_call>{"name":"go_to","arguments":{"x":"7"}}</tool_call>
        <tool_call>{"name":"look_around","parameters":{}}</tool_call>
        """
        let json = LocalAPICore.parseToolCalls(from: jsonReply, tools: tools, idGenerator: fixedIDs())
        XCTAssertEqual(json.text, "")
        XCTAssertEqual(json.toolCalls, [
            .init(id: "call_test_1", name: "go_to", arguments: #"{"x":7}"#),
            .init(id: "call_test_2", name: "look_around", arguments: "{}"),
        ])
    }

    func testNamesWithDigitsAndHyphensAndZeroArgCall() throws {
        let tools = [
            LocalAPICore.ToolDefinition(
                name: "v2-move_to",
                parameters: [
                    "type": .string("object"),
                    "properties": .object(["x1": .object(["type": .string("integer")])]),
                ]
            ),
            LocalAPICore.ToolDefinition(name: "get-time-2"),
        ]
        let reply = "<function=v2-move_to><parameter=x1>-12</parameter></function><function=get-time-2></function>"
        let parsed = LocalAPICore.parseToolCalls(from: reply, tools: tools, idGenerator: fixedIDs())
        XCTAssertEqual(parsed.toolCalls, [
            .init(id: "call_test_1", name: "v2-move_to", arguments: #"{"x1":-12}"#),
            .init(id: "call_test_2", name: "get-time-2", arguments: "{}"),
        ])
    }

    func testEdgeCasesImplicitCloseEOSLiteralTagsAndIndentation() throws {
        let tools = [
            LocalAPICore.ToolDefinition(
                name: "chat",
                parameters: [
                    "type": .string("object"),
                    "properties": .object([
                        "message": .object(["type": .string("string")]),
                        "channel": .object(["type": .string("string")]),
                    ]),
                ]
            ),
        ]

        // Missing </parameter> before next \n<parameter= and missing </function></tool_call> at EOS.
        let truncated = "<tool_call>\n<function=chat>\n<parameter=channel>\ngeneral\n<parameter=message>\nHello world"
        let p1 = LocalAPICore.parseToolCalls(from: truncated, tools: tools, idGenerator: fixedIDs())
        XCTAssertEqual(p1.toolCalls, [
            .init(id: "call_test_1", name: "chat", arguments: #"{"channel":"general","message":"Hello world"}"#),
        ])

        // Literal </function> inside parameter value must NOT close the function early.
        let literalFunc = """
        <tool_call>
        <function=chat>
        <parameter=message>
        line1
          indented </function> text
        </parameter>
        <parameter=channel>dev</parameter>
        </function>
        </tool_call>
        """
        let p2 = LocalAPICore.parseToolCalls(from: literalFunc, tools: tools, idGenerator: fixedIDs())
        XCTAssertEqual(p2.toolCalls.count, 1)
        guard case .object(let d2) = try decodeJSON(p2.toolCalls[0].arguments) else { return XCTFail() }
        XCTAssertEqual(d2["message"], .string("line1\n  indented </function> text"))
        XCTAssertEqual(d2["channel"], .string("dev"))

        // Literal </tool_call> inside a JSON string argument must NOT close the frame early.
        let literalFrame = #"<tool_call>{"name":"chat","arguments":{"message":"a </tool_call> b","channel":"ops"}}</tool_call>"#
        let p3 = LocalAPICore.parseToolCalls(from: literalFrame, tools: tools, idGenerator: fixedIDs())
        XCTAssertEqual(p3.toolCalls, [
            .init(id: "call_test_1", name: "chat", arguments: #"{"channel":"ops","message":"a </tool_call> b"}"#),
        ])

        // Bare JSON and fenced ```json fallback.
        let bareJSON = #"{"name":"chat","arguments":{"message":"yo"}}"#
        XCTAssertEqual(LocalAPICore.parseToolCalls(from: bareJSON, tools: tools, idGenerator: fixedIDs()).toolCalls.count, 1)
        let fencedJSON = "```json\n{\"name\":\"chat\",\"arguments\":{\"message\":\"yo\"}}\n```"
        XCTAssertEqual(LocalAPICore.parseToolCalls(from: fencedJSON, tools: tools, idGenerator: fixedIDs()).toolCalls.count, 1)
    }

    func testUnknownToolAndMalformedXMLFallBackSafely() {
        let tools = [LocalAPICore.ToolDefinition(name: "ping")]
        let unknown = "<tool_call><function=delete_all></function></tool_call>"
        let p1 = LocalAPICore.parseToolCalls(from: unknown, tools: tools)
        XCTAssertEqual(p1.toolCalls, [])
        XCTAssertEqual(p1.text, unknown)

        let malformed = "<tool_call><function=></function></tool_call>"
        let p2 = LocalAPICore.parseToolCalls(from: malformed, tools: tools)
        XCTAssertEqual(p2.toolCalls, [])
        XCTAssertEqual(p2.text, malformed)

        let plain = "Just a normal answer."
        let p3 = LocalAPICore.parseToolCalls(from: plain, tools: tools)
        XCTAssertEqual(p3.toolCalls, [])
        XCTAssertEqual(p3.text, plain)
    }

    func testNonExecutableContextsAndUnclosedThinkRecovery() {
        let tools = [LocalAPICore.ToolDefinition(name: "ping")]

        let fenced = "Example:\n```xml\n<tool_call><function=ping></function></tool_call>\n```\nEnd."
        XCTAssertEqual(LocalAPICore.parseToolCalls(from: fenced, tools: tools).toolCalls, [])

        let tilde = "~~~\n<tool_call><function=ping></function></tool_call>\n~~~"
        XCTAssertEqual(LocalAPICore.parseToolCalls(from: tilde, tools: tools).toolCalls, [])

        let inline = "Run `<function=ping></function>` to test."
        XCTAssertEqual(LocalAPICore.parseToolCalls(from: inline, tools: tools).toolCalls, [])

        let closedThink = "<think>\nMaybe <tool_call><function=ping></function></tool_call>\n</think>\nNo tool needed."
        let pClosed = LocalAPICore.parseToolCalls(from: closedThink, tools: tools)
        XCTAssertEqual(pClosed.toolCalls, [])
        XCTAssertEqual(pClosed.text, closedThink)

        // Unclosed <think> followed only by whitespace and a tool call recovers at EOS without leaking <think>.
        let unclosedThink = "<think>\n  <tool_call><function=ping></function></tool_call>"
        let pUnclosed = LocalAPICore.parseToolCalls(from: unclosedThink, tools: tools, idGenerator: fixedIDs())
        XCTAssertEqual(pUnclosed.text, "")
        XCTAssertEqual(pUnclosed.toolCalls, [.init(id: "call_test_1", name: "ping", arguments: "{}")])
    }

    func testToolChoiceFilteringOnParsing() {
        let tools = [
            LocalAPICore.ToolDefinition(name: "go_to"),
            LocalAPICore.ToolDefinition(name: "look_around"),
        ]
        let reply = "<tool_call><function=look_around></function></tool_call>"

        XCTAssertEqual(LocalAPICore.parseToolCalls(from: reply, tools: tools, toolChoice: .none).toolCalls, [])
        XCTAssertEqual(LocalAPICore.parseToolCalls(from: reply, tools: tools, toolChoice: .function("go_to")).toolCalls, [])
        XCTAssertEqual(LocalAPICore.parseToolCalls(from: reply, tools: tools, toolChoice: .function("look_around")).toolCalls.count, 1)
    }

    func testCompletionWithToolCallsJSONShapeAndPlainFallback() throws {
        let calls = [LocalAPICore.ToolCall(id: "call_1", name: "go_to", arguments: #"{"x":10}"#)]

        // Tool call with no lead text -> content is JSON null, finish_reason is "tool_calls".
        let jsonNoText = LocalAPICore.completion(
            id: "chatcmpl-1", created: 100, text: nil, toolCalls: calls,
            finish: "stop", promptTokens: 20, completionTokens: 8
        )
        let data = try JSONSerialization.data(withJSONObject: jsonNoText, options: [.sortedKeys])
        let decoded = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let choice = (decoded["choices"] as! [[String: Any]])[0]
        let message = choice["message"] as! [String: Any]
        XCTAssertEqual(message["role"] as? String, "assistant")
        XCTAssertTrue(message["content"] is NSNull)
        XCTAssertEqual(choice["finish_reason"] as? String, "tool_calls")
        let wireCalls = message["tool_calls"] as! [[String: Any]]
        XCTAssertEqual(wireCalls.count, 1)
        XCTAssertEqual(wireCalls[0]["id"] as? String, "call_1")
        XCTAssertEqual(wireCalls[0]["type"] as? String, "function")
        let fn = wireCalls[0]["function"] as! [String: Any]
        XCTAssertEqual(fn["name"] as? String, "go_to")
        XCTAssertEqual(fn["arguments"] as? String, #"{"x":10}"#)

        // Empty string text also maps to NSNull() when toolCalls are present.
        let jsonEmptyText = LocalAPICore.completion(
            id: "chatcmpl-2", created: 100, text: "", toolCalls: calls,
            finish: "stop", promptTokens: 1, completionTokens: 1
        )
        let msgEmpty = ((jsonEmptyText["choices"] as! [[String: Any]])[0]["message"] as! [String: Any])
        XCTAssertTrue(msgEmpty["content"] is NSNull)

        // Lead prose preserved alongside toolCalls.
        let jsonWithText = LocalAPICore.completion(
            id: "chatcmpl-3", created: 100, text: "Moving now.", toolCalls: calls,
            finish: "stop", promptTokens: 1, completionTokens: 1
        )
        let msgWithText = ((jsonWithText["choices"] as! [[String: Any]])[0]["message"] as! [String: Any])
        XCTAssertEqual(msgWithText["content"] as? String, "Moving now.")

        // No toolCalls -> plain assistant message with no tool_calls key and caller's finish reason.
        let jsonPlain = LocalAPICore.completion(
            id: "chatcmpl-4", created: 100, text: "Hello.", toolCalls: [],
            finish: "stop", promptTokens: 5, completionTokens: 2
        )
        let choicePlain = (jsonPlain["choices"] as! [[String: Any]])[0]
        let msgPlain = choicePlain["message"] as! [String: Any]
        XCTAssertEqual(msgPlain["content"] as? String, "Hello.")
        XCTAssertNil(msgPlain["tool_calls"])
        XCTAssertEqual(choicePlain["finish_reason"] as? String, "stop")
    }

    func testDoubledOpeningAndClosingToolCallTagsCleanlyParsed() throws {
        let placeDoor = LocalAPICore.ToolDefinition(
            name: "place_door",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "x": .object(["type": .string("integer")]),
                    "y": .object(["type": .string("integer")]),
                    "z": .object(["type": .string("integer")]),
                    "facing": .object(["type": .string("string")]),
                ]),
            ]
        )
        // Exact Qwen4-35B-A3B iPhone output observed in Phase 6 live test: "<tool_call>tool_call>..."
        let doubled = """
        <tool_call>tool_call>
        <function=place_door>
        <parameter=x>-66</parameter>
        <parameter=y>68</parameter>
        <parameter=z>-92</parameter>
        <parameter=facing>south</parameter>
        </function>
        </tool_call></tool_call>
        """
        let parsed = LocalAPICore.parseToolCalls(from: doubled, tools: [placeDoor], idGenerator: fixedIDs())
        XCTAssertEqual(parsed.text, "")
        XCTAssertEqual(parsed.toolCalls.count, 1)
        XCTAssertEqual(parsed.toolCalls[0].name, "place_door")
        XCTAssertEqual(parsed.toolCalls[0].arguments, #"{"facing":"south","x":-66,"y":68,"z":-92}"#)

        let doubleOpen = "<tool_call><tool_call>\n<function=place_door><parameter=x>1</parameter><parameter=y>2</parameter><parameter=z>3</parameter><parameter=facing>north</parameter></function></tool_call>"
        let parsed2 = LocalAPICore.parseToolCalls(from: doubleOpen, tools: [placeDoor], idGenerator: fixedIDs())
        XCTAssertEqual(parsed2.text, "")
        XCTAssertEqual(parsed2.toolCalls.count, 1)
        XCTAssertEqual(parsed2.toolCalls[0].name, "place_door")

        // Plain <param>value</param> tags inside <function=...> (observed on Qwen4 iPad Pro).
        let goTo = LocalAPICore.ToolDefinition(
            name: "go_to",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "x": .object(["type": .string("integer")]),
                    "y": .object(["type": .string("integer")]),
                    "z": .object(["type": .string("integer")]),
                ]),
            ]
        )
        let plainTags = "Moving.\n\n<tool_call>\n<function=go_to>\n<x>\n440\n</x>\n<y>\n106\n</y>\n<z>\n180\n</z>\n</tool_call>"
        let parsed3 = LocalAPICore.parseToolCalls(from: plainTags, tools: [goTo], idGenerator: fixedIDs())
        XCTAssertEqual(parsed3.text, "Moving.")
        XCTAssertEqual(parsed3.toolCalls.count, 1)
        XCTAssertEqual(parsed3.toolCalls[0].name, "go_to")
        XCTAssertEqual(parsed3.toolCalls[0].arguments, #"{"x":440,"y":106,"z":180}"#)
    }

    func testStressTestRegressionsCaseInsensitiveKeysAndZeroArgRecovery() {
        let flee = LocalAPICore.ToolDefinition(name: "flee", description: "Flee from danger")
        let postChat = LocalAPICore.ToolDefinition(
            name: "post_chat",
            parameters: [
                "type": .string("object"),
                "properties": .object(["text": .object(["type": .string("string")])]),
                "required": .array([.string("text")]),
            ]
        )
        let withdraw = LocalAPICore.ToolDefinition(
            name: "withdraw",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "item": .object(["type": .string("string")]),
                    "count": .object(["type": .string("integer")]),
                ]),
                "required": .array([.string("item"), .string("count")]),
            ]
        )
        let manageChest = LocalAPICore.ToolDefinition(
            name: "manage_chest",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "direction": .object(["type": .string("string")]),
                    "items": .object([
                        "type": .string("array"),
                        "items": .object([
                            "type": .string("object"),
                            "properties": .object([
                                "item": .object(["type": .string("string")]),
                                "count": .object(["type": .string("integer")]),
                            ]),
                        ]),
                    ]),
                ]),
            ]
        )

        // Exact live stress-test failure #6: space after "=" + missing </tool_call>.
        let fleeSpace = "<tool_call>\n<function= flee>\n</function>"
        let pFlee = LocalAPICore.parseToolCalls(from: fleeSpace, tools: [flee], toolChoice: .required, idGenerator: fixedIDs())
        XCTAssertEqual(pFlee.text, "")
        XCTAssertEqual(pFlee.toolCalls.count, 1)
        XCTAssertEqual(pFlee.toolCalls[0].name, "flee")
        XCTAssertEqual(pFlee.toolCalls[0].arguments, "{}")

        // Self-closing, parenthesized, and truncated-closing-tag zero-arg forms.
        for raw in [
            "<tool_call>\n<function=flee/>\n</tool_call>",
            "<tool_call>\n<function=flee()>\n</function>\n</tool_call>",
            "<tool_call>\n<function=flee>\n</func",
            "<tool_call>\n<function= flee >\n</tool_c",
        ] {
            let p = LocalAPICore.parseToolCalls(from: raw, tools: [flee], toolChoice: .required, idGenerator: fixedIDs())
            XCTAssertEqual(p.text, "", "Failed clean text for: \(raw)")
            XCTAssertEqual(p.toolCalls.count, 1, "Failed tool count for: \(raw)")
            XCTAssertEqual(p.toolCalls.first?.name, "flee", "Failed name for: \(raw)")
            XCTAssertEqual(p.toolCalls.first?.arguments, "{}", "Failed args for: \(raw)")
        }

        // Exact live stress-test failure #16: uppercase parameter key {"TEXT": ...} -> {"text": ...}.
        let upperChat = "<tool_call>\n<function=post_chat>\n<parameter=TEXT>\nCLAIM: perimeter wall at (432,106,173)\n</parameter>\n</function>\n</tool_call>"
        let pChat = LocalAPICore.parseToolCalls(from: upperChat, tools: [postChat], idGenerator: fixedIDs())
        XCTAssertEqual(pChat.toolCalls.count, 1)
        XCTAssertEqual(pChat.toolCalls[0].arguments, #"{"text":"CLAIM: perimeter wall at (432,106,173)"}"#)

        // Case-insensitive parameter key + whitespace after "=" + integer schema coercion.
        let upperWithdraw = "<tool_call>\n<function= withdraw>\n<parameter= ITEM>coal</parameter>\n<parameter= COUNT>4</parameter>\n</function>\n</tool_call>"
        let pW = LocalAPICore.parseToolCalls(from: upperWithdraw, tools: [withdraw], idGenerator: fixedIDs())
        XCTAssertEqual(pW.toolCalls.count, 1)
        XCTAssertEqual(pW.toolCalls[0].arguments, #"{"count":4,"item":"coal"}"#)

        // Nested object case-insensitive key canonicalization + coercion.
        let nested = #"<tool_call><function=manage_chest><parameter=DIRECTION>withdraw</parameter><parameter=ITEMS>[{"ITEM":"oak_log","COUNT":"2"}]</parameter></function></tool_call>"#
        let pN = LocalAPICore.parseToolCalls(from: nested, tools: [manageChest], idGenerator: fixedIDs())
        XCTAssertEqual(pN.toolCalls.count, 1)
        XCTAssertEqual(pN.toolCalls[0].arguments, #"{"direction":"withdraw","items":[{"count":2,"item":"oak_log"}]}"#)
    }

    func testTruncatedToolCallIsNotRepairedWhenAllowRepairIsFalse() {
        let shell = LocalAPICore.ToolDefinition(
            name: "run_shell",
            parameters: [
                "type": .string("object"),
                "properties": .object(["command": .object(["type": .string("string")])]),
                "required": .array([.string("command")]),
            ]
        )
        let cutOff = "<tool_call>\n<function=run_shell>\n<parameter=command>rm -rf /home/me/old"
        // When allowRepair is false (max_tokens / Stop / engine error), truncated call must NOT execute.
        let strict = LocalAPICore.parseToolCalls(from: cutOff, tools: [shell], allowRepair: false, idGenerator: fixedIDs())
        XCTAssertTrue(strict.toolCalls.isEmpty)
        XCTAssertEqual(strict.text, cutOff)

        // Completion with finish="length" keeps finish_reason="length" even if an earlier complete call existed.
        let comp = LocalAPICore.completion(
            id: "c1", created: 1, text: "", toolCalls: [LocalAPICore.ToolCall(id: "call_1", name: "run_shell", arguments: #"{"command":"ls"}"#)],
            finish: "length", promptTokens: 10, completionTokens: 20
        )
        let choice = (comp["choices"] as? [[String: Any]])?.first
        XCTAssertEqual(choice?["finish_reason"] as? String, "length")

        // Bare "tool_call>" (missing leading "<") is stripped cleanly from prose when followed by a valid call.
        let missingBracket = "Running.\ntool_call>\n<function=run_shell>\n<parameter=command>ls</parameter>\n</function>\n</tool_call>"
        let parsed = LocalAPICore.parseToolCalls(from: missingBracket, tools: [shell], allowRepair: false, idGenerator: fixedIDs())
        XCTAssertEqual(parsed.text, "Running.")
        XCTAssertEqual(parsed.toolCalls.count, 1)
        XCTAssertEqual(parsed.toolCalls[0].arguments, #"{"command":"ls"}"#)
    }

    func testRun81HybridFunctionJSONToolAliasAndCallSyntax() {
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
                "required": .array([.string("x"), .string("y"), .string("z"), .string("block")]),
            ]
        )
        let manageChest = LocalAPICore.ToolDefinition(
            name: "manage_chest",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "direction": .object(["type": .string("string")]),
                    "items": .object([
                        "type": .string("array"),
                        "items": .object([
                            "type": .string("object"),
                            "properties": .object([
                                "item": .object(["type": .string("string")]),
                                "count": .object(["type": .string("integer")]),
                            ]),
                        ]),
                    ]),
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
        let flee = LocalAPICore.ToolDefinition(name: "flee")
        let tools = [place, manageChest, gather, flee]

        // 1. Hybrid <function=place>\n{...} (closed, with </function>, bare, unclosed).
        for raw in [
            "<tool_call>\n<function=place>\n{\"x\": -59, \"y\": 63, \"z\": 90, \"block\": \"crafting_table\"}\n</tool_call>",
            "<tool_call>\n<function=place>\n{\"x\": -59, \"y\": 63, \"z\": 90, \"block\": \"crafting_table\"}\n</function>\n</tool_call>",
            "<function=place>\n{\"x\": -59, \"y\": 63, \"z\": 90, \"block\": \"crafting_table\"}\n</function>",
            "<tool_call>\n<function=place>\n{\"x\": -59, \"y\": 63, \"z\": 90, \"block\": \"crafting_table\"}",
        ] {
            let p = LocalAPICore.parseToolCalls(from: raw, tools: tools, allowRepair: true, idGenerator: fixedIDs())
            XCTAssertEqual(p.text, "", "Expected clean text for: \(raw)")
            XCTAssertEqual(p.toolCalls.count, 1, "Expected 1 call for: \(raw)")
            XCTAssertEqual(p.toolCalls.first?.name, "place", "Wrong name for: \(raw)")
            XCTAssertEqual(p.toolCalls.first?.arguments, #"{"block":"crafting_table","x":-59,"y":63,"z":90}"#, raw)
        }

        // With allowRepair: false, closed hybrid succeeds while unclosed hybrid is refused.
        let closedHybrid = "<tool_call>\n<function=place>\n{\"x\": -59, \"y\": 63, \"z\": 90, \"block\": \"crafting_table\"}\n</tool_call>"
        XCTAssertEqual(LocalAPICore.parseToolCalls(from: closedHybrid, tools: tools, allowRepair: false, idGenerator: fixedIDs()).toolCalls.count, 1)
        let unclosedHybrid = "<tool_call>\n<function=place>\n{\"x\": -59, \"y\": 63, \"z\": 90, \"block\": \"crafting_table\"}"
        XCTAssertTrue(LocalAPICore.parseToolCalls(from: unclosedHybrid, tools: tools, allowRepair: false, idGenerator: fixedIDs()).toolCalls.isEmpty)

        // 2. JSON "tool" alias (closed and unclosed at EOS with allowRepair: true).
        for raw in [
            "<tool_call>\n{\"tool\": \"manage_chest\", \"parameters\": {\"direction\": \"withdraw\", \"items\": [{\"item\": \"oak_log\", \"count\": \"4\"}]}}\n</tool_call>",
            "<tool_call>\n{\"tool\": \"manage_chest\", \"parameters\": {\"direction\": \"withdraw\", \"items\": [{\"item\": \"oak_log\", \"count\": \"4\"}]}}",
        ] {
            let p = LocalAPICore.parseToolCalls(from: raw, tools: tools, allowRepair: true, idGenerator: fixedIDs())
            XCTAssertEqual(p.text, "", raw)
            XCTAssertEqual(p.toolCalls.count, 1, raw)
            XCTAssertEqual(p.toolCalls.first?.name, "manage_chest", raw)
            XCTAssertEqual(p.toolCalls.first?.arguments, #"{"direction":"withdraw","items":[{"count":4,"item":"oak_log"}]}"#, raw)
        }

        // 3. Function-call syntax inside <tool_call>.
        let callClosed = "<tool_call>\n gather({\"block\":\"oak_log\",\"count\":8})\n</tool_call>"
        let pCallClosed = LocalAPICore.parseToolCalls(from: callClosed, tools: tools, allowRepair: false, idGenerator: fixedIDs())
        XCTAssertEqual(pCallClosed.text, "")
        XCTAssertEqual(pCallClosed.toolCalls.count, 1)
        XCTAssertEqual(pCallClosed.toolCalls[0].name, "gather")
        XCTAssertEqual(pCallClosed.toolCalls[0].arguments, #"{"block":"oak_log","count":8}"#)

        let callUnclosed = "<tool_call>\n gather({\"block\":\"oak_log\",\"count\":\"8\"})"
        let pCallUnclosed = LocalAPICore.parseToolCalls(from: callUnclosed, tools: tools, allowRepair: true, idGenerator: fixedIDs())
        XCTAssertEqual(pCallUnclosed.text, "")
        XCTAssertEqual(pCallUnclosed.toolCalls.count, 1)
        XCTAssertEqual(pCallUnclosed.toolCalls[0].arguments, #"{"block":"oak_log","count":8}"#)
        XCTAssertTrue(LocalAPICore.parseToolCalls(from: callUnclosed, tools: tools, allowRepair: false, idGenerator: fixedIDs()).toolCalls.isEmpty)

        for raw in ["<tool_call>\n flee()", "<tool_call>\n flee()\n</tool_c"] {
            let p = LocalAPICore.parseToolCalls(from: raw, tools: tools, allowRepair: true, idGenerator: fixedIDs())
            XCTAssertEqual(p.text, "", raw)
            XCTAssertEqual(p.toolCalls.count, 1, raw)
            XCTAssertEqual(p.toolCalls.first?.name, "flee", raw)
            XCTAssertEqual(p.toolCalls.first?.arguments, "{}", raw)
        }
    }

    func testHallucinatedToolResultAfterToolCallIsStripped() {
        let place = LocalAPICore.ToolDefinition(
            name: "place",
            parameters: [
                "type": .string("object"),
                "properties": .object(["block": .object(["type": .string("string")])]),
            ]
        )
        let flee = LocalAPICore.ToolDefinition(name: "flee")
        let tools = [place, flee]

        let hallu1 = "<tool_call>\n<function=place>\n<parameter=block>torch</parameter>\n</function>\n</tool_call>\n<tool_result place, id=call_1>\n{\"ok\":true}\n</tool_result>\nDone! I placed it."
        let p1 = LocalAPICore.parseToolCalls(from: hallu1, tools: tools, idGenerator: fixedIDs())
        XCTAssertEqual(p1.text, "")
        XCTAssertEqual(p1.toolCalls.count, 1)
        XCTAssertEqual(p1.toolCalls[0].name, "place")
        XCTAssertEqual(p1.toolCalls[0].arguments, #"{"block":"torch"}"#)

        let hallu2 = "<tool_call>\n<function=place>\n<parameter=block>torch</parameter>\n</function>\n</tool_call>\n<tool_result>{\"ok\":true}</tool_result>\n<tool_call><function=flee></function></tool_call>"
        let p2 = LocalAPICore.parseToolCalls(from: hallu2, tools: tools, idGenerator: fixedIDs())
        XCTAssertEqual(p2.text, "")
        XCTAssertEqual(p2.toolCalls.count, 1)
        XCTAssertEqual(p2.toolCalls[0].name, "place")

        // <tool_result> inside a fenced code block before any tool call is preserved as prose.
        let fenced = "Example:\n```\n<tool_result>{\"ok\":true}</tool_result>\n```"
        let p3 = LocalAPICore.parseToolCalls(from: fenced, tools: tools, idGenerator: fixedIDs())
        XCTAssertTrue(p3.toolCalls.isEmpty)
        XCTAssertEqual(p3.text, fenced)
    }

    func testLiveSystemSplitQwen4Variants() {
        let observe = LocalAPICore.ToolDefinition(name: "observe_world")
        let flee = LocalAPICore.ToolDefinition(name: "flee")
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
        let goTo = LocalAPICore.ToolDefinition(
            name: "go_to",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "x": .object(["type": .string("integer")]),
                    "y": .object(["type": .string("integer")]),
                    "z": .object(["type": .string("integer")]),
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
        let tools = [observe, flee, gather, goTo, manageChest]

        // 1. </tool> closer inside scanQwenXML.
        let p1 = LocalAPICore.parseToolCalls(from: "<tool_call>\n<function=observe_world>\n</tool>", tools: tools, idGenerator: fixedIDs())
        XCTAssertEqual(p1.text, "")
        XCTAssertEqual(p1.toolCalls, [.init(id: "call_test_1", name: "observe_world", arguments: "{}")])

        // 2. Bare <TOOL_NAME> tag (with and without <parameter=...>).
        let p2a = LocalAPICore.parseToolCalls(from: "<tool_call>\n<flee>\n</tool_call>", tools: tools, idGenerator: fixedIDs())
        XCTAssertEqual(p2a.text, "")
        XCTAssertEqual(p2a.toolCalls, [.init(id: "call_test_1", name: "flee", arguments: "{}")])

        let p2b = LocalAPICore.parseToolCalls(
            from: "<tool_call>\n<gather>\n<parameter=resource>\noak_log\n</parameter>\n<parameter=count>\n4\n</parameter>\n</tool_call>",
            tools: tools, idGenerator: fixedIDs()
        )
        XCTAssertEqual(p2b.text, "")
        XCTAssertEqual(p2b.toolCalls, [.init(id: "call_test_1", name: "gather", arguments: #"{"count":4,"resource":"oak_log"}"#)])

        // 3. Bare function=NAME (missing < and >) inside <tool_call>.
        let p3 = LocalAPICore.parseToolCalls(
            from: "<tool_call>\nfunction=go_to\n<parameter=x>\n103\n</parameter>\n<parameter=y>\n64\n</parameter>\n<parameter=z>\n203\n</parameter>\n</function>\n</tool_call>",
            tools: tools, idGenerator: fixedIDs()
        )
        XCTAssertEqual(p3.text, "")
        XCTAssertEqual(p3.toolCalls, [.init(id: "call_test_1", name: "go_to", arguments: #"{"x":103,"y":64,"z":203}"#)])

        // 4. Wrapper JSON {"tool_calls": [{"tool": ..., "parameters": ...}]}.
        let wrap = "{\n  \"tool_calls\": [{\"tool\": \"manage_chest\", \"parameters\": {\"direction\": \"withdraw\", \"items\": [{\"count\": 2, \"item\": \"oak_log\"}, {\"count\": 3, \"item\": \"coal\"}]}}]\n}"
        let p4 = LocalAPICore.parseToolCalls(from: wrap, tools: tools, idGenerator: fixedIDs())
        XCTAssertEqual(p4.text, "")
        XCTAssertEqual(p4.toolCalls, [.init(id: "call_test_1", name: "manage_chest", arguments: #"{"direction":"withdraw","items":[{"count":2,"item":"oak_log"},{"count":3,"item":"coal"}]}"#)])

        // 5. function=NAME(k:v, ...) unquoted key:value syntax inside <tool_call>.
        let kv = "<tool_call>\nfunction=manage_chest(direction:deposit, items:[{\"count\":16,\"item\":\"cobblestone\"},{\"count\":20,\"item\":\"dirt\"}])"
        let p5 = LocalAPICore.parseToolCalls(from: kv, tools: tools, allowRepair: true, idGenerator: fixedIDs())
        XCTAssertEqual(p5.text, "")
        XCTAssertEqual(p5.toolCalls, [.init(id: "call_test_1", name: "manage_chest", arguments: #"{"direction":"deposit","items":[{"count":16,"item":"cobblestone"},{"count":20,"item":"dirt"}]}"#)])
    }

    func testSuite75BareFencedJSONMalformedOpenerAndPartialSecondCall() {
        let goTo = LocalAPICore.ToolDefinition(
            name: "go_to",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "x": .object(["type": .string("integer")]),
                    "y": .object(["type": .string("integer")]),
                    "z": .object(["type": .string("integer")]),
                ]),
            ]
        )
        let breakBlock = LocalAPICore.ToolDefinition(
            name: "break_block",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "x": .object(["type": .string("integer")]),
                    "y": .object(["type": .string("integer")]),
                    "z": .object(["type": .string("integer")]),
                ]),
            ]
        )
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
        let tools = [goTo, breakBlock, inventory, wall, manageChest, postChat]

        // 1. Bare JSON with "tool" + "params".
        let p1 = LocalAPICore.parseToolCalls(
            from: #"{"tool": "go_to", "params": {"x": -394, "y": 66, "z": -530}}"#,
            tools: tools, idGenerator: fixedIDs()
        )
        XCTAssertEqual(p1.text, "")
        XCTAssertEqual(p1.toolCalls, [.init(id: "call_test_1", name: "go_to", arguments: #"{"x":-394,"y":66,"z":-530}"#)])

        // 2. Lead header + fenced JSON with "tool_name".
        let p2 = LocalAPICore.parseToolCalls(
            from: "#Tool Call:\n```json\n{\"tool_name\":\"break_block\",\"parameters\":{\"x\":1,\"y\":2,\"z\":3}}\n```",
            tools: tools, idGenerator: fixedIDs()
        )
        XCTAssertEqual(p2.text, "")
        XCTAssertEqual(p2.toolCalls, [.init(id: "call_test_1", name: "break_block", arguments: #"{"x":1,"y":2,"z":3}"#)])

        // 3. Whole-reply bare-backtick fenced <tool_call> (closed & unclosed with allowRepair: true).
        for raw in [
            "```\n<tool_call>\n<function=inventory>\n</tool_call>\n```",
            "```\n<tool_call>\n<function=inventory>\n</tool_call>",
        ] {
            let p = LocalAPICore.parseToolCalls(from: raw, tools: tools, allowRepair: true, idGenerator: fixedIDs())
            XCTAssertEqual(p.text, "", raw)
            XCTAssertEqual(p.toolCalls, [.init(id: "call_test_1", name: "inventory", arguments: "{}")], raw)
        }

        // 4. Malformed opener >TOOL_NAME> inside <tool_call> (closed & unclosed with allowRepair: true).
        for raw in [
            "<tool_call>\n>build_perimeter_wall>\n</tool_call>",
            "<tool_call>\n>build_perimeter_wall>",
        ] {
            let p = LocalAPICore.parseToolCalls(from: raw, tools: tools, allowRepair: true, idGenerator: fixedIDs())
            XCTAssertEqual(p.text, "", raw)
            XCTAssertEqual(p.toolCalls, [.init(id: "call_test_1", name: "build_perimeter_wall", arguments: "{}")], raw)
        }

        // 5. Prose before <tool_call> with "params".
        let p5 = LocalAPICore.parseToolCalls(
            from: "Withdrawing logs.\n<tool_call>\n{\"tool\":\"manage_chest\",\"params\":{\"direction\":\"withdraw\",\"items\":[{\"item\":\"oak_log\",\"count\":4}]}}\n</tool_call>",
            tools: tools, idGenerator: fixedIDs()
        )
        XCTAssertEqual(p5.text, "Withdrawing logs.")
        XCTAssertEqual(p5.toolCalls, [.init(id: "call_test_1", name: "manage_chest", arguments: #"{"direction":"withdraw","items":[{"count":4,"item":"oak_log"}]}"#)])

        // 6. Complete call #1 + truncated call #2 at allowRepair: false keeps #1 and drops raw XML leak.
        let p6 = LocalAPICore.parseToolCalls(
            from: "<tool_call><function=post_chat><parameter=text>CLAIM: wall</parameter></function></tool_call>\n<tool_call>\n<function=build_perimeter_wall><parameter=x>10",
            tools: tools, allowRepair: false, idGenerator: fixedIDs()
        )
        XCTAssertEqual(p6.text, "")
        XCTAssertEqual(p6.toolCalls, [.init(id: "call_test_1", name: "post_chat", arguments: #"{"text":"CLAIM: wall"}"#)])
    }

    func testMCPBareToolNameInsideToolCallAndMultiCall() {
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
        let kgAdd = LocalAPICore.ToolDefinition(
            name: "mempalace_kg_add",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "subject": .object(["type": .string("string")]),
                    "predicate": .object(["type": .string("string")]),
                ]),
            ]
        )
        let createNote = LocalAPICore.ToolDefinition(
            name: "apple_notes_create_note",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "title": .object(["type": .string("string")]),
                    "body": .object(["type": .string("string")]),
                ]),
            ]
        )
        let tools = [getSleep, createTask, kgAdd, createNote]

        let p1 = LocalAPICore.parseToolCalls(
            from: "<tool_call>\nget_sleep>\n<parameter=start>\n2026-12-01\n</parameter>\n</tool_call>",
            tools: tools, idGenerator: fixedIDs()
        )
        XCTAssertEqual(p1.text, "")
        XCTAssertEqual(p1.toolCalls, [.init(id: "call_test_1", name: "get_sleep", arguments: #"{"start":"2026-12-01"}"#)])

        let p2 = LocalAPICore.parseToolCalls(
            from: "<tool_call>\nvikunja_create_task\n<parameter=project_id>\n12\n</parameter>\n<parameter=title>\nShip it\n</parameter>\n</tool_call>",
            tools: tools, idGenerator: fixedIDs()
        )
        XCTAssertEqual(p2.text, "")
        XCTAssertEqual(p2.toolCalls, [.init(id: "call_test_1", name: "vikunja_create_task", arguments: #"{"project_id":12,"title":"Ship it"}"#)])

        let multi = """
        <tool_call>
        mempalace_kg_add>
        <parameter=subject>
        LocalFrontier
        </parameter>
        <parameter=predicate>
        supports_mcp
        </parameter>
        </function>
        </tool_call>
        <tool_call>
        apple_notes_create_note
        <parameter=title>
        Summary
        </parameter>
        <parameter=body>
        Done
        </parameter>
        </tool_call>
        """
        let p3 = LocalAPICore.parseToolCalls(from: multi, tools: tools, idGenerator: fixedIDs())
        XCTAssertEqual(p3.text, "")
        XCTAssertEqual(p3.toolCalls, [
            .init(id: "call_test_1", name: "mempalace_kg_add", arguments: #"{"predicate":"supports_mcp","subject":"LocalFrontier"}"#),
            .init(id: "call_test_2", name: "apple_notes_create_note", arguments: #"{"body":"Done","title":"Summary"}"#),
        ])

        let unknown = "<tool_call>\nunknown_mcp_tool\n<parameter=x>1</parameter>\n</tool_call>"
        let p4 = LocalAPICore.parseToolCalls(from: unknown, tools: tools, idGenerator: fixedIDs())
        XCTAssertTrue(p4.toolCalls.isEmpty)
    }

    func testWallbotCallStyleVariantsAndPluralToolCalls() {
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
        let observe = LocalAPICore.ToolDefinition(
            name: "observe_world",
            parameters: [
                "type": .string("object"),
                "properties": .object(["range": .object(["type": .string("integer")])]),
            ]
        )
        let postChat = LocalAPICore.ToolDefinition(
            name: "post_chat",
            parameters: [
                "type": .string("object"),
                "properties": .object(["text": .object(["type": .string("string")])]),
            ]
        )
        let door = LocalAPICore.ToolDefinition(
            name: "go_through_door",
            parameters: [
                "type": .string("object"),
                "properties": .object([
                    "x": .object(["type": .string("integer")]),
                    "y": .object(["type": .string("integer")]),
                    "z": .object(["type": .string("integer")]),
                    "to": .object(["type": .string("string")]),
                ]),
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
        let flee = LocalAPICore.ToolDefinition(name: "flee")
        let tools = [manageChest, observe, postChat, door, gather, flee]

        // 1a. <tool_call> <function=manage_chest({...})
        let p1a = LocalAPICore.parseToolCalls(
            from: #"<tool_call> <function=manage_chest({"direction":"withdraw","items":[{"item":"oak_log","count":4}]})"#,
            tools: tools, allowRepair: true, idGenerator: fixedIDs()
        )
        XCTAssertEqual(p1a.text, "")
        XCTAssertEqual(p1a.toolCalls, [.init(id: "call_test_1", name: "manage_chest", arguments: #"{"direction":"withdraw","items":[{"count":4,"item":"oak_log"}]}"#)])

        // 1b. <tool_call> <function=observe_world({"range":16})}
        let p1b = LocalAPICore.parseToolCalls(
            from: #"<tool_call> <function=observe_world({"range":16})}"#,
            tools: tools, allowRepair: true, idGenerator: fixedIDs()
        )
        XCTAssertEqual(p1b.text, "")
        XCTAssertEqual(p1b.toolCalls, [.init(id: "call_test_1", name: "observe_world", arguments: #"{"range":16}"#)])

        // 2. <tool_call> /manage_chest({...})
        let p2 = LocalAPICore.parseToolCalls(
            from: #"<tool_call> /manage_chest({"direction":"withdraw","items":[{"item":"oak_log","count":4}]})"#,
            tools: tools, allowRepair: true, idGenerator: fixedIDs()
        )
        XCTAssertEqual(p2.text, "")
        XCTAssertEqual(p2.toolCalls, [.init(id: "call_test_1", name: "manage_chest", arguments: #"{"direction":"withdraw","items":[{"count":4,"item":"oak_log"}]}"#)])

        // 3. <tool_calls> numbered call-style list (unclosed with allowRepair: true & closed with allowRepair: false).
        let listBody = #"<tool_calls> 1. post_chat({"text":"CLAIM: wall"}) 2. go_through_door({"x":1,"y":64,"z":2,"to":"outside"}) 3. gather({"resource":"oak_log","count":8})"#
        let expectedCalls: [LocalAPICore.ToolCall] = [
            .init(id: "call_test_1", name: "post_chat", arguments: #"{"text":"CLAIM: wall"}"#),
            .init(id: "call_test_2", name: "go_through_door", arguments: #"{"to":"outside","x":1,"y":64,"z":2}"#),
            .init(id: "call_test_3", name: "gather", arguments: #"{"count":8,"resource":"oak_log"}"#),
        ]
        let p3a = LocalAPICore.parseToolCalls(from: listBody, tools: tools, allowRepair: true, idGenerator: fixedIDs())
        XCTAssertEqual(p3a.text, "")
        XCTAssertEqual(p3a.toolCalls, expectedCalls)

        let p3b = LocalAPICore.parseToolCalls(from: listBody + "</tool_calls>", tools: tools, allowRepair: false, idGenerator: fixedIDs())
        XCTAssertEqual(p3b.text, "")
        XCTAssertEqual(p3b.toolCalls, expectedCalls)

        // Regression guard: <function=flee()> XML form still works.
        let pReg = LocalAPICore.parseToolCalls(
            from: "<tool_call>\n<function=flee()>\n</function>\n</tool_call>",
            tools: tools, idGenerator: fixedIDs()
        )
        XCTAssertEqual(pReg.text, "")
        XCTAssertEqual(pReg.toolCalls, [.init(id: "call_test_1", name: "flee", arguments: "{}")])
    }
}
