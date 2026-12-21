import XCTest
@testable import AgentCore

final class MailDatesTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }()
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))! }
    private func days(_ text: String, ref: Date? = nil) -> [Date] {
        MailDates.days(in: text, reference: ref ?? day(2026, 12, 14), calendar: cal).map(\.day)
    }

    func testFormats() {
        XCTAssertEqual(days("departs Tuesday 22 December 2026 at 14:30"), [day(2026, 12, 22)])
        XCTAssertEqual(days("Abflug: 22. Dezember 2026, 14:30 Uhr"), [day(2026, 12, 22)])
        XCTAssertEqual(days("Lähtö 22. joulukuuta 2026 klo 14.30"), [day(2026, 12, 22)])
        XCTAssertEqual(days("Dec 22, 2026 2:30 PM"), [day(2026, 12, 22)])
        XCTAssertEqual(days("on 2026-12-22 from BER"), [day(2026, 12, 22)])
        XCTAssertEqual(days("am 22.12.2026 um 14:30"), [day(2026, 12, 22)])
        XCTAssertEqual(days("22/12/26"), [day(2026, 12, 22)])
        XCTAssertEqual(days("12/22/2026"), [day(2026, 12, 22)])
        XCTAssertEqual(days("TUE 22DEC 14:30 BER-HEL"), [day(2026, 12, 22)])
        XCTAssertEqual(days("the 22nd of December"), [day(2026, 12, 22)])
        // No year: the year of the email, or the next one for a month already past.
        XCTAssertEqual(days("Sat 9 Jan 07:05"), [day(2027, 1, 9)])
        XCTAssertEqual(days("Fri, Dec 18 at 09:00"), [day(2026, 12, 18)])
        // A day shortly before the email stays in the past; it is not rolled into next year.
        XCTAssertEqual(days("Your flight departed 1 December", ref: day(2026, 12, 15)), [day(2026, 12, 1)])
        XCTAssertEqual(days("your stay from 28 December", ref: day(2027, 1, 2)), [day(2026, 12, 28)])
        XCTAssertNil(MailDates.nearestAhead(texts: ["Your flight departed 1 December"], references: [day(2026, 12, 15)],
                                            now: day(2026, 12, 20), calendar: cal))
        // Times and a year are not days of a month.
        XCTAssertEqual(days("22 Dec 14:30 to 22 Dec 17:25"), [day(2026, 12, 22), day(2026, 12, 22)])
        XCTAssertEqual(days("December 2026 newsletter, gate closes 14:30, version 1.2, 30 February 2027"), [])
    }

    func testNearestAhead() {
        let later = "Your trip to Lisbon\nFlight LF731 Berlin to Lisbon departs Saturday 9 January 2027 at 07:05."
        let sooner = "Booking confirmed\nBooked on 14 December 2026. Flight LF402 departs Tuesday 22 December 2026 at 14:30 from Berlin."
        let past = "Thanks for flying with us\nWe hope you enjoyed flight LF118 to Vienna on 2 December 2026."
        let now = day(2026, 12, 20)
        let refs = [day(2026, 12, 19), day(2026, 12, 14), day(2026, 12, 3)]
        let pick = MailDates.nearestAhead(texts: [later, sooner, past], references: refs, now: now, calendar: cal)
        XCTAssertEqual(pick?.index, 1)
        XCTAssertEqual(pick?.found.day, day(2026, 12, 22))
        XCTAssertEqual(pick?.withDates, 2)
        // Today counts as ahead; nothing ahead gives nil.
        XCTAssertEqual(MailDates.nearestAhead(texts: [past, "flight today 20 Dec 2026"], references: refs, now: now, calendar: cal)?.index, 1)
        XCTAssertNil(MailDates.nearestAhead(texts: [past, "no dates here"], references: refs, now: now, calendar: cal))
    }

    func testFormatNextForModel() {
        let results = [
            GmailCore.MessageSummary(id: "a3", from: "Example Air <air@example.invalid>", subject: "Your trip to Lisbon",
                                     date: "Sat, 19 Dec 2026 09:12:00 +0100", snippet: "Thank you for booking."),
            GmailCore.MessageSummary(id: "a2", from: "Example Air <air@example.invalid>", subject: "Booking confirmed",
                                     date: "Mon, 14 Dec 2026 18:40:00 +0100", snippet: "Thank you for booking."),
        ]
        let bodies = ["Dear guest,\nFlight LF731 Berlin to Lisbon departs Saturday 9 January 2027 at 07:05.",
                      "Dear guest,\nFlight LF402 departs Tuesday 22 December 2026 at 14:30 from Berlin and arrives 17:25 in Helsinki."]
        let out = GmailCore.formatNextForModel(query: "flight", results: results, bodies: bodies, now: day(2026, 12, 20), calendar: cal)
        XCTAssertEqual(out?.withDates, 2)
        let text = out?.text ?? ""
        XCTAssertTrue(text.contains("[id=a2]"))
        XCTAssertTrue(text.contains("LF402"))
        XCTAssertFalse(text.contains("LF731"))
        XCTAssertTrue(text.contains("today, Sunday 20 December 2026"))
        XCTAssertTrue(text.contains("It names Tuesday 22 December 2026."))
        // A body that could not be read falls back to the preview; no day ahead anywhere gives nil.
        XCTAssertNil(GmailCore.formatNextForModel(query: "flight", results: results, bodies: ["", ""], now: day(2026, 12, 20), calendar: cal))
        XCTAssertNotNil(GmailCore.headerDate("Mon, 14 Dec 2026 18:40:00 +0100 (CET)"))
    }

    func testAsksNext() {
        XCTAssertTrue(AgentToolsCore.asksNext("search gmail for my next flight"))
        XCTAssertTrue(AgentToolsCore.asksNext("When is my upcoming trip?"))
        XCTAssertFalse(AgentToolsCore.asksNext("search gmail for the invoice from the bank"))
    }

    func testEventArgs() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 21))!
        let a = MailDates.eventArgs(from: "Your next flight is LF718 to Hangzhou on Tuesday, 22 December 2026, departing at 14:30 and arriving on 23 December at 08:45.", now: now, calendar: cal)
        XCTAssertEqual(a?["title"], "Flight LF718 to Hangzhou")
        XCTAssertEqual(a?["start"], "2026-12-22 14:30")
        XCTAssertEqual(MailDates.eventArgs(from: "Flight LF718 departs at 14:30 on 22 December 2026, arriving at 08:45 on 23 December 2026.", now: now, calendar: cal)?["start"], "2026-12-22 14:30")
        XCTAssertEqual(MailDates.eventArgs(from: "Meeting on 22 December 2026 at 09:15.", now: now, calendar: cal)?["start"], "2026-12-22 09:15")
        XCTAssertNil(MailDates.eventArgs(from: "Your flight LF718 left on 1 December 2026 at 14:30.", now: now, calendar: cal))
        XCTAssertNil(MailDates.eventArgs(from: "Your next flight is on 22 December 2026.", now: now, calendar: cal))
    }

    func testWantsNearest() {
        XCTAssertTrue(AgentToolsCore.wantsNearest("search for my flight", query: "flight"))
        XCTAssertTrue(AgentToolsCore.wantsNearest("search gmail for my flight to Helsinki", query: "flight helsinki"))
        XCTAssertTrue(AgentToolsCore.wantsNearest("when is my next dentist visit in my email", query: "dentist visit"))
        XCTAssertFalse(AgentToolsCore.wantsNearest("search gmail for my last flight", query: "flight"))
        XCTAssertFalse(AgentToolsCore.wantsNearest("search gmail for all my flights", query: "flights"))
        XCTAssertFalse(AgentToolsCore.wantsNearest("search gmail for the invoice from the bank", query: "invoice bank"))
    }

    func testExcerpt() {
        let text = String(repeating: "a", count: 1000) + "22 Dec" + String(repeating: "b", count: 2000)
        let e = MailDates.excerpt(text, around: 1000)
        XCTAssertTrue(e.hasPrefix("…") && e.hasSuffix("…") && e.contains("22 Dec"))
        XCTAssertLessThan(e.count, 1210)
        XCTAssertEqual(MailDates.excerpt("short 22 Dec", around: 6), "short 22 Dec")
    }
}
