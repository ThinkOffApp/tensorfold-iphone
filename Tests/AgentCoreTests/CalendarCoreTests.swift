import Foundation
import XCTest
@testable import AgentCore

final class CalendarCoreTests: XCTestCase {
    private func request(_ from: String = "", _ to: String = "", q: String = "", today: String = "2026-12-19") -> CalendarCore.Request? {
        try? CalendarCore.request(from: from, to: to, q: q, today: today).get()
    }

    func testScopeIsCalendarReadOnly() {
        XCTAssertEqual(CalendarCore.scope, "https://www.googleapis.com/auth/calendar.readonly")
        XCTAssertEqual(GoogleService.calendar.scope, CalendarCore.scope)
    }

    func testDefaultsAreTodayToSevenDaysAhead() {
        XCTAssertEqual(request(), CalendarCore.Request(from: "2026-12-19", to: "2026-12-26", query: ""))
        // Only from: seven days after it.
        XCTAssertEqual(request("2027-01-05"), CalendarCore.Request(from: "2027-01-05", to: "2027-01-12", query: ""))
        // Across a year end and a leap day.
        XCTAssertEqual(request(today: "2028-02-25")?.to, "2028-03-03")
    }

    func testDatesTheModelMayWrite() {
        XCTAssertEqual(request("today", "tomorrow"), CalendarCore.Request(from: "2026-12-19", to: "2026-12-20", query: ""))
        XCTAssertEqual(request("2026-12-21T09:00:00+01:00", "2026-12-22 18:00")?.from, "2026-12-21")
        XCTAssertEqual(request("2026-12-21T09:00:00+01:00", "2026-12-22 18:00")?.to, "2026-12-22")
        XCTAssertNil(request("next week"))
        XCTAssertNil(request("2026-02-30"))
        XCTAssertNil(request("", "2026-13-01"))
        XCTAssertNil(request("2026-12-1"))
        XCTAssertNil(request("2026-12-19x"))
        if case .failure(let e) = CalendarCore.request(from: "soon", to: "", q: "", today: "2026-12-19") {
            XCTAssertEqual(e.message, "the from date is not a date (use YYYY-MM-DD)")
        } else { XCTFail("a word is not a date") }
    }

    func testRangeIsKeptSane() {
        // An end before the start: that one day.
        XCTAssertEqual(request("2026-12-20", "2026-12-01")?.to, "2026-12-20")
        // At most maxDays.
        XCTAssertEqual(request("2026-12-19", "2036-01-01")?.to, "2027-12-20")
        XCTAssertEqual(request(q: "  dentist  ")?.query, "dentist")
        XCTAssertEqual(request(q: String(repeating: "x", count: 300))?.query.count, 200)
    }

    func testDaysAndTimeBounds() {
        XCTAssertEqual(CalendarCore.addDays("2026-12-31", 1), "2027-01-01")
        XCTAssertEqual(CalendarCore.addDays("2026-03-01", -1), "2026-02-28")
        XCTAssertEqual(CalendarCore.weekday("2026-12-19"), "Sat")
        XCTAssertEqual(CalendarCore.weekday("2026-12-21"), "Mon")
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        XCTAssertEqual(CalendarCore.timeBound(day: "2026-12-19", timeZone: berlin), "2026-12-19T00:00:00+01:00")
        XCTAssertEqual(CalendarCore.timeBound(day: "2026-07-01", timeZone: berlin), "2026-07-01T00:00:00+02:00")
        XCTAssertEqual(CalendarCore.timeBound(day: "2026-12-19", timeZone: TimeZone(identifier: "UTC")!), "2026-12-19T00:00:00Z")
        // 23:30 UTC on the 19th is already the 20th in Helsinki.
        let late = ISO8601DateFormatter().date(from: "2026-12-19T23:30:00Z")!
        XCTAssertEqual(CalendarCore.today(now: late, timeZone: TimeZone(identifier: "Europe/Helsinki")!), "2026-12-20")
    }

    func testWhen() {
        let m = { CalendarCore.moment(dateTime: $0, date: $1) }
        XCTAssertEqual(CalendarCore.when(start: m("2026-12-19T10:00:00+01:00", nil)!, end: m("2026-12-19T11:30:00+01:00", nil)),
                       "Sat 2026-12-19 10:00-11:30")
        XCTAssertEqual(CalendarCore.when(start: m("2026-12-19T22:00:00+01:00", nil)!, end: m("2026-12-20T02:00:00+01:00", nil)),
                       "Sat 2026-12-19 22:00 to Sun 2026-12-20 02:00")
        XCTAssertEqual(CalendarCore.when(start: m(nil, "2026-12-19")!, end: m(nil, "2026-12-20")), "Sat 2026-12-19, all day")
        XCTAssertEqual(CalendarCore.when(start: m(nil, "2026-12-19")!, end: m(nil, "2026-12-22")), "Sat 2026-12-19 to Mon 2026-12-21, all day")
        XCTAssertNil(m("soon", nil))
    }

    private let listJSON = """
    {"items": [
      {"id": "ev1", "summary": "Dentist", "location": "Main St 5", "start": {"dateTime": "2026-12-19T10:00:00+01:00"}, "end": {"dateTime": "2026-12-19T11:00:00+01:00"}},
      {"id": "ev2_20261220", "start": {"date": "2026-12-20"}, "end": {"date": "2026-12-21"}},
      {"summary": "no id, left out", "start": {"date": "2026-12-20"}}
    ]}
    """.data(using: .utf8)!

    func testParseAndFormatEvents() {
        let events = CalendarCore.parseEvents(listJSON)
        XCTAssertEqual(events?.count, 2)
        XCTAssertEqual(events?[1].title, "(no title)")
        XCTAssertNil(CalendarCore.parseEvents(Data("not json".utf8)))
        XCTAssertEqual(CalendarCore.parseEvents(Data("{}".utf8)), [])

        let r = CalendarCore.Request(from: "2026-12-19", to: "2026-12-26", query: "")
        XCTAssertEqual(CalendarCore.formatEvents(r, events!), """
        Google Calendar events from 2026-12-19 to 2026-12-26 (2 events):
        1. [id=ev1] When: Sat 2026-12-19 10:00-11:00 | Title: Dentist | Where: Main St 5
        2. [id=ev2_20261220] When: Sun 2026-12-20, all day | Title: (no title)
        Call calendar_read with an id for the description, attendee count and link.
        """)
        XCTAssertEqual(CalendarCore.formatEvents(r, []), "No Google Calendar events from 2026-12-19 to 2026-12-26.")
        let q = CalendarCore.Request(from: "2026-12-19", to: "2026-12-26", query: "flight")
        XCTAssertEqual(CalendarCore.formatEvents(q, []), "No Google Calendar events matching \"flight\" from 2026-12-19 to 2026-12-26.")
        let ten = Array(repeating: events![0], count: 10)
        XCTAssertTrue(CalendarCore.formatEvents(r, ten).hasPrefix("Google Calendar events from 2026-12-19 to 2026-12-26 (first 10 events):"))
        XCTAssertEqual(CalendarCore.shownEvents(count: 1, query: ""), "📅 Calendar: 1 event")
        XCTAssertEqual(CalendarCore.shownEvents(count: 2, query: "flight"), "📅 Calendar: 2 events for \"flight\"")
    }

    func testDetailCountsAttendeesWithoutTheirAddresses() {
        let json = """
        {"id": "ev1", "summary": "Planning", "start": {"dateTime": "2026-12-21T09:00:00+01:00"}, "end": {"dateTime": "2026-12-21T10:00:00+01:00"},
         "description": "Agenda:<br>1. Budget &amp; plan<br><a href=\\"https://x\\">notes</a>",
         "htmlLink": "https://www.google.com/calendar/event?eid=abc",
         "attendees": [{"email": "ann@example.com"}, {"email": "bob@example.com"}, {"email": "me@example.com"}]}
        """.data(using: .utf8)!
        let d = CalendarCore.parseDetail(json)!
        XCTAssertEqual(d.attendees, 3)
        let text = CalendarCore.formatDetail(d)
        XCTAssertEqual(text, """
        Event [id=ev1]
        Title: Planning
        When: Mon 2026-12-21 09:00-10:00
        Attendees: 3
        Link: https://www.google.com/calendar/event?eid=abc

        Agenda:
        1. Budget & plan
        notes
        """)
        XCTAssertFalse(text.contains("@example.com"))
        XCTAssertEqual(CalendarCore.descriptionText("Plain & simple"), "Plain & simple")
        XCTAssertEqual(CalendarCore.descriptionText(String(repeating: "a", count: 5000)).count, CalendarCore.maxDescriptionChars)
        let bare = CalendarCore.Detail(event: d.event, description: "", attendees: 0, link: "")
        XCTAssertTrue(CalendarCore.formatDetail(bare).hasSuffix("Attendees: 0\n\n(no description)"))
    }

    func testToolCallsAndSystemBlock() {
        let off = AgentToolsCore.systemBlock(webSearch: false, places: false, gmail: false)
        XCTAssertFalse(off.contains("calendar_events"))
        let on = AgentToolsCore.systemBlock(webSearch: false, places: false, calendar: true)
        XCTAssertTrue(on.contains("\ncalendar_events: from, to, q"))
        XCTAssertTrue(on.contains("\ncalendar_read: id"))
        XCTAssertFalse(on.contains("drive_search"))

        let call = AgentToolsCore.Call(name: "calendar_events", args: ["from": "2026-12-19", "to": "2026-12-20", "q": "dentist"])
        XCTAssertEqual(AgentToolsCore.validate(call),
                       .success(.calendarEvents(CalendarCore.Request(from: "2026-12-19", to: "2026-12-20", query: "dentist"))))
        let alias = AgentToolsCore.Call(name: "calendar_events", args: ["from": "2026-12-19", "to": "2026-12-20", "query": "dentist"])
        XCTAssertEqual(AgentToolsCore.validate(alias), AgentToolsCore.validate(call))
        let bad = AgentToolsCore.Call(name: "calendar_events", args: ["to": "someday"])
        if case .failure(let e) = AgentToolsCore.validate(bad) { XCTAssertEqual(e.message, "the to date is not a date (use YYYY-MM-DD)") } else { XCTFail() }
        let empty = AgentToolsCore.Call(name: "calendar_events", args: [:])
        if case .success(.calendarEvents(let r)) = AgentToolsCore.validate(empty) {
            XCTAssertEqual(r.to, CalendarCore.addDays(r.from, 7))
        } else { XCTFail("no arguments: the next seven days") }

        XCTAssertEqual(AgentToolsCore.validate(AgentToolsCore.Call(name: "calendar_read", args: ["id": " ev1_20261219T090000Z "])),
                       .success(.calendarRead(id: "ev1_20261219T090000Z")))
        XCTAssertEqual(CalendarCore.eventId("ab/../c d"), "abcd")
        let invitation = "_" + String(repeating: "6", count: 180)
        XCTAssertEqual(CalendarCore.eventId(invitation), invitation)
        XCTAssertNil(CalendarCore.eventId(String(repeating: "a", count: 1025)))
        if case .failure = AgentToolsCore.validate(AgentToolsCore.Call(name: "calendar_read", args: [:])) {} else { XCTFail() }
    }
}
