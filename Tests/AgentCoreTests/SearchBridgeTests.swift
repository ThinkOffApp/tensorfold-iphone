import Foundation
import XCTest
@testable import AgentCore

final class SearchBridgeTests: XCTestCase {
    func testDuoSearchTagsStaySilentAtEveryPrefix() {
        for name in ["gmail_search", "slack_search"] {
            let call = "<\(name)>\n<query>\nflight\n</query>\n</tool>"
            let parsed = AgentToolsCore.parse(call)
            XCTAssertEqual(parsed.calls, [.init(name: name, args: ["query": "flight"])])
            let shown = (1...call.count).map { AgentToolsCore.visible(String(call.prefix($0))) }
            XCTAssertNil(shown.first { !$0.isEmpty })
        }
    }

    func testKeepNormalTextAndFencedExamples() {
        for sample in ["<solar>Sun</solar>", "2 < 3", "The word gmail_search", "🐱\n" + "```" + "\n<slack_search>sample</slack_search>\n" + "```"] {
            XCTAssertEqual(AgentToolsCore.visible(sample), sample)
        }
        XCTAssertEqual(AgentToolsCore.visible("Checking 🔎 <slack_sear"), "Checking 🔎")
    }

    func testSlackQueryThroughParserToRequestAndResponse() throws {
        for reply in ["<slack_search><query>in:design launch</query></tool>",
                      "<tool_call> slack_search: in:design launch </tool_call>",
                      #"{"name":"slack_search","arguments":{"query":"in:design launch"}}"#] {
            let call = try XCTUnwrap(AgentToolsCore.parse(reply).calls.first)
            XCTAssertEqual(call.name, "slack_search")
            let data = try SlackCore.searchBody(call.arg("query"))
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
            XCTAssertEqual(obj["query"] as? String, "in:design launch")
            XCTAssertEqual(obj["content_types"] as? [String], ["messages"])
        }
        let row: [String:Any] = ["content":"Launch at noon","channel_id":"C1","author_user_id":"U1",
                                "message_ts":"123.456","context_messages":["before":[["text":"New schedule"]]]]
        let hits = try SlackCore.Hits(["ok":true,"results":["messages":[row]]])
        XCTAssertTrue(hits.summary.contains("Launch at noon"))
        let id = String(try XCTUnwrap(hits.summary.components(separatedBy: "id=").dropFirst().first).prefix(8))
        XCTAssertTrue(try hits.read(id).contains("New schedule"))
    }
}
