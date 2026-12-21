import Foundation
import XCTest
@testable import AgentCore

final class SlackCoreTests: XCTestCase {
    func testUserPKCE() throws {
        let v = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let url = try SlackCore.authorization(client:"123.456",state:"check",verifier:v)
        let fields = Dictionary(uniqueKeysWithValues: URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems!.map { ($0.name,$0.value ?? "") })
        XCTAssertEqual(url.host,"slack.com")
        XCTAssertEqual(fields["code_challenge"],"E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertEqual(fields["scope"],"")
        XCTAssertEqual(fields["user_scope"],SlackCore.scopes)
        XCTAssertEqual(fields["redirect_uri"],SlackCore.redirect)
        XCTAssertFalse(url.absoluteString.contains(v))
        XCTAssertFalse(url.absoluteString.contains("client_secret"))
        XCTAssertThrowsError(try SlackCore.authorization(client:"",state:"check",verifier:v))
    }
    func testSendChannelAndText() throws {
        XCTAssertEqual(SlackCore.channel("#Team"), "#team")
        XCTAssertEqual(SlackCore.channel(" launch-2027 "), "#launch-2027")
        XCTAssertEqual(SlackCore.channel("C0123ABCD"), "C0123ABCD")
        XCTAssertNil(SlackCore.channel(""))
        XCTAssertNil(SlackCore.channel("#team; drop"))
        XCTAssertNil(SlackCore.channel("the whole team"))
        XCTAssertNil(SlackCore.sendText("  \n "))
        XCTAssertEqual(SlackCore.sendText(" I'm offline on the flight. ")!, "I'm offline on the flight.")
        XCTAssertEqual(SlackCore.sendText(String(repeating: "a", count: 5000))!.count, 3000)
        let body = try JSONSerialization.jsonObject(with: SlackCore.sendBody(channel: "#team", text: "hi")) as? [String: String]
        XCTAssertEqual(body, ["channel": "#team", "text": "hi"])
        XCTAssertTrue(SlackCore.handles("slack_send"))
        XCTAssertTrue(SlackCore.scopes.contains("chat:write"))
        XCTAssertFalse(SlackCore.scopes.contains("chat:write.public"))
    }

    func testNotSentCodes() {
        XCTAssertTrue(SlackCore.notSent(.notConnectedToInternet))
        XCTAssertTrue(SlackCore.notSent(.cannotFindHost))
        XCTAssertFalse(SlackCore.notSent(.timedOut))
        XCTAssertFalse(SlackCore.notSent(.networkConnectionLost))
    }

    func testCallback() throws {
        XCTAssertEqual(try SlackCore.code(URL(string:"localfrontier://slack?code=a%2Bb&state=ok")!,state:"ok"), "a+b")
        XCTAssertEqual(try SlackCore.code(URL(string:"localfrontier://slack/?code=a&state=ok")!,state:"ok"), "a")
        XCTAssertEqual(SlackCore.shape(URL(string:"localfrontier://slack/?code=SECRET&state=ALSO#x")!),
                       "localfrontier://slack path=\"/\" params=[code,state] fragment=yes")
        for bad in ["localfrontier://other?code=a&state=ok","localfrontier://slack/path?code=a&state=ok",
                    "localfrontier://slack?code=a&state=no","localfrontier://slack?code=a&state=ok&state=ok",
                    "localfrontier://slack?error=denied&state=ok","https://slack?code=a&state=ok"] {
            XCTAssertThrowsError(try SlackCore.code(URL(string:bad)!,state:"ok"))
        }
    }
    func testRefusalReasons() {
        XCTAssertEqual(SlackCore.refusal(URL(string:"localfrontier://slack?error=access_denied&state=ok")!), "access_denied")
        XCTAssertEqual(SlackCore.refusal(URL(string:"localfrontier://slack?error=invalid_team_for_non_distributed_app&state=ok")!), "invalid_team_for_non_distributed_app")
        XCTAssertNil(SlackCore.refusal(URL(string:"localfrontier://slack?code=a&state=ok")!))
        XCTAssertNil(SlackCore.refusal(URL(string:"localfrontier://slack?error=%3Cscript%3E&state=ok")!))
        XCTAssertTrue(SlackCore.refusalMessage("invalid_team_for_non_distributed_app").contains("LocalFrontier workspace"))
        XCTAssertEqual(SlackCore.refusalMessage("odd_reason"), "Slack refused the sign-in (odd_reason).")
        XCTAssertTrue(SlackCore.isStale(URL(string:"localfrontier://slack?code=a&state=old")!, state:"new"))
        XCTAssertFalse(SlackCore.isStale(URL(string:"localfrontier://slack?code=a&state=new")!, state:"new"))
    }
    func testTokenRotation() throws {
        let user: [String:Any] = ["access_token":"sample","refresh_token":"next","expires_in":43200,"token_type":"user"]
        let s = try SlackCore.session(["ok":true,"authed_user":user],client:"123.456",refresh:false)
        XCTAssertEqual(s.refresh,"next")
        let top = user.merging(["ok":true]) { _,new in new }
        XCTAssertEqual(try SlackCore.session(top,client:s.client,refresh:true).access,"sample")
        XCTAssertThrowsError(try SlackCore.session(top,client:s.client,refresh:false))
        XCTAssertThrowsError(try SlackCore.session(["ok":true,"authed_user":["token_type":"bot"]],client:s.client,refresh:false))
        XCTAssertThrowsError(try SlackCore.session(["ok":false],client:s.client,refresh:true))
    }
    func testSearchAndRead() throws {
        let q = try SlackCore.searchBody(String(repeating:"😄",count:210))
        let fields = try JSONSerialization.jsonObject(with:q) as! [String:Any]
        XCTAssertEqual((fields["query"] as? String)?.count,200)
        XCTAssertEqual(fields["limit"] as? Int,5)
        XCTAssertThrowsError(try SlackCore.searchBody("  "))
        let row: [String:Any] = ["content":String(repeating:"b",count:230)+"tail","context_messages":["before":[["content":"before"]]]]
        let hits = try SlackCore.Hits(["ok":true,"results":["messages":Array(repeating:row,count:8)]])
        XCTAssertFalse(hits.summary.contains("tail"))
        XCTAssertEqual(hits.summary.components(separatedBy:"id=").count,6)
        let id = String(hits.summary.components(separatedBy:"id=")[1].prefix(8))
        XCTAssertTrue(try hits.read(id).contains("tail"))
        XCTAssertTrue(try hits.read(id).contains("before"))
        XCTAssertThrowsError(try hits.read(id,now:.distantFuture))
        XCTAssertThrowsError(try hits.read("unknown"))
        XCTAssertThrowsError(try SlackCore.Hits(["ok":false]))
    }
    func testToolsOptIn() {
        XCTAssertFalse(AgentToolsCore.systemBlock().contains("slack_"))
        let prompt = AgentToolsCore.systemBlock(slack:true)
        XCTAssertTrue(prompt.contains("slack_search") && prompt.contains("slack_read"))
        XCTAssertFalse(SlackCore.handles("slack_post"))
    }

    func testDirectArgs() {
        XCTAssertEqual(SlackCore.channel("my team"), "#team")
        XCTAssertEqual(SlackCore.directArgs(from: "message my team on Slack that I'm late"),
                       ["channel": "#team", "text": "I'm late"])
        XCTAssertEqual(SlackCore.directArgs(from: "tell #team in Slack: lunch at 1"),
                       ["channel": "#team", "text": "lunch at 1"])
        XCTAssertEqual(SlackCore.directArgs(from: "Send \"build is green\" to #team on Slack"),
                       ["channel": "#team", "text": "build is green"])
        XCTAssertNil(SlackCore.directArgs(from: "what did my team say on Slack"))
        XCTAssertNil(SlackCore.directArgs(from: "don't tell my team that I'm late"))
        XCTAssertNil(SlackCore.directArgs(from: "don't tell my team"))
    }

    func testChannelNamed() {
        XCTAssertEqual(SlackCore.channelNamed(in: "message my team on Slack that the build is green"), "#team")
        XCTAssertEqual(SlackCore.channelNamed(in: "Message team on slack: lunch at 1"), "#team")
        XCTAssertEqual(SlackCore.channelNamed(in: "tell the team on slack that I am late"), "#team")
        XCTAssertEqual(SlackCore.channelNamed(in: "Tell #team in Slack that I am late"), "#team")
        XCTAssertEqual(SlackCore.channelNamed(in: "post to the general channel on slack saying hi"), "#general")
        XCTAssertNil(SlackCore.channelNamed(in: "send a slack message saying I am late"))
        XCTAssertNil(SlackCore.channelNamed(in: "what did my team say on slack"))
    }
}
