import XCTest
@testable import AgentCore

final class OutlookCoreTests: XCTestCase {
    func testAuthURLUsesPKCEAndReadOnlyScopes() {
        let url = OutlookCore.buildAuthURL(
            clientId: "12345678-abcd-ef01-2345-6789abcdef01",
            state: "st123",
            codeChallenge: "ch456"
        )
        XCTAssertNotNil(url)
        let comps = URLComponents(url: url!, resolvingAgainstBaseURL: false)
        let q = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(q["client_id"], "12345678-abcd-ef01-2345-6789abcdef01")
        XCTAssertEqual(q["redirect_uri"], "localfrontier://outlook")
        XCTAssertEqual(q["code_challenge_method"], "S256")
        XCTAssertEqual(q["code_challenge"], "ch456")
        XCTAssertEqual(q["state"], "st123")
        XCTAssertTrue(q["scope"]?.contains("Mail.Read") == true)
        XCTAssertTrue(q["scope"]?.contains("Calendars.Read") == true)
        XCTAssertFalse(q["scope"]?.contains("Mail.Send") == true)
        XCTAssertFalse(q["scope"]?.contains("Mail.ReadWrite") == true)
    }

    func testCallbackValidation() {
        let ok = URL(string: "localfrontier://outlook?code=abc999&state=st123")!
        XCTAssertEqual(OutlookCore.parseCallback(url: ok, expectedState: "st123"), .success("abc999"))

        let badState = URL(string: "localfrontier://outlook?code=abc999&state=wrong")!
        XCTAssertEqual(OutlookCore.parseCallback(url: badState, expectedState: "st123"), .failure(.stateMismatch))

        let denied = URL(string: "localfrontier://outlook?error=access_denied&state=st123")!
        XCTAssertEqual(OutlookCore.parseCallback(url: denied, expectedState: "st123"), .failure(.cancelled))
    }

    func testParseMessagesAndDetailStripsHTML() throws {
        let searchJSON = """
        {
          "value": [
            {
              "id": "AAMk123",
              "subject": "Quarterly Report",
              "receivedDateTime": "2026-12-19T14:30:00Z",
              "from": { "emailAddress": { "name": "Alice", "address": "alice@example.com" } },
              "bodyPreview": "Numbers look strong."
            }
          ]
        }
        """
        let list = try OutlookCore.parseMessageSummaries(Data(searchJSON.utf8))
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].id, "AAMk123")
        XCTAssertEqual(list[0].from, "Alice <alice@example.com>")
        XCTAssertEqual(list[0].date, "2026-12-19 14:30")

        let detailJSON = """
        {
          "id": "AAMk123",
          "subject": "Quarterly Report",
          "receivedDateTime": "2026-12-19T14:30:00Z",
          "from": { "emailAddress": { "name": "Alice", "address": "alice@example.com" } },
          "toRecipients": [{ "emailAddress": { "name": "Bob", "address": "bob@example.com" } }],
          "body": { "contentType": "html", "content": "<html><script>evil()</script><body><p>Hello &amp; welcome!</p></body></html>" }
        }
        """
        let detail = try OutlookCore.parseMessageDetail(Data(detailJSON.utf8))
        XCTAssertEqual(detail.to, "Bob <bob@example.com>")
        XCTAssertTrue(detail.body.contains("Hello & welcome!"))
        XCTAssertFalse(detail.body.contains("evil()"))
    }

    func testParseCalendarEvents() throws {
        let calJSON = """
        {
          "value": [
            {
              "subject": "Design Review",
              "start": { "dateTime": "2026-12-20T10:00:00.0000000" },
              "end": { "dateTime": "2026-12-20T11:00:00.0000000" },
              "location": { "displayName": "Room 4B" },
              "organizer": { "emailAddress": { "name": "Carol", "address": "carol@example.com" } },
              "isAllDay": false
            }
          ]
        }
        """
        let events = try OutlookCore.parseCalendarEvents(Data(calJSON.utf8))
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].subject, "Design Review")
        XCTAssertEqual(events[0].location, "Room 4B")
        let formatted = OutlookCore.formatCalendarForModel(days: 7, events: events)
        XCTAssertTrue(formatted.contains("Design Review"))
        XCTAssertTrue(formatted.contains("Room 4B"))
    }

    func testAgentToolsCoreValidatesOutlookTools() {
        let block = AgentToolsCore.systemBlock(webSearch: false, places: false, gmail: false, outlook: true)
        XCTAssertTrue(block.contains("outlook_search:"))
        XCTAssertTrue(block.contains("outlook_read:"))
        XCTAssertTrue(block.contains("outlook_calendar:"))

        let s = AgentToolsCore.validate(.init(name: "outlook_search", args: ["query": "invoice"]))
        XCTAssertEqual(s, .success(.outlookSearch(query: "invoice")))

        let r = AgentToolsCore.validate(.init(name: "outlook_read", args: ["id": "AAMk123"]))
        XCTAssertEqual(r, .success(.outlookRead(id: "AAMk123")))

        let c = AgentToolsCore.validate(.init(name: "outlook_calendar", args: ["days": "14"]))
        XCTAssertEqual(c, .success(.outlookCalendar(days: 14)))

        let cDefault = AgentToolsCore.validate(.init(name: "outlook_calendar", args: [:]))
        XCTAssertEqual(cDefault, .success(.outlookCalendar(days: 7)))
    }
}
