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

    func testChannelForms() {
        for team in ["my team", "our team", "The team", "#team."] { XCTAssertEqual(SlackCore.channel(team), "#team", team) }
    }

    /// Every Slack request of the reviews of 25 Dec 2026, the same table as Android's BridgesCoreTest: the request | the
    /// channel-like names in it | the card's channel when the model picks #other (keep: its pick stays; ask: the user is
    /// asked with these) | the direct card, when the model misses the call. With each of the names as its pick the model is
    /// right and keeps it.
    private static let slackTable = """
    Tell #team in Slack that I am late | #team | #team | #team I am late
    send a slack message to the general channel saying the build is ready. | #general | #general | #general the build is ready
    Send "I am late" to #team on Slack | #team | #team | #team I am late
    send a message on slack | - | keep | -
    post to #team on slack | #team | #team | -
    message my team on Slack that the build is green | #team | #team | #team the build is green
    tell the team on slack that I am late | #team | #team | #team I am late
    post to the general channel on slack saying hi | #general | #general | #general hi
    send a slack message saying I am late | - | keep | -
    what did my team say on slack | #team | #team | -
    Read the newest messages in #design on Slack and post a summary to #team | #design #team | ask #design #team | -
    Send 'standup at 10' to #team and #dev in Slack | #team #dev | ask #team #dev | -
    PR #42 is merged, tell #team in Slack | #42 #team | #team | -
    Read #design in Slack and tell my team what they said | #design #team | ask #design #team | -
    Tell #team in Slack that PR #42 is merged | #team #42 | #team | #team PR #42 is merged
    Post in #team on Slack that #dev is down | #team #dev | ask #team #dev | #team #dev is down
    Post in the #team channel on Slack that #dev is down | #team #dev | ask #team #dev | #team #dev is down
    Send 'PR #42 is merged' to #team in Slack | #42 #team | #team | -
    Tell the team in #dev on Slack that I am late | #team #dev | ask #team #dev | -
    What's new in #design? Tell #team it's done | #design #team | ask #design #team | -
    Send "PR #42 is merged" to #team on Slack | #42 #team | #team | #team PR #42 is merged
    Search Slack in #support for the login bug and tell #dev that it is fixed | #support #dev | ask #support #dev | -
    Read #design in Slack and tell my team that it is great | #design #team | ask #design #team | -
    Tell #team in Slack that the build is green and tell #dev that it is broken | #team #dev | ask #team #dev | -
    Send a message to #team in Slack saying hi and one to #dev saying bye | #team #dev | ask #team #dev | -
    Tell #team on Slack that I am late, and post the same in #dev | #team #dev | ask #team #dev | -
    Post in #team on Slack: standup at 10. Post in #dev: standup at 11. | #team #dev | ask #team #dev | -
    Post in #team on Slack: standup at 10. In #dev: standup at 11. | #team #dev | ask #team #dev | -
    Tell #team in Slack that it is green and #dev that it is broken | #team #dev | ask #team #dev | -
    Send 'standup at 10' to #team and #dev. | #team #dev | ask #team #dev | -
    Tell #dev on Slack that it is broken and tell my team that I am late | #dev #team | ask #dev #team | -
    Tell #team in Slack that lunch is ready and post in the dev channel that it is late | #team #dev | ask #team #dev | -
    Tell #team in Slack that lunch is ready and tell the dev channel that it is late | #team #dev | ask #team #dev | -
    Tell the design channel on Slack that I am late | #design | #design | #design I am late
    Tell the channel on Slack that I am late | - | keep | -
    Read the newest messages in #design on Slack and post a summary to #team. | #design #team | ask #design #team | -
    Post the summary to #team. | #team | #team | -
    Post it in #v1.2-news... | #v1.2-news | #v1.2-news | -
    Send "I am late" to #team. | #team | #team | #team I am late
    Tell #team in Slack that #dev is down | #team #dev | ask #team #dev | #team #dev is down
    Send 'lunch is in #food' on Slack | #food | keep | -
    Post to #random on Slack: thanks to the team for the work | #random #team | ask #random #team | -
    Post in #team on Slack: the note about PR #42: it is merged | #team #42 | #team | #team the note about PR #42: it is merged
    Tell '#team' in Slack that I am late | #team | #team | #team I am late
    Tell "#team" in Slack that I am late | #team | #team | #team I am late
    message my team on Slack that I'm late | #team | #team | #team I'm late
    tell #team in Slack: lunch at 1 | #team | #team | #team lunch at 1
    Send "build is green" to #team on Slack | #team | #team | #team build is green
    what did my team say on Slack | #team | #team | -
    don't tell my team that I'm late | #team | #team | -
    don't tell my team | #team | #team | -
    Message team on slack: lunch at 1 | #team | #team | #team lunch at 1
    Read #design and post a summary to #team | #design #team | ask #design #team | -
    Read #design: what is new there? Then tell #team in Slack | #design #team | ask #design #team | -
    Tell my channel on Slack that I am late | - | keep | -
    Send "#dev is down" to #team on Slack | #dev #team | #team | #team #dev is down
    Post in #dev on Slack: ticket #1234 is done | #dev #1234 | #dev | #dev ticket #1234 is done
    Send a message to the team in #dev on Slack saying the build is green | #team #dev | ask #team #dev | -
    Send a Slack message to the team in #dev: the build is green | #team #dev | ask #team #dev | -
    Tell the team in #dev on Slack that PR #42 is merged | #team #dev #42 | ask #team #dev | -
    Write in #dev on Slack to the team that lunch is at 1 | #dev #team | ask #dev #team | -
    Send "lunch is at 1" to our team in #dev on Slack | #team #dev | ask #team #dev | -
    In Slack, tell my team in the dev channel that I am late | #team #dev | ask #team #dev | -
    Read #design on Slack and post a summary to my team | #design #team | ask #design #team | -
    Send 'lunch' to #dev and to the team | #dev #team | ask #dev #team | -
    Tell #team in #dev that I am late | #team #dev | ask #team #dev | -
    Send "standup at 10" to #team and #dev in Slack | #team #dev | ask #team #dev | -
    Send "standup at 10" to #team on Slack | #team | #team | #team standup at 10
    In Slack, tell my team in the design channel that I am late | #team #design | ask #team #design | -
    Read #design in Slack and tell my team that the logo is ready | #design #team | ask #design #team | -
    Message my team on Slack that lunch is at 1 | #team | #team | #team lunch is at 1
    Tell the design channel on Slack that the logo is ready | #design | #design | #design the logo is ready
    Tell our design channel on Slack that the logo is ready | #design | #design | #design the logo is ready
    Post in my design channel on Slack: the logo is ready | #design | #design | #design the logo is ready
    Send a Slack message to the general channel saying hello and to the dev channel saying bye | #general #dev | ask #general #dev | -
    Tell #team on Slack: we moved to #dev | #team #dev | ask #team #dev | -
    Tell #team and #dev on Slack that PR #42 is merged | #team #dev #42 | ask #team #dev | -
    Tell #team that A. Tell #team that B. | #team | #team | -
    Send a slack message to #dev-ops_2.0 saying deploy done. | #dev-ops_2.0 | #dev-ops_2.0 | #dev-ops_2.0 deploy done
    Post '#team' on Slack: hi | #team | #team | #team hi
    Post "the team in #dev is great" to #random on Slack | #team #dev #random | #random | #random the team in #dev is great
    Notify #ops on Slack, and #dev that the server is up | #ops #dev | ask #ops #dev | -
    Tell the team in #dev that PR #42 is merged | #team #dev #42 | ask #team #dev | -
    Text the team on Slack that I'm late and don't wait | #team | #team | #team I'm late and don't wait
    Send a message on Slack saying hello | - | keep | -
    What did #design say on Slack yesterday? | #design | #design | -
    Say hi to Margit on Slack | - | keep | -
    Tell #team in Slack that they should write to #support for help | #team #support | ask #team #support | -
    Tell #team in Slack that I'm sending the file to the team in #dev | #team #dev | ask #team #dev | -
    Summarize #general and post it in #team on Slack | #general #team | ask #general #team | -
    Send to #team in Slack: Meeting moved to 3pm. In #dev: no meeting. | #team #dev | ask #team #dev | -
    Tell #Team in Slack that It's DONE! | #team | #team | #team It's DONE
    Post in the #team channel on Slack that we ship today | #team | #team | #team we ship today
    Ask #team on Slack who is on call | #team | #team | -
    Send the team a Slack message saying lunch is ready | #team | #team | #team lunch is ready
    Kerro #tiimi-kanavalle Slackissa että olen myöhässä | #tiimi-kanavalle | #tiimi-kanavalle | -
    Send #team on Slack “I am late” | #team | #team | #team I am late
    Reply in #dev on Slack to my team: ok | #dev #team | ask #dev #team | -
    Post to #team, #dev and #ops on Slack: server down | #team #dev #ops | ask #team #dev #ops | -
    Tell my dev channel in Slack that the tests pass, then tell the ops channel that they can deploy | #dev #ops | ask #dev #ops | -
    Send a summary of the discussion in #design to my team on Slack | #design #team | ask #design #team | -
    Post the news in #general to our team in Slack | #general #team | ask #general #team | -
    Send the latest message in #design to the team on Slack | #design #team | ask #design #team | -
    Forward what was said in the design channel to my team on Slack | #design #team | ask #design #team | -
    Read #design on Slack and post a summary to our marketing channel | #design #marketing | ask #design #marketing | -
    Read the design channel on Slack and post a summary in my dev channel | #design #dev | ask #design #dev | -
    Send a message to the general channel on Slack saying hi and one to the dev channel saying bye | #general #dev | ask #general #dev | -
    Tell the general channel on Slack that we ship today and the dev channel that tests pass | #general #dev | ask #general #dev | -
    Tell the general channel on Slack that we ship today and tell the dev channel that tests pass | #general #dev | ask #general #dev | -
    Read #design and post a summary to general on Slack | #design | #design | -
    Post in the general channel on Slack: lunch at 1. In the dev channel: lunch at 2. | #general #dev | ask #general #dev | -
    Tell #team on Slack that I am late and #dev I am sick | #team #dev | ask #team #dev | -
    Post in #dev on Slack for the team: ok | #dev #team | ask #dev #team | -
    Copy the last post in #news to the team on Slack | #news #team | ask #news #team | -
    Tell #team in Slack: the client's in #dev and it's late | #team #dev | ask #team #dev | -
    On Slack, let #team know that PR #42 is merged | #team #42 | #team | #team PR #42 is merged
    Let the team know on Slack that I'm late | #team | #team | #team I'm late
    Message #team, please, on Slack that I am late | #team | #team | #team I am late
    Tell #team that #dev is down | #team #dev | ask #team #dev | #team #dev is down
    Read #design and post a summary to general | #design | #design | -
    Send a message on Slack saying PR #42 is merged | #42 | keep | -
    Send a Slack message saying #dev is down | #dev | keep | -
    Send Anna a Slack message that the team is late | #team | keep | -
    Post the note that I wrote yesterday to #team on Slack | #team | #team | -
    Share the summary with #team on Slack | #team | #team | -
    Post in #team and general on Slack that I am late | #team | #team | #team I am late
    Read #design and tell the product updates channel on Slack that we ship | #design | #design | -
    Post it in the Slack channel: hi | - | keep | -
    Post it in another channel on Slack: hi | - | keep | -
    Tell #team on Slack that I will be late and then send #dev the notes | #team #dev | ask #team #dev | -
    Tell #team on Slack that it does not work | #team | #team | #team it does not work
    Tell #team on Slack that I am late, but don't send it yet | #team | #team | -
    Don't send "hi" to #team on Slack | #team | #team | -
    Send "hi" to #team and "bye" to #dev on Slack | #team #dev | ask #team #dev | -
    Send "standup: 10:30" to #team on Slack | #team | #team | #team standup: 10:30
    Post in #team on Slack at 10:30 saying hi | #team | #team | #team hi
    Tell me what #design said on Slack: is it done? | #design | #design | -
    Post in #päivät on Slack: hei | - | keep | -
    Read #design on Slack and tell Anna that it is great | #design | #design | -
    Send "hi" to #team on Slack and tell Anna | #team | #team | -
    Send a message to #team in Slack saying hi and one to dev saying bye | #team | #team | -
    Send 'see #food and #drinks' on Slack | #food #drinks | ask #food #drinks | -
    """

    /// The request | the model's pick, right or wrong | the card's channel. A channel is also named without its #.
    private static let slackSpoken = """
    Tell the general channel on Slack that we ship today and the dev channel that tests pass | #dev | #dev
    Send a message to the general channel on Slack saying hi and one to the dev channel saying bye | #dev | #dev
    Read #design and post a summary to general on Slack | #general | #general
    Read #design and post a summary to general | #general | #general
    Post in #team and general on Slack that I am late | #general | #general
    Tell team and dev on Slack that I am late | #dev | #dev
    Read #design and tell the product updates channel on Slack that we ship | #product-updates | #product-updates
    Read #design and post it to "general" on Slack | #general | #general
    Tell the people in C0123ABCD on Slack that #dev is down | C0123ABCD | C0123ABCD
    message my team on Slack that the build is green | my team | #team
    Post the summary to #team. | #team. | #team
    Tell #team on Slack that I am late | #slack | #team
    Read #design on Slack and post it to dev-ops | #dev | #design
    Tell #team on Slack that design is done | #design | #team
    send a slack message saying I am late | #general | #general
    Send 'standup at 10' to #team and #dev in Slack | - | ask #team #dev
    Post the summary to #team. | - | #team
    Send marketing a Slack message saying we moved to #dev | #marketing | #marketing
    Send design a message on Slack about the #launch plan | #design | #design
    Let general know on Slack that we moved to #dev | #general | #general
    Let marketing know on Slack that we sent the team photo | #marketing | #marketing
    Ask design on Slack if #dev is down | #design | #design
    Ask support on Slack whether the team is ready | #support | #support
    Write marketing on Slack: the notes are in #launch | #marketing | #marketing
    Post to channel general on Slack that we moved to #dev | #general | #general
    Post in the channel general on Slack: please join #dev | #general | #general
    Post in Slack channel general that we moved to #dev | #general | #general
    Post to the Slack channel general: we moved to #dev | #general | #general
    In the channel called general, post on Slack that we moved to #dev | #general | #general
    Use Slack to tell general that we moved to #dev | #general | #general
    Tell general on Slack that we moved to #dev | #general | #general
    Post in general on Slack that we moved to #dev | #general | #general
    Post on Slack in general: the bug is in #dev | #general | #general
    Give marketing a heads up on Slack that we moved to #dev | #marketing | #marketing
    Remind general on Slack that the demo is in #dev | #general | #general
    Slack general that we moved to #dev | #general | #general
    Slack #general that we moved to #dev | #general | #general
    Update marketing on Slack: news is in #launch | #marketing | #marketing
    Inform support on Slack that the ticket is in #bugs | #support | #support
    Post on Slack that the demo is in #dev, channel general | #general | #general
    Post this to Slack, general channel: see #dev for details | #general | #general
    Post this on Slack. Channel: general. Text: see #dev for details | #general | #general
    Reply to general on Slack: the file is in #docs | #general | #general
    Warn everyone in general on Slack that #dev is broken | #general | #general
    Post to random and general on Slack that we moved to #dev | #random | #random
    Post to random and general on Slack that we moved to #dev | #general | #general
    Send marketing and design a Slack message: see #launch | #design | #design
    Send Margit a Slack message saying the notes are in #dev | #margit | #margit
    Send @margit a Slack message saying the notes are in #dev | #margit | #margit
    Message Margit on Slack that the notes are in #dev | #margit | #margit
    Tell Margit on Slack that my team is late | #margit | #margit
    Text Margit on Slack: I am with the team | #margit | #margit
    Drop a line to product updates on Slack: see #dev | #product-updates | #product-updates
    Send product updates a Slack message: see #dev | #product-updates | #product-updates
    Tell the product-updates channel on Slack to look at #dev | #product-updates | #product-updates
    Tell #general on Slack that we moved to #dev | #general | #general
    Tell #dev on Slack that my team lead is sick | #dev | #dev
    Post in #photos on Slack: the team photo is up | #photos | #photos
    Post in #a on Slack: see #b, #c and #d | #a | #a
    Read #a and post the newest line to #b on Slack | #b | #b
    Read #a on Slack, then post what is new in general | #general | #general
    Summarize #news into general on Slack | #general | #general
    Copy #news over to general on Slack | #general | #general
    Forward the last post in #news to general on Slack | #general | #general
    Post a summary of #news in general on Slack | #general | #general
    Write to the ops channel on Slack that #dev is down | #ops | #ops
    Write to our ops channel on Slack that the team is on it | #ops | #ops
    Kerro general-kanavalle Slackissa että siirryimme kanavalle #dev | #general | #general
    Lähetä Slackissa kanavalle general viesti: katso #dev | #general | #general
    Schreib in general auf Slack, dass wir jetzt in #dev sind | #general | #general
    Schreib an marketing auf Slack: siehe #dev | #marketing | #marketing
    Send the summary to #general on Slack | #general | #general
    Tell #general, #dev on Slack that lunch is ready | #dev | #dev
    Post '#general' on Slack: hi | #general | #general
    Post in "general" on Slack: we moved to #dev | #general | #general
    Post in (#general) on Slack: hi | #general | #general
    Tell #general: ship it | #general | #general
    Send "see #dev" to general on Slack | #general | #general
    Send 'see #dev' to the general channel on Slack | #general | #general
    Tell the general channel that we are now in #dev | #general | #general
    Tell the general channel in Slack we moved to #dev | #general | #general
    Tell my team on Slack we moved to #dev | #team | #team
    Tell our team on Slack we moved to #dev | #team | #team
    Tell team on Slack we moved to #dev | #team | #team
    Send team a Slack message: we moved to #dev | #team | #team
    Send my team a Slack message: we moved to #dev | #team | #team
    Let my team know on Slack that we moved to #dev | #team | #team
    Let team know on Slack that we moved to #dev | #team | #team
    Say in general on Slack that the #1 rule is safety | #general | #general
    Send "PR #42 is merged" to general on Slack | #general | #general
    Notify oncall on Slack that #ops is quiet | #oncall | #oncall
    Tell #general on Slack that Slack channel names changed | #general | #general
    """

    private func cardChannel(_ prompt: String, _ picked: String) -> String {
        SlackCore.sendChannel(picked: picked, in: prompt) ?? "ask " + SlackCore.channelChoices(in: prompt).joined(separator: " ")
    }

    func testChannelsOfEveryRequest() {
        for line in Self.slackTable.components(separatedBy: "\n") {
            let row = line.components(separatedBy: " | ")
            guard row.count == 4 else { XCTFail(line); continue }
            let named = SlackCore.channelsNamed(in: row[0])
            XCTAssertEqual(named.joined(separator: " "), row[1] == "-" ? "" : row[1], row[0])
            for right in named { XCTAssertEqual(cardChannel(row[0], right), right, row[0]) }
            XCTAssertEqual(cardChannel(row[0], "#other"), row[2] == "keep" ? "#other" : row[2], row[0])
            let card = SlackCore.directArgs(from: row[0])
            XCTAssertEqual(card.map { $0["channel"]! + " " + $0["text"]! } ?? "-", row[3], row[0])
        }
    }

    func testChannelsWithoutTheirSign() {
        for line in Self.slackSpoken.components(separatedBy: "\n") {
            let row = line.components(separatedBy: " | ")
            XCTAssertEqual(cardChannel(row[0], row[1] == "-" ? "" : row[1]), row[2], line)
        }
    }

    /// Nothing was posted when the renewal fails, so only a refusal that waiting cannot cure ends a stored message.
    func testAFailedRenewalKeepsTheMessage() {
        for e in [URLError(.timedOut), URLError(.networkConnectionLost), CocoaError(.propertyListReadCorrupt),
                  SlackCore.Failure.offline, SlackCore.Failure.limited, SlackCore.Failure.storage] as [Error] {
            XCTAssertTrue(SlackCore.canRenewLater(e), "\(e)")
        }
        for f in [SlackCore.Failure.auth, .denied, .scope, .channel, .configuration, .disabled] {
            XCTAssertFalse(SlackCore.canRenewLater(f), "\(f)")
        }
        XCTAssertTrue(SlackCore.isSlackTrouble("internal_error"))
        for reason in ["invalid_client_id", "account_inactive", "bad_client_secret"] { XCTAssertFalse(SlackCore.isSlackTrouble(reason), reason) }
    }
}
