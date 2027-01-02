import XCTest
@testable import LocalAPICore

final class LocalAPICoreTests: XCTestCase {
    private func raw(_ s: String) -> Data { Data(s.utf8) }

    func testParseWaitsForTheWholeBody() {
        let body = #"{"messages":[{"role":"user","content":"hi"}]}"#
        let head = "POST /v1/chat/completions HTTP/1.1\r\nHost: x\r\nContent-Length: \(body.utf8.count)\r\n\r\n"
        XCTAssertEqual(LocalAPICore.parse(raw("POST /v1/chat")), .incomplete)
        XCTAssertEqual(LocalAPICore.parse(raw(head + String(body.prefix(5)))), .incomplete)
        guard case .request(let r) = LocalAPICore.parse(raw(head + body)) else { return XCTFail("not parsed") }
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.path, "/v1/chat/completions")
        XCTAssertEqual(r.headers["host"], "x")
        XCTAssertEqual(String(data: r.body, encoding: .utf8), body)
    }

    func testParseRefusesChunkedAndOversizedBodies() {
        XCTAssertEqual(LocalAPICore.parse(raw("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n")),
                       .bad("chunked bodies are not supported"))
        XCTAssertEqual(LocalAPICore.parse(raw("POST / HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n")), .bad("body too large"))
        guard case .request(let r) = LocalAPICore.parse(raw("GET /v1/models?x=1 HTTP/1.1\r\n\r\n")) else { return XCTFail() }
        XCTAssertEqual(r.path, "/v1/models")
    }

    func testKeyCheck() {
        let key = LocalAPICore.newKey()
        XCTAssertEqual(key.count, 32)
        func req(_ auth: String?) -> LocalAPICore.Request {
            LocalAPICore.Request(method: "GET", path: "/", headers: auth.map { ["authorization": $0] } ?? [:], body: Data())
        }
        XCTAssertTrue(LocalAPICore.authorized(req("Bearer \(key)"), key: key))
        XCTAssertTrue(LocalAPICore.authorized(req("bearer \(key)"), key: key))
        XCTAssertFalse(LocalAPICore.authorized(req("Bearer \(key)x"), key: key))
        XCTAssertFalse(LocalAPICore.authorized(req(nil), key: key))
        XCTAssertFalse(LocalAPICore.authorized(req("Bearer "), key: ""))
    }

    func testOnlyLocalCallers() {
        for ok in ["127.0.0.1", "10.0.0.5", "192.168.1.20", "172.16.0.1", "172.31.255.1", "169.254.3.4", "::1",
                   "fe80::1%en0", "fd12:3456::1", "::ffff:192.168.0.9"] {
            XCTAssertTrue(LocalAPICore.isLocal(ok), ok)
        }
        for no in ["8.8.8.8", "172.32.0.1", "100.64.0.1", "2001:4860::8888", "::ffff:1.1.1.1", "192.169.0.1"] {
            XCTAssertFalse(LocalAPICore.isLocal(no), no)
        }
        for ok in ["100.64.0.1", "100.101.102.103", "100.127.255.254", "fd7a:115c:a1e0::1", "FD7A:115C:A1E0:ab12::42"] {
            XCTAssertTrue(LocalAPICore.isTailscale(ok), ok)
        }
        for no in ["100.63.255.255", "100.128.0.1", "192.168.1.5", "8.8.8.8", "fd7a:115c:a1e1::1", "fd00::1", "100.64.0"] {
            XCTAssertFalse(LocalAPICore.isTailscale(no), no)
        }
    }

    func testChatRequestAndPrompt() throws {
        let body = #"{"model":"x","stream":true,"max_tokens":99999,"temperature":0,"messages":[{"role":"system","content":"Be brief."},{"role":"user","content":"Hi"},{"role":"assistant","content":"Hello!"},{"role":"user","content":[{"type":"text","text":"Capital of "},{"type":"text","text":"Finland?"}]}]}"#
        let r = try LocalAPICore.chatRequest(Data(body.utf8)).get()
        XCTAssertTrue(r.stream)
        XCTAssertEqual(r.maxTokens, LocalAPICore.maxReplyTokens)
        XCTAssertEqual(r.temperature, 0)
        let p = LocalAPICore.prompt(for: r.messages)
        XCTAssertTrue(p.hasPrefix("Instructions for this conversation:\nBe brief."))
        XCTAssertTrue(p.contains("User: Hi\nAssistant: Hello!\n"))
        XCTAssertTrue(p.hasSuffix("Capital of Finland?"))
        XCTAssertEqual(LocalAPICore.prompt(for: [.init(role: "user", content: "Just this")]), "Just this")
    }

    func testChatRequestErrors() {
        XCTAssertThrowsError(try LocalAPICore.chatRequest(Data("nope".utf8)).get())
        XCTAssertThrowsError(try LocalAPICore.chatRequest(Data(#"{"messages":[]}"#.utf8)).get())
        XCTAssertThrowsError(try LocalAPICore.chatRequest(Data(#"{"messages":[{"role":"assistant","content":"x"}]}"#.utf8)).get())
        XCTAssertThrowsError(try LocalAPICore.chatRequest(
            Data(#"{"messages":[{"role":"user","content":[{"type":"image_url","image_url":{"url":"x"}}]}]}"#.utf8)).get())
    }

    func testResponsesAreValidJSONAndSSE() throws {
        let data = LocalAPICore.response(status: 200, json: LocalAPICore.completion(
            id: "c1", created: 1, model: "lfm3-1.7b", text: "Helsinki.", finish: "stop", promptTokens: 10, completionTokens: 3))
        let text = String(data: data, encoding: .utf8)!
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
        let json = try JSONSerialization.jsonObject(with: Data(text.components(separatedBy: "\r\n\r\n")[1].utf8)) as! [String: Any]
        let choice = (json["choices"] as! [[String: Any]])[0]
        XCTAssertEqual((choice["message"] as! [String: Any])["content"] as? String, "Helsinki.")
        XCTAssertEqual(json["model"] as? String, "lfm3-1.7b")
        XCTAssertEqual((json["usage"] as! [String: Any])["total_tokens"] as? Int, 13)
        let ev = String(data: LocalAPICore.event(LocalAPICore.chunk(id: "c1", created: 1, model: "lfm3-1.7b", delta: "Hel", finish: nil)), encoding: .utf8)!
        XCTAssertTrue(ev.hasPrefix("data: {") && ev.hasSuffix("}\n\n"))
        XCTAssertTrue(ev.contains(#""finish_reason":null"#))
        XCTAssertTrue(ev.contains(#""model":"lfm3-1.7b""#))
        let list = LocalAPICore.models(created: 1, model: "minicpm5-2b")["data"] as! [[String: Any]]
        XCTAssertEqual(list.map { $0["id"] as? String }, ["minicpm5-2b"])
        XCTAssertTrue(String(data: LocalAPICore.error(status: 401, "no"), encoding: .utf8)!.hasPrefix("HTTP/1.1 401 Unauthorized"))
    }

    /// "Allow Tailscale" off also stops a Tailscale IPv6 address, which looks like one of a home network.
    func testTailscaleCallersNeedTheSwitch() {
        for host in ["100.101.1.2", "fd7a:115c:a1e0::1234", "FD7A:115C:A1E0:ab12::42%utun4"] {
            XCTAssertFalse(LocalAPICore.mayCall(host, tailnet: false), host)
            XCTAssertTrue(LocalAPICore.mayCall(host, tailnet: true), host)
        }
        for on in [false, true] {
            for host in ["192.168.1.20", "fd12:3456::1", "fe80::1%en0"] { XCTAssertTrue(LocalAPICore.mayCall(host, tailnet: on), host) }
            XCTAssertFalse(LocalAPICore.mayCall("8.8.8.8", tailnet: on))
        }
    }

    func testHalfAnAnswerIsNotFinished() {
        let ending = { LocalAPICore.ending(rc: $0, stopped: $1, tokens: $2, maxTokens: 100) }
        XCTAssertEqual(ending(0, false, 40), .finished("stop"))
        XCTAssertEqual(ending(0, false, 100), .finished("length"))
        XCTAssertEqual(ending(0, true, 40), .cut)
        XCTAssertEqual(ending(0, true, 0), .cut)
        XCTAssertEqual(ending(0, true, 100), .finished("length"))   // Stop came when all of it was there
        XCTAssertEqual(ending(-1, false, 40), .failed)
        XCTAssertEqual(ending(-1, true, 40), .failed)
        XCTAssertEqual(LocalAPICore.ending(rc: 0, stopped: false, tokens: 40, maxTokens: 100, contextTokens: 4096, contextWindow: 4096), .finished("length"))
    }

    /// While the model still sees the phone's tools, a request with tools gets an error, and /v1/models says so.
    func testCallerToolsAreRefusedWhilePhoneToolsAreSeen() throws {
        func parse(_ body: String) throws -> LocalAPICore.ChatRequest { try LocalAPICore.chatRequest(Data(body.utf8)).get() }
        let tools = #""tools":[{"type":"function","function":{"name":"get_weather","description":"Weather"}}]"#
        let plain = try parse(#"{"messages":[{"role":"user","content":"Hi"}]}"#)
        let offered = try parse(#"{"messages":[{"role":"user","content":"Hi"}],"# + tools + "}")
        let off = try parse(#"{"messages":[{"role":"user","content":"Hi"}],"tool_choice":"none","# + tools + "}")
        let used = try parse(#"{"messages":[{"role":"user","content":"Hi"},{"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function","function":{"name":"get_weather","arguments":"{}"}}]},{"role":"tool","tool_call_id":"c1","content":"Sunny"}]}"#)
        for r in [plain, offered, off, used] { XCTAssertNil(LocalAPICore.toolsProblem(r, blocked: false)) }
        for r in [plain, off] { XCTAssertNil(LocalAPICore.toolsProblem(r, blocked: true)) }
        for r in [offered, used] { XCTAssertTrue(try XCTUnwrap(LocalAPICore.toolsProblem(r, blocked: true)).contains("Phone tools")) }
        let entry = (LocalAPICore.models(created: 1, tools: false)["data"] as! [[String: Any]])[0]
        XCTAssertEqual(((entry["capabilities"] as! [String: Any])["limits"] as! [String: Any])["tools"] as? Bool, false)
    }

    func testModelsAdvertisesContextWindowWhenProvided() throws {
        let plain = LocalAPICore.models(created: 123)
        let plainEntry = try XCTUnwrap((plain["data"] as? [[String: Any]])?.first)
        XCTAssertNil(plainEntry["context_length"])
        XCTAssertNil(plainEntry["max_model_len"])

        let withCtx = LocalAPICore.models(created: 123, contextWindow: 4096)
        let entry = try XCTUnwrap((withCtx["data"] as? [[String: Any]])?.first)
        XCTAssertEqual(entry["context_length"] as? Int, 4096)
        XCTAssertEqual(entry["max_model_len"] as? Int, 4096)
        let limits = try XCTUnwrap((entry["capabilities"] as? [String: Any])?["limits"] as? [String: Any])
        XCTAssertEqual(limits["context_window"] as? Int, 4096)
        // The tool capabilities stay beside the context window.
        XCTAssertEqual(limits["tools"] as? Bool, true)
        XCTAssertEqual((entry["capabilities"] as? [String: Any])?["text_generation"] as? Bool, true)
    }

    // MARK: - Phase 1: Request Decoding (tools, tool_choice, tool messages, JSONValue)

    func testJSONValueFidelityAndRoundTrip() throws {
        // Bool must never coerce to Int 1/0 (NSNumber bridging pitfall on Darwin).
        let rawJSON = #"{"null_v":null,"bool_t":true,"bool_f":false,"int_pos":10,"int_neg":-5,"dbl":0.5,"str":"123","arr":[1,true,"x",null],"obj":{"slot":2,"force":false}}"#
        let obj = try JSONSerialization.jsonObject(with: Data(rawJSON.utf8))
        guard let value = LocalAPICore.JSONValue(any: obj), case .object(let dict) = value else {
            return XCTFail("Expected object JSONValue")
        }
        XCTAssertEqual(dict["null_v"], .null)
        XCTAssertEqual(dict["bool_t"], .bool(true))
        XCTAssertEqual(dict["bool_f"], .bool(false))
        XCTAssertEqual(dict["int_pos"], .int(10))
        XCTAssertEqual(dict["int_neg"], .int(-5))
        XCTAssertEqual(dict["dbl"], .double(0.5))
        XCTAssertEqual(dict["str"], .string("123"))
        XCTAssertEqual(dict["arr"], .array([.int(1), .bool(true), .string("x"), .null]))
        XCTAssertEqual(dict["obj"], .object(["slot": .int(2), "force": .bool(false)]))

        // Direct Swift values (including Bool vs Int distinction).
        XCTAssertEqual(LocalAPICore.JSONValue(any: true), .bool(true))
        XCTAssertEqual(LocalAPICore.JSONValue(any: false), .bool(false))
        XCTAssertEqual(LocalAPICore.JSONValue(any: 1), .int(1))
        XCTAssertEqual(LocalAPICore.JSONValue(any: 0), .int(0))
        XCTAssertEqual(LocalAPICore.JSONValue(any: NSNull()), .null)
        XCTAssertNil(LocalAPICore.JSONValue(any: Double.nan))
        XCTAssertNil(LocalAPICore.JSONValue(any: Double.infinity))

        // toFoundation() preserves CFBoolean identity for booleans.
        let foundationBool = LocalAPICore.JSONValue.bool(true).toFoundation() as! NSNumber
        XCTAssertEqual(CFGetTypeID(foundationBool), CFBooleanGetTypeID())
        let foundationInt = LocalAPICore.JSONValue.int(1).toFoundation() as! NSNumber
        XCTAssertNotEqual(CFGetTypeID(foundationInt), CFBooleanGetTypeID())

        // Round-trip through toFoundation() and canonical jsonString().
        let roundTripped = LocalAPICore.JSONValue(any: value.toFoundation())
        XCTAssertEqual(roundTripped, value)
        let encoded = value.jsonString()
        XCTAssertEqual(
            encoded,
            #"{"arr":[1,true,"x",null],"bool_f":false,"bool_t":true,"dbl":0.5,"int_neg":-5,"int_pos":10,"null_v":null,"obj":{"force":false,"slot":2},"str":"123"}"#
        )
        let reparsed = try JSONSerialization.jsonObject(with: Data(encoded.utf8))
        XCTAssertEqual(LocalAPICore.JSONValue(any: reparsed), value)

        // String escaping in jsonString().
        XCTAssertEqual(LocalAPICore.JSONValue.string("a\"b\nc\\d").jsonString(), "\"a\\\"b\\nc\\\\d\"")
    }

    func testChatRequestPlainBackwardCompatibility() throws {
        let body = #"{"messages":[{"role":"system","content":"Be brief."},{"role":"user","content":"Hello"}]}"#
        let r = try LocalAPICore.chatRequest(Data(body.utf8)).get()
        XCTAssertEqual(r.tools, [])
        XCTAssertEqual(r.toolChoice, .auto)
        XCTAssertEqual(r.maxTokens, 768)
        XCTAssertEqual(r.temperature, 0.7, accuracy: 0.0001)
        XCTAssertFalse(r.stream)
        XCTAssertEqual(r.messages, [
            LocalAPICore.Message(role: "system", content: "Be brief."),
            LocalAPICore.Message(role: "user", content: "Hello"),
        ])
        let legacyMsg = LocalAPICore.Message(role: "user", content: "Just this")
        XCTAssertNil(legacyMsg.toolCallID)
        XCTAssertNil(legacyMsg.name)
        XCTAssertEqual(legacyMsg.toolCalls, [])
        let legacyReq = LocalAPICore.ChatRequest(messages: [legacyMsg], maxTokens: 64, temperature: 0.2, stream: false)
        XCTAssertEqual(legacyReq.tools, [])
        XCTAssertEqual(legacyReq.toolChoice, .auto)
    }

    func testChatRequestDecodesToolsIncludingManageChestSchema() throws {
        let body = #"""
        {
          "model": "qwen4-35b-a3b",
          "messages": [{"role": "user", "content": "Put 16 cobblestone in the chest."}],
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
                    "mode": {"type": "string", "enum": ["deposit", "withdraw"]},
                    "note": {"type": ["string", "null"], "default": null},
                    "ratio": {"type": "number", "default": 0.5}
                  },
                  "required": ["x", "y", "z", "items"]
                }
              }
            },
            {
              "type": "function",
              "function": {
                "name": "get_time"
              }
            }
          ]
        }
        """#
        let r = try LocalAPICore.chatRequest(Data(body.utf8)).get()
        XCTAssertEqual(r.tools.count, 2)
        XCTAssertEqual(r.toolChoice, .auto)

        let chest = r.tools[0]
        XCTAssertEqual(chest.name, "manage_chest")
        XCTAssertEqual(chest.description, "Move items into or out of a chest")
        guard let params = chest.parameters,
              case .object(let props) = params["properties"],
              case .object(let note) = props["note"],
              case .object(let ratio) = props["ratio"],
              case .object(let mode) = props["mode"],
              case .object(let items) = props["items"],
              case .object(let itemSchema) = items["items"],
              case .array(let req) = params["required"] else {
            return XCTFail("Unexpected manage_chest schema shape")
        }
        XCTAssertEqual(note["type"], .array([.string("string"), .string("null")]))
        XCTAssertEqual(note["default"], .null)
        XCTAssertEqual(ratio["default"], .double(0.5))
        XCTAssertEqual(mode["enum"], .array([.string("deposit"), .string("withdraw")]))
        XCTAssertEqual(itemSchema["required"], .array([.string("item"), .string("count")]))
        XCTAssertEqual(req, [.string("x"), .string("y"), .string("z"), .string("items")])

        let getTime = r.tools[1]
        XCTAssertEqual(getTime.name, "get_time")
        XCTAssertNil(getTime.description)
        XCTAssertNil(getTime.parameters)
    }

    func testChatRequestDecodesToolChoiceVariants() throws {
        let baseTools = #"[{"type":"function","function":{"name":"ping"}}]"#
        let omitted = try LocalAPICore.chatRequest(Data(#"{"messages":[{"role":"user","content":"hi"}],"tools":\#(baseTools)}"#.utf8)).get()
        XCTAssertEqual(omitted.toolChoice, .auto)

        let nullChoice = try LocalAPICore.chatRequest(Data(#"{"messages":[{"role":"user","content":"hi"}],"tools":\#(baseTools),"tool_choice":null}"#.utf8)).get()
        XCTAssertEqual(nullChoice.toolChoice, .auto)

        for (raw, expected): (String, LocalAPICore.ToolChoice) in [
            (#""auto""#, .auto),
            (#""none""#, .none),
            (#""required""#, .required),
            (#"{"type":"function","function":{"name":"ping"}}"#, .function("ping")),
        ] {
            let body = #"{"messages":[{"role":"user","content":"hi"}],"tools":\#(baseTools),"tool_choice":\#(raw)}"#
            let r = try LocalAPICore.chatRequest(Data(body.utf8)).get()
            XCTAssertEqual(r.toolChoice, expected, raw)
        }
    }

    func testChatRequestDecodesAssistantToolCallsAndToolResultMessages() throws {
        let body = #"""
        {
          "messages": [
            {"role": "system", "content": "You are helpful."},
            {"role": "user", "content": "Move cobblestone."},
            {
              "role": "assistant",
              "content": "Running tools.",
              "tool_calls": [
                {
                  "id": "call_abc123",
                  "type": "function",
                  "function": {
                    "name": "manage_chest",
                    "arguments": "{\"x\":10,\"dry_run\":true}"
                  }
                },
                {
                  "id": "call_def456",
                  "type": "function",
                  "function": {
                    "name": "get_time",
                    "arguments": {"utc": true, "offset": 0}
                  }
                }
              ]
            },
            {
              "role": "assistant",
              "content": null,
              "tool_calls": [
                {"id": "call_null", "type": "function", "function": {"name": "get_time", "arguments": "{}"}}
              ]
            },
            {
              "role": "tool",
              "tool_call_id": "call_abc123",
              "name": "manage_chest",
              "content": "Moved 16 cobblestone."
            },
            {
              "role": "tool",
              "tool_call_id": "call_def456",
              "content": [{"type": "text", "text": "12:00 "}, {"type": "text", "text": "UTC"}]
            }
          ]
        }
        """#
        let r = try LocalAPICore.chatRequest(Data(body.utf8)).get()
        XCTAssertEqual(r.messages.count, 6)

        let assistant = r.messages[2]
        XCTAssertEqual(assistant.role, "assistant")
        XCTAssertEqual(assistant.content, "Running tools.")
        XCTAssertEqual(assistant.toolCalls, [
            LocalAPICore.ToolCall(id: "call_abc123", name: "manage_chest", arguments: #"{"x":10,"dry_run":true}"#),
            LocalAPICore.ToolCall(id: "call_def456", name: "get_time", arguments: #"{"offset":0,"utc":true}"#),
        ])

        let assistantNull = r.messages[3]
        XCTAssertEqual(assistantNull.content, "")
        XCTAssertEqual(assistantNull.toolCalls.count, 1)

        let tool1 = r.messages[4]
        XCTAssertEqual(tool1.role, "tool")
        XCTAssertEqual(tool1.toolCallID, "call_abc123")
        XCTAssertEqual(tool1.name, "manage_chest")
        XCTAssertEqual(tool1.content, "Moved 16 cobblestone.")

        let tool2 = r.messages[5]
        XCTAssertEqual(tool2.role, "tool")
        XCTAssertEqual(tool2.toolCallID, "call_def456")
        XCTAssertNil(tool2.name)
        XCTAssertEqual(tool2.content, "12:00 UTC")
    }

    func testChatRequestAllowsLastRoleToolButRejectsSystemOrAssistant() {
        let ok = LocalAPICore.chatRequest(Data(#"{"messages":[{"role":"user","content":"hi"},{"role":"tool","tool_call_id":"call_1","content":"ok"}]}"#.utf8))
        if case .failure(let err) = ok { XCTFail("Expected success for trailing tool message, got \(err)") }

        for bad in ["assistant", "system", "developer"] {
            let res = LocalAPICore.chatRequest(Data(#"{"messages":[{"role":"\#(bad)","content":"x"}]}"#.utf8))
            if case .success = res { XCTFail("Expected error for trailing role '\(bad)'") }
        }
    }

    func testChatRequestRejectsMalformedToolsToolChoiceAndToolCalls() {
        let badPayloads: [(String, String)] = [
            ("tools not array", #"{"messages":[{"role":"user","content":"hi"}],"tools":{}}"#),
            ("tool entry not object", #"{"messages":[{"role":"user","content":"hi"}],"tools":["x"]}"#),
            ("tool wrong type", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"code","function":{"name":"f"}}]}"#),
            ("tool missing type", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"function":{"name":"f"}}]}"#),
            ("tool missing function", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function"}]}"#),
            ("tool empty name", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"  "}}]}"#),
            ("tool duplicate name", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"dup"}},{"type":"function","function":{"name":"dup"}}]}"#),
            ("tool bad description", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"f","description":42}}]}"#),
            ("tool bad parameters", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"f","parameters":[]}}]}"#),
            ("tool params wrong type", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"f","parameters":{"type":"array","properties":{}}}}]}"#),
            ("tool params bad required", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"f","parameters":{"type":"object","required":"q"}}}]}"#),
            ("tool params bad property", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"f","parameters":{"type":"object","properties":{"q":"bad"}}}}]}"#),
            ("tool params empty prop name", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"f","parameters":{"type":"object","properties":{"":{"type":"string"}}}}}]}"#),
            ("tool params bad items", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"f","parameters":{"type":"object","properties":{"t":{"type":"array","items":"bad"}}}}}]}"#),
            ("tool params bad enum", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"f","parameters":{"type":"object","properties":{"q":{"type":"string","enum":"x"}}}}}]}"#),
            ("tool params empty enum", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"f","parameters":{"type":"object","properties":{"q":{"type":"string","enum":[]}}}}}]}"#),
            ("tool_choice required without tools", #"{"messages":[{"role":"user","content":"hi"}],"tool_choice":"required"}"#),
            ("tool params empty type array", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"f","parameters":{"type":"object","properties":{"q":{"type":[]}}}}}]}"#),
            ("tool_choice unknown string", #"{"messages":[{"role":"user","content":"hi"}],"tool_choice":"maybe"}"#),
            ("tool_choice wrong scalar", #"{"messages":[{"role":"user","content":"hi"}],"tool_choice":123}"#),
            ("tool_choice wrong type", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"f"}}],"tool_choice":{"type":"other","function":{"name":"f"}}}"#),
            ("tool_choice empty name", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"f"}}],"tool_choice":{"type":"function","function":{"name":""}}}"#),
            ("tool_choice unknown function", #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"f"}}],"tool_choice":{"type":"function","function":{"name":"missing"}}}"#),
            ("tool_calls non-empty on non-assistant", #"{"messages":[{"role":"user","content":"hi","tool_calls":[{"id":"c1","type":"function","function":{"name":"f","arguments":"{}"}}]}]}"#),
            ("assistant tool_calls not array", #"{"messages":[{"role":"assistant","content":null,"tool_calls":{}},{"role":"user","content":"hi"}]}"#),
            ("assistant tool_call missing id", #"{"messages":[{"role":"assistant","content":null,"tool_calls":[{"type":"function","function":{"name":"f","arguments":"{}"}}]},{"role":"user","content":"hi"}]}"#),
            ("assistant tool_call missing type", #"{"messages":[{"role":"assistant","content":null,"tool_calls":[{"id":"c1","function":{"name":"f","arguments":"{}"}}]},{"role":"user","content":"hi"}]}"#),
            ("assistant tool_call missing name", #"{"messages":[{"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function","function":{"arguments":"{}"}}]},{"role":"user","content":"hi"}]}"#),
            ("assistant tool_call bad type", #"{"messages":[{"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"other","function":{"name":"f","arguments":"{}"}}]},{"role":"user","content":"hi"}]}"#),
            ("assistant tool_call missing arguments", #"{"messages":[{"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function","function":{"name":"f"}}]},{"role":"user","content":"hi"}]}"#),
            ("assistant tool_call bad arguments", #"{"messages":[{"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function","function":{"name":"f","arguments":42}}]},{"role":"user","content":"hi"}]}"#),
            ("tool message missing id", #"{"messages":[{"role":"tool","content":"ok"}]}"#),
            ("tool message empty id", #"{"messages":[{"role":"tool","tool_call_id":"","content":"ok"}]}"#),
            ("tool message non-string name", #"{"messages":[{"role":"tool","tool_call_id":"c1","name":123,"content":"ok"}]}"#),
            ("tool message empty name", #"{"messages":[{"role":"tool","tool_call_id":"c1","name":"","content":"ok"}]}"#),
            ("tool message missing content", #"{"messages":[{"role":"tool","tool_call_id":"c1"}]}"#),
            ("tool message null content", #"{"messages":[{"role":"tool","tool_call_id":"c1","content":null}]}"#),
            ("tool message bad content type", #"{"messages":[{"role":"tool","tool_call_id":"c1","content":123}]}"#),
            ("tool message text part missing text", #"{"messages":[{"role":"tool","tool_call_id":"c1","content":[{"type":"text"}]}]}"#),
            ("tool message image part", #"{"messages":[{"role":"tool","tool_call_id":"c1","content":[{"type":"image_url","image_url":{"url":"x"}}]}]}"#),
        ]
        for (label, json) in badPayloads {
            switch LocalAPICore.chatRequest(Data(json.utf8)) {
            case .success:
                XCTFail("Expected APIError for: \(label)")
            case .failure(let err):
                XCTAssertFalse(err.message.isEmpty, "Empty error message for: \(label)")
            }
        }
    }

    // MARK: - Phase 2: Compact Tool-Schema Prompt Injection

    func testPromptBackwardCompatibilityWhenNoToolsOrToolChoiceNone() {
        let msgs = [
            LocalAPICore.Message(role: "system", content: "Be concise."),
            LocalAPICore.Message(role: "user", content: "Hi"),
            LocalAPICore.Message(role: "assistant", content: "Hello!"),
            LocalAPICore.Message(role: "user", content: "Capital of Finland?"),
        ]
        let baseline = LocalAPICore.prompt(for: msgs)
        XCTAssertEqual(LocalAPICore.prompt(for: msgs, tools: []), baseline)
        XCTAssertEqual(LocalAPICore.prompt(for: msgs, tools: [], toolChoice: .auto), baseline)

        let tool = LocalAPICore.ToolDefinition(name: "ping", description: "Ping host")
        XCTAssertEqual(LocalAPICore.prompt(for: msgs, tools: [tool], toolChoice: .none), baseline)
    }

    func testPromptWithToolsRendersCompactSchemaAndNoPhoneToolLeakage() throws {
        let body = #"""
        {
          "messages": [
            {"role": "system", "content": "You are a Minecraft bot."},
            {"role": "user", "content": "Deposit 16 cobblestone."}
          ],
          "tools": [
            {
              "type": "function",
              "function": {
                "name": "manage_chest",
                "description": "Move items in/out of a chest",
                "parameters": {
                  "type": "object",
                  "properties": {
                    "note": {"type": ["string", "null"]},
                    "mode": {"type": "string", "enum": ["deposit", "withdraw"]},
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
                    "x": {"type": "integer", "description": "Chest X"},
                    "dry_run": {"type": "boolean"}
                  },
                  "required": ["x", "items"]
                }
              }
            },
            {
              "type": "function",
              "function": {
                "name": "get_time",
                "description": "Get server time"
              }
            }
          ]
        }
        """#
        let req = try LocalAPICore.chatRequest(Data(body.utf8)).get()
        let p = LocalAPICore.prompt(for: req.messages, tools: req.tools, toolChoice: req.toolChoice)

        XCTAssertTrue(p.contains("You are a Minecraft bot."))
        XCTAssertTrue(p.contains("<tool_call>"))
        XCTAssertTrue(p.contains("<function=get_weather>"))
        XCTAssertTrue(p.contains("<parameter=city>"))
        XCTAssertFalse(p.contains("TOOL_NAME"))
        XCTAssertFalse(p.contains("PARAM_NAME"))
        XCTAssertFalse(p.contains("\nVALUE\n"))
        XCTAssertTrue(p.contains("Call a tool only when needed"))
        XCTAssertTrue(p.contains("manage_chest"))
        XCTAssertTrue(p.contains("Move items in/out of a chest"))
        XCTAssertTrue(p.contains("items: array<object{count:integer, item:string}> (required)"))
        XCTAssertTrue(p.contains("x: integer (required) — Chest X"))
        XCTAssertTrue(p.contains("dry_run: boolean (optional)"))
        XCTAssertTrue(p.contains("mode: enum[deposit|withdraw] (optional)"))
        XCTAssertTrue(p.contains("note: string|null (optional)"))
        XCTAssertTrue(p.contains("get_time: Get server time (no parameters)"))
        XCTAssertTrue(p.contains("Deposit 16 cobblestone."))

        // Required params appear before optional params.
        let xIdx = try XCTUnwrap(p.range(of: "x: integer (required)")?.lowerBound)
        let itemsIdx = try XCTUnwrap(p.range(of: "items: array<")?.lowerBound)
        let dryRunIdx = try XCTUnwrap(p.range(of: "dry_run: boolean (optional)")?.lowerBound)
        XCTAssertLessThan(itemsIdx, xIdx)
        XCTAssertLessThan(xIdx, dryRunIdx)

        // Zero phone-tool leakage.
        for phoneTool in ["set_timer", "set_alarm", "add_event", "save_note", "gmail_search", "slack_send", "where_am_i", "run_shortcut"] {
            XCTAssertFalse(p.contains(phoneTool), "Leaked phone tool name '\(phoneTool)' into API prompt")
        }
    }

    func testPromptToolChoiceRequiredAndNamedFunctionFiltering() throws {
        let tools = [
            LocalAPICore.ToolDefinition(
                name: "go_to",
                description: "Move to coords",
                parameters: [
                    "type": .string("object"),
                    "properties": .object(["x": .object(["type": .string("integer")])]),
                    "required": .array([.string("x")]),
                ]
            ),
            LocalAPICore.ToolDefinition(name: "look_around", description: "Inspect nearby blocks"),
        ]
        let msgs = [LocalAPICore.Message(role: "user", content: "Move to 10")]

        let requiredPrompt = LocalAPICore.prompt(for: msgs, tools: tools, toolChoice: .required)
        XCTAssertTrue(requiredPrompt.contains("MUST call at least one tool"))
        XCTAssertTrue(requiredPrompt.contains("go_to"))
        XCTAssertTrue(requiredPrompt.contains("look_around"))

        let namedPrompt = LocalAPICore.prompt(for: msgs, tools: tools, toolChoice: .function("go_to"))
        XCTAssertTrue(namedPrompt.contains("MUST call only the go_to tool"))
        XCTAssertTrue(namedPrompt.contains("go_to"))
        XCTAssertFalse(namedPrompt.contains("look_around"))
    }

    func testPromptSerializesAssistantToolCallsAndTrailingToolResults() {
        let tool = LocalAPICore.ToolDefinition(name: "get_weather", description: "Weather lookup")
        let msgs = [
            LocalAPICore.Message(role: "system", content: "Be helpful."),
            LocalAPICore.Message(role: "user", content: "Weather in Paris and Oslo?"),
            LocalAPICore.Message(
                role: "assistant",
                content: "Checking both.",
                toolCalls: [
                    .init(id: "call_1", name: "get_weather", arguments: #"{"city":"Paris"}"#),
                    .init(id: "call_2", name: "get_weather", arguments: #"{"city":"Oslo"}"#),
                ]
            ),
            LocalAPICore.Message(role: "tool", content: "Paris: 18C sunny", toolCallID: "call_1", name: "get_weather"),
            LocalAPICore.Message(role: "tool", content: "Oslo: 4C cloudy", toolCallID: "call_2", name: "get_weather"),
        ]
        let p = LocalAPICore.prompt(for: msgs, tools: [tool], toolChoice: .auto)
        XCTAssertTrue(p.contains("User: Weather in Paris and Oslo?"))
        XCTAssertTrue(p.contains("Checking both."))
        XCTAssertTrue(p.contains(#"call_1"#))
        XCTAssertTrue(p.contains(#"get_weather({"city":"Paris"})"#))
        XCTAssertTrue(p.contains(#"get_weather({"city":"Oslo"})"#))
        XCTAssertTrue(p.contains("<tool_result get_weather, id=call_1>\nParis: 18C sunny\n</tool_result>"))
        XCTAssertTrue(p.contains("<tool_result get_weather, id=call_2>\nOslo: 4C cloudy\n</tool_result>"))
        XCTAssertFalse(p.contains("Reply to the user's latest message:"))
        XCTAssertTrue(p.hasSuffix("Continue based on the tool result(s) above."))

        // Even with tool_choice: .none, history with tool messages must still render clearly without tool definitions.
        let pNone = LocalAPICore.prompt(for: msgs, tools: [tool], toolChoice: .none)
        XCTAssertFalse(pNone.contains("Available tools:"))
        XCTAssertFalse(pNone.contains("<tool_call>"))
        XCTAssertTrue(pNone.contains("Paris: 18C sunny"))
        XCTAssertTrue(pNone.contains("Oslo: 4C cloudy"))
    }

    func testPromptSixToolMinecraftSchemaStaysCompact() throws {
        let body = #"""
        {
          "messages": [{"role": "user", "content": "Craft a stone pickaxe."}],
          "tools": [
            {"type":"function","function":{"name":"go_to","description":"Walk to coordinates","parameters":{"type":"object","properties":{"x":{"type":"integer"},"y":{"type":"integer"},"z":{"type":"integer"}},"required":["x","y","z"]}}},
            {"type":"function","function":{"name":"manage_chest","description":"Deposit or withdraw items","parameters":{"type":"object","properties":{"x":{"type":"integer"},"y":{"type":"integer"},"z":{"type":"integer"},"action":{"type":"string","enum":["deposit","withdraw"]},"items":{"type":"array","items":{"type":"object","properties":{"item":{"type":"string"},"count":{"type":"integer"}}}}},"required":["x","y","z","action","items"]}}},
            {"type":"function","function":{"name":"craft_item","description":"Craft items","parameters":{"type":"object","properties":{"item":{"type":"string"},"count":{"type":"integer"}},"required":["item"]}}},
            {"type":"function","function":{"name":"equip_item","description":"Equip item in hand or armor slot","parameters":{"type":"object","properties":{"item":{"type":"string"},"slot":{"type":"string","enum":["hand","offhand","head","torso","legs","feet"]}},"required":["item"]}}},
            {"type":"function","function":{"name":"chat","description":"Send a chat message","parameters":{"type":"object","properties":{"message":{"type":"string"}},"required":["message"]}}},
            {"type":"function","function":{"name":"look_around","description":"Observe nearby blocks and entities"}}
          ]
        }
        """#
        let req = try LocalAPICore.chatRequest(Data(body.utf8)).get()
        let p = LocalAPICore.prompt(for: req.messages, tools: req.tools, toolChoice: req.toolChoice)
        XCTAssertLessThan(p.count, 1600, "6-tool prompt grew too large: \(p.count) chars")
        XCTAssertTrue(p.contains("\nUser message:\nCraft a stone pickaxe."))

        // Single zero-arg tool_choice uses the zero-arg example format (no placeholder <parameter=>).
        let zeroArgBody = #"{"messages":[{"role":"user","content":"Look around."}],"tools":[{"type":"function","function":{"name":"look_around","description":"Scan nearby blocks"}}],"tool_choice":{"type":"function","function":{"name":"look_around"}}}"#
        let zeroReq = try LocalAPICore.chatRequest(Data(zeroArgBody.utf8)).get()
        let zeroPrompt = LocalAPICore.prompt(for: zeroReq.messages, tools: zeroReq.tools, toolChoice: zeroReq.toolChoice)
        XCTAssertTrue(zeroPrompt.contains("<function=check_status>\n</function>"))
        XCTAssertFalse(zeroPrompt.contains("<parameter="))
        XCTAssertFalse(zeroPrompt.contains("TOOL_NAME"))
        XCTAssertTrue(zeroPrompt.hasSuffix("\nUser message:\nLook around."))
    }

    // MARK: - Phase 5: /v1/models Capabilities

    func testModelsAdvertisesToolCallingCapabilities() throws {
        let payload = LocalAPICore.models(created: 123)
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let jsonString = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(jsonString.contains(#""tools":true"#))
        XCTAssertFalse(jsonString.contains(#""tool_choice_required""#))
        XCTAssertTrue(jsonString.contains(#""text_generation":true"#))

        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(decoded["object"] as? String, "list")
        let entry = try XCTUnwrap((decoded["data"] as? [[String: Any]])?.first)
        XCTAssertEqual(entry["id"] as? String, "qwen4-35b-a3b")
        XCTAssertEqual(entry["object"] as? String, "model")
        XCTAssertEqual(entry["created"] as? Int, 123)
        XCTAssertEqual(entry["owned_by"] as? String, "localfrontier")

        let caps = try XCTUnwrap(entry["capabilities"] as? [String: Any])
        let textGen = try XCTUnwrap(caps["text_generation"] as? NSNumber)
        XCTAssertEqual(CFGetTypeID(textGen), CFBooleanGetTypeID())
        XCTAssertTrue(textGen.boolValue)

        let limits = try XCTUnwrap(caps["limits"] as? [String: Any])
        let toolsCap = try XCTUnwrap(limits["tools"] as? NSNumber)
        XCTAssertEqual(CFGetTypeID(toolsCap), CFBooleanGetTypeID())
        XCTAssertTrue(toolsCap.boolValue)
        XCTAssertNil(limits["tool_choice_required"])

    }

    func testPromptUsesCompactSingleLineSignaturesForLargeToolLists() {
        let tools = (1...20).map { i in
            LocalAPICore.ToolDefinition(
                name: "tool_\(i)",
                description: "Perform action number \(i) in the world with detailed explanation that exceeds one hundred characters easily when repeated.",
                parameters: [
                    "type": .string("object"),
                    "properties": .object([
                        "x": .object(["type": .string("integer")]),
                        "label": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("x")]),
                ]
            )
        }
        let p = LocalAPICore.prompt(for: [.init(role: "user", content: "Do tool 1.")], tools: tools)
        XCTAssertTrue(p.contains("(* = required)"))
        XCTAssertTrue(p.contains("- tool_1(x:integer*, label:string): "))
        XCTAssertTrue(p.contains("..."))
        XCTAssertLessThan(p.count, 3500)
    }

    func testChatRequestAcceptsNullToolsNullToolCallsAndNonStringEnums() throws {
        let body = #"""
        {
          "messages": [
            {"role": "assistant", "content": "Hello", "tool_calls": null},
            {"role": "user", "content": "Pick a level", "tool_calls": null}
          ],
          "tools": null
        }
        """#
        let r1 = try LocalAPICore.chatRequest(Data(body.utf8)).get()
        XCTAssertTrue(r1.tools.isEmpty)
        XCTAssertEqual(r1.messages.count, 2)
        XCTAssertTrue(r1.messages[0].toolCalls.isEmpty)

        let enumBody = #"""
        {
          "messages": [{"role": "user", "content": "Set level 2"}],
          "tools": [{
            "type": "function",
            "function": {
              "name": "set_level",
              "parameters": {
                "type": "object",
                "properties": {
                  "level": {"type": "integer", "enum": [1, 2, 3]},
                  "mode": {"enum": ["fast", null, true]}
                },
                "required": ["level"]
              }
            }
          }]
        }
        """#
        let r2 = try LocalAPICore.chatRequest(Data(enumBody.utf8)).get()
        XCTAssertEqual(r2.tools.count, 1)
        let prompt = LocalAPICore.prompt(for: r2.messages, tools: r2.tools)
        XCTAssertTrue(prompt.contains("enum[1|2|3]"))
        XCTAssertTrue(prompt.contains("enum[fast|null|true]"))
    }

    func testChatRequestAcceptsRelaxedSchemasAndEmptyUserToolCalls() throws {
        let noTools = #"{"messages":[{"role":"user","content":"hi","tool_calls":[]}]}"#
        let r0 = try LocalAPICore.chatRequest(Data(noTools.utf8)).get()
        XCTAssertTrue(r0.messages[0].toolCalls.isEmpty)

        let body = #"""
        {
          "messages": [{"role": "user", "content": "check", "tool_calls": []}],
          "tools": [{
            "type": "function",
            "function": {
              "name": "relaxed",
              "parameters": {
                "type": "object",
                "required": null,
                "properties": {
                  "flag": true,
                  "arr_bool": {"type": "array", "items": true},
                  "arr_tuple": {"type": "array", "items": [{"type": "string"}, {"type": "integer"}]},
                  "meta": {"description": null, "enum": null, "items": null}
                }
              }
            }
          }]
        }
        """#
        let r1 = try LocalAPICore.chatRequest(Data(body.utf8)).get()
        XCTAssertEqual(r1.tools.count, 1)

        let nullProps = #"{"messages":[{"role":"user","content":"hi"}],"tools":[{"type":"function","function":{"name":"f","parameters":{"type":"object","properties":null}}}]}"#
        XCTAssertEqual(try LocalAPICore.chatRequest(Data(nullProps.utf8)).get().tools.count, 1)
    }

    func testSplitPromptSeparatesStaticSystemPrefixFromTurnBody() {
        // Plain single user message: no systemPrefix.
        let plain = LocalAPICore.splitPrompt(for: [.init(role: "user", content: "Just this")])
        XCTAssertNil(plain.systemPrefix)
        XCTAssertEqual(plain.userPrompt, "Just this")

        // System + tools + multi-turn conversation: static prefix split cleanly from dynamic turn body.
        let tools = [
            LocalAPICore.ToolDefinition(name: "go_to", description: "Walk to coords"),
            LocalAPICore.ToolDefinition(name: "look", description: "Look around"),
        ]
        let msgs = [
            LocalAPICore.Message(role: "system", content: "You are a Minecraft bot."),
            LocalAPICore.Message(role: "user", content: "Start."),
            LocalAPICore.Message(role: "assistant", content: "", toolCalls: [.init(id: "c1", name: "look", arguments: "{}")]),
            LocalAPICore.Message(role: "tool", content: "Oak trees nearby", toolCallID: "c1", name: "look"),
            LocalAPICore.Message(role: "user", content: "Walk north."),
        ]
        let split = LocalAPICore.splitPrompt(for: msgs, tools: tools, toolChoice: .auto)
        let prefix = split.systemPrefix ?? ""
        XCTAssertTrue(prefix.contains("You are a Minecraft bot."))
        XCTAssertTrue(prefix.contains("Available tools:"))
        XCTAssertTrue(prefix.contains("go_to"))
        XCTAssertFalse(prefix.contains("set_timer"))
        XCTAssertFalse(split.userPrompt.contains("You are a Minecraft bot."))
        XCTAssertFalse(split.userPrompt.contains("Available tools:"))
        XCTAssertTrue(split.userPrompt.contains("Oak trees nearby"))
        XCTAssertTrue(split.userPrompt.hasSuffix("Walk north."))

        // Trailing role: "tool" message ends cleanly.
        let toolMsgs = Array(msgs.dropLast())
        let splitTool = LocalAPICore.splitPrompt(for: toolMsgs, tools: tools, toolChoice: .auto)
        XCTAssertNotNil(splitTool.systemPrefix)
        XCTAssertTrue(splitTool.userPrompt.hasSuffix("Continue based on the tool result(s) above."))

        // tool_choice: .none with no system message yields nil prefix.
        let noSysNone = LocalAPICore.splitPrompt(
            for: [.init(role: "user", content: "Hi")],
            tools: tools,
            toolChoice: .none
        )
        XCTAssertNil(noSysNone.systemPrefix)
        XCTAssertEqual(noSysNone.userPrompt, "Hi")
    }

    // MARK: Prometheus /metrics

    private func splitHTTP(_ data: Data) -> (head: String, body: String) {
        let raw = String(decoding: data, as: UTF8.self)
        let parts = raw.components(separatedBy: "\r\n\r\n")
        XCTAssertEqual(parts.count, 2, "Expected HTTP head and body separated by CRLFCRLF")
        return (parts[0], parts[1])
    }

    func testMetricsGetHeadersQueryAndMethods() {
        var calls = 0
        for target in ["/metrics", "/metrics?foo=bar&format=prometheus", "/metrics?"] {
            let reqBytes = Data("get \(target) HTTP/1.1\r\nHost: phone.local:8080\r\n\r\n".utf8)
            guard case .request(let req) = LocalAPICore.parse(reqBytes) else {
                return XCTFail("Failed to parse GET \(target)")
            }
            XCTAssertEqual(req.method, "GET")
            XCTAssertEqual(req.path, "/metrics")
            let res = LocalAPICore.metricsResponse(method: req.method) {
                calls += 1
                return LocalAPICore.MetricsSnapshot(
                    modelID: "qwen4-35b-a3b",
                    modelLoaded: true,
                    requestsRunning: 1,
                    requestsWaiting: 2,
                    requestsOK: 3,
                    requestsError: 1,
                    requestsCancelled: 4,
                    promptTokensTotal: 500,
                    generationTokensTotal: 250,
                    lastDecodeTokensPerSecond: 14.256,
                    lastPrefillTokensPerSecond: 120.5,
                    uptimeSeconds: 42.1,
                    deviceMemoryBytes: 4_000_000_000,
                    deviceMemoryPeakBytes: 4_500_000_000,
                    memoryAvailableBytes: 1_500_000_000,
                    thermalState: 0
                )
            }
            let (head, body) = splitHTTP(res)
            XCTAssertTrue(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
            XCTAssertTrue(head.contains("Content-Type: text/plain; version=0.0.4; charset=utf-8\r\n"))
            XCTAssertTrue(head.contains("Cache-Control: no-store\r\n"))
            XCTAssertTrue(head.contains("X-Content-Type-Options: nosniff\r\n"))
            XCTAssertTrue(head.contains("Content-Length: \(body.utf8.count)\r\n"))
            XCTAssertTrue(head.hasSuffix("\r\nConnection: close"))
            XCTAssertTrue(body.hasSuffix("\n"))
            XCTAssertTrue(body.contains("tensorfold:up 1\n"))
            XCTAssertTrue(body.contains("tensorfold:model_loaded 1\n"))
            XCTAssertTrue(body.contains("tensorfold:model_info{model=\"qwen4-35b-a3b\",backend=\"localfrontier-ios\"} 1\n"))
            XCTAssertTrue(body.contains("tensorfold:lanes 1\n"))
            XCTAssertTrue(body.contains("tensorfold:requests_running 1\n"))
            XCTAssertTrue(body.contains("tensorfold:requests_waiting 2\n"))
            XCTAssertTrue(body.contains("tensorfold:requests_total{outcome=\"ok\"} 3\n"))
            XCTAssertTrue(body.contains("tensorfold:requests_total{outcome=\"error\"} 1\n"))
            XCTAssertTrue(body.contains("tensorfold:requests_total{outcome=\"cancelled\"} 4\n"))
            XCTAssertTrue(body.contains("tensorfold:prompt_tokens_total 500\n"))
            XCTAssertTrue(body.contains("tensorfold:generation_tokens_total 250\n"))
            XCTAssertFalse(body.contains("tensorfold:prompt_tokens_cached_total"))
            XCTAssertTrue(body.contains("tensorfold:last_decode_tokens_per_second 14.26\n"))
            XCTAssertTrue(body.contains("tensorfold:last_prefill_tokens_per_second 120.50\n"))
            XCTAssertTrue(body.contains("tensorfold:uptime_seconds 42.10\n"))
            XCTAssertTrue(body.contains("tensorfold:device_memory_bytes 4000000000\n"))
            XCTAssertTrue(body.contains("tensorfold:device_memory_peak_bytes 4500000000\n"))
            XCTAssertTrue(body.contains("tensorfold:memory_available_bytes 1500000000\n"))
            XCTAssertTrue(body.contains("tensorfold:thermal_state 0\n"))
        }
        XCTAssertEqual(calls, 3)

        // Non-GET methods return 405 with Allow: GET and do not invoke snapshot closure.
        for method in ["POST", "PUT", "DELETE", "PATCH", "OPTIONS", "HEAD"] {
            let res = LocalAPICore.metricsResponse(method: method) {
                calls += 1
                return LocalAPICore.MetricsSnapshot()
            }
            let (head, body) = splitHTTP(res)
            XCTAssertTrue(head.hasPrefix("HTTP/1.1 405 Method Not Allowed\r\n"), method)
            XCTAssertTrue(head.contains("Allow: GET\r\n"), method)
            XCTAssertTrue(body.contains("Method not allowed."), method)
        }
        XCTAssertEqual(calls, 3)
    }

    func testMetricsAdversarialPathsDoNotMatch() {
        for bad in ["/metrics/", "/metrics/extra", "/METRICS", "//metrics", "/./metrics",
                    "/metrics/../v1/models", "/metrics;v=1", "/metrics#frag", "/%6metrics"] {
            let reqBytes = Data("GET \(bad) HTTP/1.1\r\nHost: x\r\n\r\n".utf8)
            guard case .request(let req) = LocalAPICore.parse(reqBytes) else {
                return XCTFail("Failed to parse \(bad)")
            }
            XCTAssertNotEqual(req.path, "/metrics", "Adversarial path must not match: \(bad)")
        }
    }

    func testMetricsEscapingSanitizationAndUTF8Length() {
        let evil = "m\"\\x\r\n# HELP fake\t\u{0001}é"
        XCTAssertEqual(LocalAPICore.escapePromLabel(evil), "m\\\"\\\\x\\n# HELP fake  é")
        let res = LocalAPICore.metricsResponse(method: "GET") {
            LocalAPICore.MetricsSnapshot(
                modelID: evil,
                modelLoaded: false,
                lanes: -1,
                requestsRunning: -2,
                requestsWaiting: -3,
                lastDecodeTokensPerSecond: .nan,
                lastPrefillTokensPerSecond: .infinity,
                uptimeSeconds: -.infinity,
                deviceMemoryBytes: 0,
                deviceMemoryPeakBytes: nil,
                memoryAvailableBytes: nil,
                thermalState: -1
            )
        }
        let (head, body) = splitHTTP(res)
        XCTAssertTrue(head.contains("Content-Length: \(body.utf8.count)\r\n"))
        XCTAssertNotEqual(body.utf8.count, body.count)
        XCTAssertTrue(body.contains("tensorfold:model_loaded 0\n"))
        XCTAssertTrue(body.contains("tensorfold:model_info{model=\"m\\\"\\\\x\\n# HELP fake  é\",backend=\"localfrontier-ios\"} 1\n"))
        XCTAssertFalse(body.contains("\n# HELP fake"))
        XCTAssertTrue(body.contains("tensorfold:lanes 0\n"))
        XCTAssertTrue(body.contains("tensorfold:requests_running 0\n"))
        XCTAssertTrue(body.contains("tensorfold:requests_waiting 0\n"))
        XCTAssertTrue(body.contains("tensorfold:uptime_seconds 0.00\n"))
        XCTAssertFalse(body.contains("NaN"))
        XCTAssertFalse(body.contains("Inf"))
        XCTAssertFalse(body.contains("last_decode_tokens_per_second"))
        XCTAssertFalse(body.contains("last_prefill_tokens_per_second"))
        XCTAssertFalse(body.contains("device_memory_bytes"))
        XCTAssertFalse(body.contains("device_memory_peak_bytes"))
        XCTAssertFalse(body.contains("memory_available_bytes"))
        XCTAssertFalse(body.contains("thermal_state"))
    }

    func testMetricsCountersMonotonicAndThreadSafe() {
        let counters = LocalAPICore.MetricsCounters(startedAtUptime: 100)
        counters.recordRequest(outcome: .ok, promptTokens: -5, generatedTokens: -2, decodeTokPerSec: .nan, prefillTokPerSec: .infinity)
        counters.recordRequest(outcome: .error, promptTokens: 40, generatedTokens: 10)
        counters.recordRequest(outcome: .cancelled, promptTokens: 20, generatedTokens: 5, decodeTokPerSec: 9.5, prefillTokPerSec: 88.25)

        let snap0 = counters.snapshot(modelID: nil, modelLoaded: false, requestsRunning: 0, requestsWaiting: 0, uptimeNow: 90)
        XCTAssertEqual(snap0.requestsOK, 1)
        XCTAssertEqual(snap0.requestsError, 1)
        XCTAssertEqual(snap0.requestsCancelled, 1)
        XCTAssertEqual(snap0.promptTokensTotal, 60)
        XCTAssertEqual(snap0.generationTokensTotal, 15)
        XCTAssertEqual(snap0.lastDecodeTokensPerSecond, 9.5)
        XCTAssertEqual(snap0.lastPrefillTokensPerSecond, 88.25)
        XCTAssertEqual(snap0.uptimeSeconds, 0)
        XCTAssertFalse(LocalAPICore.prometheusMetrics(snap0).contains("model_info"))

        let group = DispatchGroup()
        let q = DispatchQueue.global(qos: .userInitiated)
        for _ in 0..<8 {
            group.enter()
            q.async {
                for _ in 0..<250 {
                    counters.recordRequest(outcome: .ok, promptTokens: 3, generatedTokens: 2, decodeTokPerSec: 12.0)
                    _ = counters.snapshot(modelID: "m", modelLoaded: true, requestsRunning: 1, requestsWaiting: 0, uptimeNow: 150)
                }
                group.leave()
            }
        }
        group.wait()

        let final = counters.snapshot(modelID: "m", modelLoaded: true, requestsRunning: 0, requestsWaiting: 0, uptimeNow: 155)
        XCTAssertEqual(final.requestsOK, 2001)
        XCTAssertEqual(final.requestsError, 1)
        XCTAssertEqual(final.requestsCancelled, 1)
        XCTAssertEqual(final.promptTokensTotal, 6060)
        XCTAssertEqual(final.generationTokensTotal, 4015)
        XCTAssertEqual(final.uptimeSeconds, 55)
    }
}
