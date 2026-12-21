import Foundation
import XCTest
@testable import AgentCore

final class GmailCoreTests: XCTestCase {
    func testPKCEChallengeMatchesRFC7636Vector() {
        // RFC 7636 Appendix B test vector
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(GmailCore.pkceChallenge(verifier: verifier), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testReversedClientSchemeValidAndInvalid() {
        XCTAssertEqual(
            GmailCore.reversedClientScheme(clientId: "123456-abcdef.apps.googleusercontent.com"),
            "com.googleusercontent.apps.123456-abcdef"
        )
        XCTAssertNil(GmailCore.reversedClientScheme(clientId: "not-a-google-client-id"))
        XCTAssertNil(GmailCore.reversedClientScheme(clientId: ".apps.googleusercontent.com"))
    }

    func testBuildAuthURLIsStrictlyReadOnlyWithPKCE() {
        let url = GmailCore.buildAuthURL(
            clientId: "123-abc.apps.googleusercontent.com",
            redirectURI: "com.googleusercontent.apps.123-abc:/oauth2redirect",
            state: "st_123",
            codeChallenge: "chal_456"
        )
        XCTAssertNotNil(url)
        let comps = URLComponents(url: url!, resolvingAgainstBaseURL: false)
        let map = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(map["scope"], "https://www.googleapis.com/auth/gmail.readonly")
        XCTAssertEqual(map["code_challenge_method"], "S256")
        XCTAssertEqual(map["code_challenge"], "chal_456")
        XCTAssertEqual(map["state"], "st_123")
        XCTAssertEqual(map["response_type"], "code")
        XCTAssertEqual(map["access_type"], "offline")
    }

    func testParseCallbackURLChecksStateAndErrors() {
        let ok = URL(string: "com.googleusercontent.apps.123:/oauth2redirect?code=auth_99&state=s1")!
        XCTAssertEqual(GmailCore.parseCallbackURL(ok, expectedState: "s1"), .success("auth_99"))
        XCTAssertEqual(GmailCore.parseCallbackURL(ok, expectedState: "wrong"), .failure(.stateMismatch))

        let denied = URL(string: "com.googleusercontent.apps.123:/oauth2redirect?error=access_denied&state=s1")!
        XCTAssertEqual(GmailCore.parseCallbackURL(denied, expectedState: "s1"), .failure(.authCancelled))
    }

    func testParseMessageSummaryAndMultipartBody() {
        let plainB64 = GmailCore.base64URLEncode(Data("Hello Sam,\n\nFlight AY123 departs at 09:30.".utf8))
        let htmlB64 = GmailCore.base64URLEncode(Data("<style>p{color:red}</style><p>Hello <b>HTML</b>&nbsp;&amp; friends</p>".utf8))

        let multipartJSON = """
        {
          "id": "msg_42",
          "snippet": "Flight AY123 &amp; details",
          "payload": {
            "mimeType": "multipart/alternative",
            "headers": [
              {"name": "From", "value": "Finnair <no-reply@finnair.com>"},
              {"name": "To", "value": "sam@example.com"},
              {"name": "Subject", "value": "Flight Confirmation"},
              {"name": "Date", "value": "Sat, 19 Dec 2026 10:00:00 +0200"}
            ],
            "parts": [
              {"mimeType": "text/html", "body": {"data": "\(htmlB64)"}},
              {"mimeType": "text/plain", "body": {"data": "\(plainB64)"}}
            ]
          }
        }
        """.data(using: .utf8)!

        let summary = GmailCore.parseMessageSummary(multipartJSON)
        XCTAssertEqual(summary?.id, "msg_42")
        XCTAssertEqual(summary?.from, "Finnair <no-reply@finnair.com>")
        XCTAssertEqual(summary?.subject, "Flight Confirmation")
        XCTAssertEqual(summary?.snippet, "Flight AY123 & details")

        // Prefers text/plain over text/html
        let detail = GmailCore.parseMessageDetail(multipartJSON)
        XCTAssertEqual(detail?.body, "Hello Sam,\n\nFlight AY123 departs at 09:30.")

        // Falls back to stripped text/html when text/plain is absent
        let htmlOnlyJSON = """
        {
          "id": "msg_43",
          "payload": {
            "mimeType": "text/html",
            "headers": [{"name": "Subject", "value": "HTML Only"}],
            "body": {"data": "\(htmlB64)"}
          }
        }
        """.data(using: .utf8)!
        let htmlDetail = GmailCore.parseMessageDetail(htmlOnlyJSON)
        XCTAssertEqual(htmlDetail?.body, "Hello HTML & friends")
    }

    func testAgentToolsSystemBlockAndValidationIncludeGmailOnlyWhenEnabled() {
        let off = AgentToolsCore.systemBlock(webSearch: false, places: false, gmail: false)
        XCTAssertFalse(off.contains("gmail_search"))
        XCTAssertFalse(off.contains("gmail_read"))

        let on = AgentToolsCore.systemBlock(webSearch: false, places: false, gmail: true)
        XCTAssertTrue(on.contains("gmail_search:"))
        XCTAssertTrue(on.contains("gmail_read:"))

        let searchCall = AgentToolsCore.Call(name: "gmail_search", args: ["query": "is:unread"])
        XCTAssertEqual(AgentToolsCore.validate(searchCall), .success(.gmailSearch(query: "is:unread")))

        let emptySearch = AgentToolsCore.Call(name: "gmail_search", args: [:])
        XCTAssertEqual(AgentToolsCore.validate(emptySearch), .success(.gmailSearch(query: "in:inbox")))

        let readCall = AgentToolsCore.Call(name: "gmail_read", args: ["id": "18f0a2b"])
        XCTAssertEqual(AgentToolsCore.validate(readCall), .success(.gmailRead(id: "18f0a2b")))

        let emptyRead = AgentToolsCore.Call(name: "gmail_read", args: [:])
        if case .failure = AgentToolsCore.validate(emptyRead) {} else { XCTFail("empty gmail_read id should fail") }
    }

    func testEntitiesPaddingAndHTMLInPlain() {
        let pre = GmailCore.unescapeHTML("Your trip&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj; it&#8217;s &#x2013; &rsquo;ok&hellip; &amp;co &bogus;")
        XCTAssertEqual(GmailCore.compact(pre, limit: 100), "Your trip it\u{2019}s \u{2013} \u{2019}ok\u{2026} &co &bogus;")
        XCTAssertEqual(GmailCore.compact(GmailCore.stripHTML("<!-- hidden --><head><title>T</title></head><b>Flight</b> AY123"), limit: 100),
                       "Flight AY123")
        XCTAssertTrue(GmailCore.looksLikeHTML("<!DOCTYPE html><html><body>x</body></html>"))
        XCTAssertTrue(GmailCore.looksLikeHTML("<p>a</p><p>b</p><p>c</p>"))
        XCTAssertFalse(GmailCore.looksLikeHTML("Price < 5 and a > b, see <https://x.y>"))
    }
}
