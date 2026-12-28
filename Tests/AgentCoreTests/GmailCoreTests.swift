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
        let plainB64 = GmailCore.base64URLEncode(Data("Hello Markus,\n\nFlight AY123 departs at 09:30.".utf8))
        let htmlB64 = GmailCore.base64URLEncode(Data("<style>p{color:red}</style><p>Hello <b>HTML</b>&nbsp;&amp; friends</p>".utf8))

        let multipartJSON = """
        {
          "id": "msg_42",
          "snippet": "Flight AY123 &amp; details",
          "payload": {
            "mimeType": "multipart/alternative",
            "headers": [
              {"name": "From", "value": "Finnair <no-reply@finnair.com>"},
              {"name": "To", "value": "markus@example.com"},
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
        XCTAssertEqual(detail?.body, "Hello Markus,\n\nFlight AY123 departs at 09:30.")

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

    func testLetterNamesBecomeLetters() {
        XCTAssertEqual(GmailCore.stripHTML("<p>G&uuml;ltig: 3. M&auml;rz 2027, &Ouml;sterreich, Stra&szlig;e, caf&eacute;</p>").trimmingCharacters(in: .whitespacesAndNewlines),
                       "Gültig: 3. März 2027, Österreich, Straße, café")
        XCTAssertEqual(GmailCore.unescapeHTML("kes&auml;kuuta &Auml;&auml; &AElig;&aelig;"), "kesäkuuta Ää Ææ")
        XCTAssertEqual(OutlookCore.stripHTML("3. M&auml;rz&nbsp;2027 &amp; mehr"), "3. März 2027 & mehr")
    }

    /// An email that could not be read is tried again, then counted; it is never "nothing matched".
    func testUnreadEmailsAreCounted() async throws {
        func mail(_ id: String) -> GmailCore.MessageSummary { .init(id: id, from: "a", subject: "s", date: "d", snippet: "t") }
        var asked: [String] = []
        let some = try await GmailCore.readEach(["a", "b", "gone", "c"]) { id in
            asked.append(id)
            if id == "gone" { return nil }
            if id == "b" || (id == "c" && asked.filter { $0 == "c" }.count == 1) { throw GmailCore.Failure.network("lost") }
            return mail(id)
        }
        XCTAssertEqual(some.found.map(\.id), ["a", "c"])
        XCTAssertEqual(some.missed, 1)
        XCTAssertEqual(asked, ["a", "b", "b", "gone", "c", "c"])
        let text = GmailCore.formatSearchForModel(query: "dentist", results: some.found, missed: some.missed)
        XCTAssertTrue(text.contains("1 more email matched but could not be read"), text)
        XCTAssertEqual(GmailCore.searchShown(query: "dentist", count: 2, missed: 1), "✉️ Gmail search \"dentist\" (2 emails, 1 could not be read)")
        XCTAssertEqual(GmailCore.searchShown(query: "dentist", count: 1, missed: 0), "✉️ Gmail search \"dentist\" (1 email)")

        for failure in [GmailCore.Failure.network("lost"), .badResponse] {
            do {
                _ = try await GmailCore.readEach(["a", "b"]) { _ in throw failure }
                XCTFail("all failed")
            } catch { XCTAssertEqual(error as? GmailCore.Failure, failure) }
        }
        var tries = 0
        do {
            _ = try await GmailCore.readEach(["a", "b"]) { _ in tries += 1; throw GmailCore.Failure.unauthorized }
            XCTFail("the sign-in ended")
        } catch { XCTAssertEqual(error as? GmailCore.Failure, .unauthorized) }
        XCTAssertEqual(tries, 1)
        let none = try await GmailCore.readEach([]) { mail($0) }
        XCTAssertTrue(none.found.isEmpty && none.missed == 0)
    }

    /// A connection that hangs: two emails with two tries each, then the rest is counted without a try.
    func testTwoEmailsWithoutAConnectionEndTheSearch() async throws {
        func mail(_ id: String) -> GmailCore.MessageSummary { .init(id: id, from: "a", subject: "s", date: "d", snippet: "t") }
        var asked: [String] = []
        let some = try await GmailCore.readEach(["a", "b", "c", "d", "e"]) { id in
            asked.append(id)
            if id == "a" { return mail(id) }
            throw GmailCore.Failure.network("timed out")
        }
        XCTAssertEqual(asked, ["a", "b", "b", "c", "c"])
        XCTAssertEqual(some.found.map(\.id), ["a"])
        XCTAssertEqual(some.missed, 4)
        asked = []
        do {
            _ = try await GmailCore.readEach(["a", "b", "c", "d", "e"]) { id in asked.append(id); throw GmailCore.Failure.network("timed out") }
            XCTFail("no connection")
        } catch { XCTAssertEqual(error as? GmailCore.Failure, .network("timed out")) }
        XCTAssertEqual(asked, ["a", "a", "b", "b"])
        // Not in a row, or Gmail answered: the others are still read.
        asked = []
        let mixed = try await GmailCore.readEach(["a", "b", "c", "d", "e"]) { id in
            asked.append(id)
            if id == "a" || id == "c" { throw GmailCore.Failure.network("lost") }
            if id == "d" { throw GmailCore.Failure.badResponse }
            return mail(id)
        }
        XCTAssertEqual(mixed.found.map(\.id), ["b", "e"])
        XCTAssertEqual(mixed.missed, 3)
        XCTAssertEqual(asked, ["a", "a", "b", "c", "c", "d", "d", "e"])
    }

    func testAPlusInAnAddressReachesGoogle() {
        let url = GmailCore.searchURL("from:anna+shop@example.com my order", limit: 5)?.absoluteString ?? ""
        XCTAssertTrue(url.contains("anna%2Bshop@example.com%20my"), url)
        XCTAssertFalse(url.contains("+"), url)
    }
}
