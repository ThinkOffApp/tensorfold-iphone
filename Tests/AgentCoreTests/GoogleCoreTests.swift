import Foundation
import XCTest
@testable import AgentCore

final class GoogleCoreTests: XCTestCase {
    func testServicesAndTools() {
        XCTAssertEqual(GoogleService.forTool("gmail_read"), .gmail)
        XCTAssertEqual(GoogleService.forTool("calendar_events"), .calendar)
        XCTAssertEqual(GoogleService.forTool("drive_read"), .drive)
        XCTAssertNil(GoogleService.forTool("web_search"))
        XCTAssertEqual(GoogleScopes.toolNames.count, 6)
        XCTAssertEqual(GoogleService.calendar.title, "Google Calendar")
    }

    func testGrantedScopes() {
        let gmail = GmailCore.readOnlyScope, cal = CalendarCore.scope, drive = DriveCore.scope
        XCTAssertEqual(GoogleScopes.parse("\(gmail) \(cal)"), [gmail, cal])
        XCTAssertEqual(GoogleScopes.parse(nil), [])
        XCTAssertEqual(GoogleScopes.parse(GoogleScopes.join([drive, gmail])), [gmail, drive])
        // A token saved before Calendar and Drive existed holds Gmail.
        XCTAssertEqual(GoogleScopes.granted(saved: nil, hasToken: true), [gmail])
        XCTAssertEqual(GoogleScopes.granted(saved: cal, hasToken: true), [cal])
        XCTAssertEqual(GoogleScopes.granted(saved: cal, hasToken: false), [])
        // Google's list wins; without one, the earlier scopes plus the new one.
        XCTAssertEqual(GoogleScopes.afterGrant(response: "\(gmail) \(cal)", previous: [gmail], requested: cal), [gmail, cal])
        XCTAssertEqual(GoogleScopes.afterGrant(response: gmail, previous: [gmail], requested: cal), [gmail])
        XCTAssertEqual(GoogleScopes.afterGrant(response: nil, previous: [gmail], requested: drive), [gmail, drive])
        // One sign-in for all three: Google's list wins (a box left unticked is missing from it), else all asked.
        XCTAssertEqual(GoogleScopes.afterGrant(response: "\(gmail) \(drive)", previous: [], requested: [gmail, cal, drive]), [gmail, drive])
        XCTAssertEqual(GoogleScopes.afterGrant(response: "", previous: [gmail], requested: [cal, drive]), [gmail, cal, drive])
        XCTAssertEqual(GoogleScopes.request([.drive, .gmail, .calendar]), "\(gmail) \(cal) \(drive)")
        XCTAssertEqual(GoogleScopes.request([.calendar]), cal)
        XCTAssertEqual(GoogleScopes.names([.drive, .gmail, .calendar]), "Gmail, Google Calendar and Google Drive")
        XCTAssertEqual(GoogleScopes.names([.drive, .gmail]), "Gmail and Google Drive")
        XCTAssertEqual(GoogleScopes.names([.calendar]), "Google Calendar")
    }

    func testStrictQueryEncoding() {
        XCTAssertEqual(GoogleScopes.query([("q", "a+b & c=d")]), "q=a%2Bb%20%26%20c%3Dd")
    }

    func testFailureTexts() {
        XCTAssertEqual(GoogleFailure.notConnected(.calendar).forModel,
                       "Not done: Google Calendar is not connected. Connect it in Settings first. Tell the user.")
        XCTAssertEqual(GoogleFailure.premium(.drive).reason, "Google Drive is part of Premium. It works again once Premium is active")
        XCTAssertEqual(GoogleFailure.from(status: 401, service: .drive), .unauthorized(.drive))
        XCTAssertEqual(GoogleFailure.from(status: 403, service: .drive), .denied(.drive))
        XCTAssertEqual(GoogleFailure.from(status: 404, service: .calendar)?.reason, "no calendar event has that id")
        XCTAssertNil(GoogleFailure.from(status: 200, service: .calendar))
        XCTAssertEqual(GoogleFailure.network(.drive).shown, "📄 Not done: could not reach Google Drive")
    }

    func testIncrementalSignInURL() {
        let url = GmailCore.buildAuthURL(clientId: "123-abc.apps.googleusercontent.com",
                                         redirectURI: "com.googleusercontent.apps.123-abc:/oauth2redirect",
                                         state: "s", codeChallenge: "c", scope: CalendarCore.scope, loginHint: "ann@example.com")!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let map = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        // Only the one scope is asked for; the earlier ones stay through include_granted_scopes, on the same account.
        XCTAssertEqual(map["scope"], CalendarCore.scope)
        XCTAssertEqual(map["include_granted_scopes"], "true")
        XCTAssertEqual(map["login_hint"], "ann@example.com")
        XCTAssertEqual(map["code_challenge_method"], "S256")
        let noHint = GmailCore.buildAuthURL(clientId: "123-abc.apps.googleusercontent.com", redirectURI: "x:/y",
                                            state: "s", codeChallenge: "c", loginHint: "Gmail account")!
        XCTAssertFalse(noHint.absoluteString.contains("login_hint"))
    }

    func testTokenResponseKeepsTheScopes() {
        let data = Data(#"{"access_token":"at","refresh_token":"rt","expires_in":3599,"scope":"https://www.googleapis.com/auth/calendar.readonly https://www.googleapis.com/auth/gmail.readonly"}"#.utf8)
        let t = try? GmailCore.parseTokenResponse(data).get()
        XCTAssertEqual(GoogleScopes.parse(t?.scope), [CalendarCore.scope, GmailCore.readOnlyScope])
    }
}
