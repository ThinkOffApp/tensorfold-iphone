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
        XCTAssertEqual(days("Ihr Flug ist am 22.12.2026."), [day(2026, 12, 22)])
        XCTAssertEqual(days("Flight on 22/12/2026."), [day(2026, 12, 22)])
        XCTAssertEqual(days("build 22.12.20.5"), [])
        XCTAssertEqual(days("12/22/2026"), [day(2026, 12, 22)])
        XCTAssertEqual(days("TUE 22DEC 14:30 BER-HEL"), [day(2026, 12, 22)])
        XCTAssertEqual(days("the 22nd of December"), [day(2026, 12, 22)])
        // No year: the year of the email, or the next one for a month already past.
        XCTAssertEqual(days("Sat 9 Jan 07:05"), [day(2027, 1, 9)])
        XCTAssertEqual(days("Fri, Dec 18 at 09:00"), [day(2026, 12, 18)])
        // A day shortly before the email stays in the past; it is not rolled into next year.
        XCTAssertEqual(days("Your flight departed 1 December", ref: day(2026, 12, 15)), [day(2026, 12, 1)])
        XCTAssertEqual(days("your stay from 28 December", ref: day(2027, 1, 2)), [day(2026, 12, 28)])
        // Only the next year has a 29 February.
        XCTAssertEqual(days("Flight on 29 February", ref: day(2027, 11, 20)), [day(2028, 2, 29)])
        XCTAssertEqual(days("Flight on 29 February", ref: day(2026, 11, 20)), [])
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

    func testAGermanDateInHTMLIsTheNearest() {
        let results = ["m1", "m2"].map {
            GmailCore.MessageSummary(id: $0, from: "a@example.invalid", subject: "Flug", date: "Sat, 19 Dec 2026 09:12:00 +0100", snippet: "")
        }
        let bodies = ["<p>Ihr Flug am 20. April 2027</p>", "<p>Ihr Flug am 3. M&auml;rz 2027</p>"].map(GmailCore.stripHTML)
        let out = GmailCore.formatNextForModel(query: "flug", results: results, bodies: bodies, now: day(2026, 12, 25), calendar: cal)
        XCTAssertTrue(out?.text.contains("[id=m2]") == true, out?.text ?? "nil")
        XCTAssertEqual(out?.withDates, 2)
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

    private func start(_ text: String) -> String? {
        MailDates.eventArgs(from: text, now: cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 21))!, calendar: cal)?["start"]
    }

    /// The same sentences as BridgesCoreTest.java. A dotted date is not a time, PM is the afternoon, Finnish and German
    /// times are times (24 Dec 2026: 22.12.2026 was saved as 22:12, 2:30 PM as 02:30).
    func testEventTimes() {
        let starts = [
            ("Your flight LF718 to Hangzhou is on 22.12.2026 at 14:30.", "2026-12-22 14:30"),
            ("Dein Flug LF718 ist am 22.12.2026 um 14:30 Uhr.", "2026-12-22 14:30"),
            ("Dein Flug geht am 22.12.2026 um 14.30 Uhr.", "2026-12-22 14:30"),
            ("Dein Flug geht um 12:30 am Dienstag, 22. Dezember 2026.", "2026-12-22 12:30"),
            ("Your visit: 12:30 am 22. Dezember 2026", "2026-12-22 12:30"),
            ("Das Konzert ist am 22. Dezember 2026 um 19 Uhr.", "2026-12-22 19:00"),
            ("Lähtö 22.12.2026 klo 14.30.", "2026-12-22 14:30"),
            ("Hammaslääkäri 22. joulukuuta 2026 klo 9.10.", "2026-12-22 09:10"),
            ("Konsertti on 22. joulukuuta 2026 klo 19.", "2026-12-22 19:00"),
            ("Departure 22.12.2026 at 14:30", "2026-12-22 14:30"),
            ("Booked on 14.12.2026. It leaves on 22 December 2026 at 14:30.", "2026-12-22 14:30"),
            ("23 December 2026, 12.50 euros per person, starts 19:00", "2026-12-23 19:00"),
            ("23 December 2026, 22.12. is sold out, starts 19:00", "2026-12-23 19:00"),
            ("Meeting on 22 December 2026, 14.30", "2026-12-22 14:30"),
            ("Your flight LF718 to Hangzhou is on Tuesday, December 22, 2026 at 2:30 PM.", "2026-12-22 14:30"),
            ("It departs at 2:30\u{202f}PM on December 22, 2026.", "2026-12-22 14:30"),
            ("Dinner is on December 22, 2026 at 7 PM.", "2026-12-22 19:00"),
            ("Dinner is on December 22, 2026 at 7 p.m.", "2026-12-22 19:00"),
            ("The flight is on December 22, 2026 at 12:15 AM.", "2026-12-22 00:15"),
            ("Lunch on December 22, 2026 at 12:15 pm.", "2026-12-22 12:15"),
            ("Meet at 14:30 on 22.12.2026.", "2026-12-22 14:30"),
        ]
        for (text, want) in starts { XCTAssertEqual(start(text), want, text) }
        for text in ["Tickets for 22 December 2026 cost 12.50 euros.", "The fair is open until 22.12.2026.", "Gate 7 am Dienstag, 22.12.2026"] {
            XCTAssertNil(start(text), text)
        }
    }

    /// "7 to 9 PM" is one time, its start.
    func testEventTimeRanges() {
        let ranges = [
            ("Dinner is on December 22, 2026 from 7 to 9 PM.", "2026-12-22 19:00"),
            ("Your class is on December 23, 2026, 10 to 11 am", "2026-12-23 10:00"),
            ("The meeting is on December 22, 2026 from 2 to 3 PM.", "2026-12-22 14:00"),
            ("The meeting is on December 22, 2026 from 2:00 to 3:30 PM.", "2026-12-22 14:00"),
            ("Lunch is on December 22, 2026, 11 to 1 PM.", "2026-12-22 11:00"),
            ("Lunch is on December 22, 2026, 12-2 pm.", "2026-12-22 12:00"),
            ("The party is on December 22, 2026, 10 to 12 AM.", "2026-12-22 22:00"),
            ("The meeting is on December 22, 2026, 9:30 to 11 AM.", "2026-12-22 09:30"),
            ("7 PM to 9 PM on December 22, 2026", "2026-12-22 19:00"),
            ("14:00 – 15:30 on 22 December 2026", "2026-12-22 14:00"),
            ("It is open between 7 and 9 p.m. on December 22, 2026.", "2026-12-22 19:00"),
            ("Das Konzert ist am 22. Dezember 2026 von 19 bis 21 Uhr.", "2026-12-22 19:00"),
            ("Der Termin ist am 22. Dezember 2026 von 14-16 Uhr.", "2026-12-22 14:00"),
            ("Der Termin ist am 22. Dezember 2026 von 14:15 bis 16 Uhr.", "2026-12-22 14:15"),
            ("Konsertti 22.12.2026 klo 19–21.", "2026-12-22 19:00"),
            ("Möte 22 december 2026 kl. 14.00-15.30", "2026-12-22 14:00"),
            ("22 December 2026, gate 7 - 2:30 PM", "2026-12-22 14:30"),
            // A flight, a hall or a session before its time is no range (24 Dec 2026).
            ("On 22 December 2026: LH 12 – 14:30, arriving 16:45.", "2026-12-22 14:30"),
            ("22 December 2026: AY 5 - 14:30, arrival 16:45", "2026-12-22 14:30"),
            ("22 December 2026: AY 5 - 2:30 PM", "2026-12-22 14:30"),
            ("Your flight is on 22 December 2026. LH 12 - 14:30, landing at 16:45.", "2026-12-22 14:30"),
            ("Your flight LF 18 - 14:30 on 22 December 2026 to Rome", "2026-12-22 14:30"),
            ("22 December 2026, Block 5 - 20:15", "2026-12-22 20:15"),
            ("22 December 2026, Session 3 - 14:30", "2026-12-22 14:30"),
            ("22 December 2026, Session 3 - 2:30 PM", "2026-12-22 14:30"),
            ("Your group 5 to 6 pm on 22 December 2026", "2026-12-22 17:00"),
            ("Your lesson 10 to 11 AM on 22 December 2026", "2026-12-22 10:00"),
            ("22 December 2026, Studio 2 – 20:15", "2026-12-22 20:15"),
            ("22 December 2026, Pavilion 2 – 20:15", "2026-12-22 20:15"),
            ("Your meeting is on 22 December 2026, 9 to 10:30, lunch at 12:00.", "2026-12-22 09:00"),
            ("22 December 2026, 12 – 14:30", "2026-12-22 12:00"),
            ("Yoga 18 – 19:30 on 22 December 2026", "2026-12-22 18:00"),
            ("Party on 22 December 2026, 22 – 02:00", "2026-12-22 22:00"),
            ("Your meeting 12 – 14:30 on 22 December 2026", "2026-12-22 12:00"),
            // An English text with a German or Dutch name in it: AM is the morning.
            ("Your appointment with Dr. van der Meer is on 5 January 2027 at 9 AM. The clinic closes at 5 PM.", "2027-01-05 09:00"),
            ("Your guided tour at Haus der Kunst is on 5 January 2027 at 11 AM and ends at 1 PM.", "2027-01-05 11:00"),
            ("Your guided tour at Haus der Kunst is on 5 January 2027 at 11 am and ends at 1 pm.", "2027-01-05 11:00"),
            ("Your appointment with Dr. van der Meer is on 5 January 2027 at 12:15 AM.", "2027-01-05 00:15"),
            ("Your appointment with Dr. van der Meer is on 5 January 2027, at 12:15 am", "2027-01-05 00:15"),
            ("Das Treffen ist um 12:30 am Eingang, 22. Dezember 2026", "2026-12-22 12:30"),
            ("Das Treffen ist am 22. Dezember 2026, 12:30 am Eingang", "2026-12-22 12:30"),
            // A range is saved at its start, never at its end.
            ("Workshop with Tom 9-16:30, 22 December 2026", "2026-12-22 09:00"),
            ("Morning class 6 - 12 PM on 22 December 2026", "2026-12-22 06:00"),
            ("22 December 2026: breakfast 6 - 12:30 pm", "2026-12-22 06:00"),
            // "9 am Hauptbahnhof" in an English text is the morning.
            ("Your train on 5 January 2027 leaves at 9 am Hauptbahnhof Munich, arriving 1 pm", "2027-01-05 09:00"),
            ("Pickup 5 January 2027 at 11 am Flughafen Berlin, drop off 1 pm", "2027-01-05 11:00"),
            ("Your train: 9 am Hauptbahnhof, 5 January 2027, arriving 1 pm", "2027-01-05 09:00"),
            ("Haus der Kunst 5 January 2027 11 am and ends 1 pm", "2027-01-05 11:00"),
            ("Dr. van der Meer: 5 January 2027, 9 am check-up, closes 5 pm", "2027-01-05 09:00"),
            ("Abfahrt 22. Dezember 2026, 12:30 am Hauptbahnhof", "2026-12-22 12:30"),
            // A table for two, or the hour a range begins.
            ("Table for 2 – 8 PM, 22 December 2026", "2026-12-22 20:00"),
            ("Your table for 2 - 7:30 PM on 22 December 2026", "2026-12-22 19:30"),
            ("Table for 4 - 7:30 PM on 22 December 2026", "2026-12-22 19:30"),
            ("Dinner for 6-19:30 on 22 December 2026", "2026-12-22 19:30"),
            ("Reservation for 6-19:30, 22 December 2026", "2026-12-22 19:30"),
            ("Booking for 8-20:00 on 22 December 2026", "2026-12-22 20:00"),
            ("Meeting is scheduled for 10 - 11:30 on 22 December 2026", "2026-12-22 10:00"),
            ("The room is booked for 18 - 20:00, 22 December 2026", "2026-12-22 18:00"),
            ("Open day 10-16:00, 22 December 2026", "2026-12-22 10:00"),
            ("Study group 10 - 12:30 on 22 December 2026", "2026-12-22 10:00"),
            ("Tennis court 18-19:30 on 22 December 2026", "2026-12-22 18:00"),
            ("Kino 18 - 20:30, 22 December 2026", "2026-12-22 18:00"),
            ("Kino 7 - 9 PM, 22 December 2026", "2026-12-22 19:00"),
            ("22 December 2026, Kino 3 - 20:30", "2026-12-22 20:30"),
            ("22 December 2026, Day 2 - 14:30", "2026-12-22 14:30"),
            ("22 December 2026, Court 5 - 17:30", "2026-12-22 17:30"),
            ("22 December 2026, Studio 12 – 21:15", "2026-12-22 21:15"),
            ("22 December 2026, Tram 14 - 14:30", "2026-12-22 14:30"),
            ("Your party 22 – 00:30 on 22 December 2026", "2026-12-22 22:00"),
            ("The fair is from 20 to 22 December 2026 and opens at 9:00.", "2026-12-22 09:00"),
            // A dotted time that ends its sentence, and a price beside a dotted time.
            ("Mötet är 22 december 2026 kl. 14.10.", "2026-12-22 14:10"),
            ("Mødet er 22 december 2026 kl. 9.05.", "2026-12-22 09:05"),
            ("Juna lähtee 22. joulukuuta 2026 14.05.", "2026-12-22 14:05"),
            ("Flight on 22 December 2026, 14.10.", "2026-12-22 14:10"),
            ("Il volo è 22/12/2026 alle ore 14.10.", "2026-12-22 14:10"),
            ("23 December 2026, EUR 12.50, doors 19.30", "2026-12-23 19:30"),
        ]
        for (text, want) in ranges { XCTAssertEqual(start(text), want, text) }
        for text in ["Dinner for 2 to 7 PM on December 22, 2026", "The market is open on December 22, 2026 until 9 PM.", "On 23 December 2026, 22.12. is sold out.", "22 December 2026, 12.50 to 14.30 euros",
                  "3 billets à 12 euros, 22/12/2026", "Christmas market 11 - 20:00 on 22 December 2026", "Ice skating 13 - 18:00 on 22 December 2026",
                  "Dinner for 4 - 8:00 PM on 22 December 2026", "Open day 10 - 16:00 on 22 December 2026", "Family day 10 – 16:00, 22 December 2026",
                  "Training session 18 - 19:30 on 22 December 2026", "Group 12 - 14:30 on 22 December 2026",
                  "Shift 6 – 14:30 on 22 December 2026", "Rehearsal 5 - 6:30 on 22 December 2026",
                  "٣:30 on 22 December 2026"] {
            XCTAssertNil(start(text), text)
        }
    }

    /// Only a request that points back at the chat means the event in it.
    func testChatEvent() {
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 21))!
        let rome = "Your next flight is LF718 to Rome on Tuesday, 22 December 2026, departing at 14:30."
        func fromRome(_ request: String) -> String? { MailDates.chatEvent(for: request, answers: [rome], now: now, calendar: cal)?["start"] }
        for s in ["put it on my calendar", "add my flight to my calendar", "add flight to calendar", "add to my calendar",
                  "save the flight in my calendar please", "Add this event to the calendar", "add my trip to Rome to my calendar",
                  "add to my calendar, please", "Can you add that to my calendar?", "may I add it to my calendar",
                  "put it on my calendar, it is important", "Great, thanks! Now put it on my calendar", "When is my flight? Put it on my calendar", "add the flight you found to my calendar",
                  // What the request says of its own is in the answer.
                  "save the flight on 22 December to my calendar", "add this event to my calendar for 22 December at 14:30",
                  "add my flight on Tuesday to my calendar", "add flight LF718 to my calendar", "add flight LF 718 to my calendar",
                  "add my Rome flight to my calendar", "add my flight to Rome Airport to my calendar", "add the flight at 2:30 PM to my calendar",
                  "add my flight on the 22nd to my calendar", "save the flight on 22.12.2026 to my calendar", "add my afternoon flight to my calendar"] {
            XCTAssertEqual(fromRome(s), "2026-12-22 14:30", s)
        }
        for s in ["add dentist on Friday at 10 to my calendar", "add dentist to my calendar", "add a flight to Rome to my calendar",
                  "put lunch with Anna on 24.12.2026 on my calendar", "add it to my calendar tomorrow at 10", "put it on my calendar at 15:00",
                  "add a dinner reservation to my calendar", "add a hotel booking to my calendar", "add another flight to Paris to my calendar",
                  "add an early flight to Rome to my calendar", "add a return flight to my calendar", "add a business trip to my calendar",
                  "add Anna's flight to my calendar", "add my trip to Rome in January to my calendar", "add my flight on the 5th to my calendar",
                  "add dinner reservation to my calendar", "add this to my calendar: dentist", "add to my calendar a dentist visit",
                  // Another event than the chat's flight (24 Dec 2026).
                  "add the meeting with Anna to my calendar", "put the concert on my calendar", "add my appointment with the dentist to my calendar",
                  "add the hotel booking to my calendar", "add that lunch with Tom to my calendar", "Add this: lunch with Tom, to my calendar",
                  "put my mom's visit on my calendar, it is important", "add the train to my calendar", "add to my calendar the meeting with Anna",
                  "add the yoga session to calendar", "add my return flight to my calendar", "add flight LF719 to my calendar",
                  "add my flight on Friday to my calendar", "add my Paris flight to my calendar", "save the flight on 23 December to my calendar",
                  "add my flight at 9 to my calendar", "add my morning flight to my calendar", "add it to my calendar next week",
                  "Anna's coming over, put that on my calendar", "The concert was great. Put it on my calendar"] {
            XCTAssertNil(fromRome(s), s)
        }
        func event(_ request: String, _ newestFirst: String...) -> String? {
            MailDates.chatEvent(for: request, answers: newestFirst, now: now, calendar: cal)?["start"]
        }
        // Nothing in the request points at the flight, or its own event stands in the sentence before or on the next line.
        for s in ["add my last day of work to my calendar", "add my first day at work to my calendar", "put our family day on my calendar",
                  "add our family trip to my calendar", "add work to my calendar", "add family time to my calendar", "add my personal day to my calendar",
                  "add the Apple event to my calendar", "schedule time for work on my calendar", "put work on my work calendar",
                  "Concert at the Philharmonie. Add to calendar please", "Dentist! Add to my calendar", "Tom's party. Add to my calendar",
                  "I have an exam, so add to my calendar", "Bob is coming. Add to my calendar.", "Add to calendar\nDentist",
                  "Add to my calendar.\ndinner with tom", "Dentist\nadd to calendar",
                  "Hammaslääkäri! Add to my calendar", "Add to my calendar.\nZahnarzt am Freitag"] {
            XCTAssertNil(fromRome(s), s)
        }
        for s in ["add it to my work calendar", "add this flight to my personal calendar", "add to Google Calendar", "Great, thanks! Add to my calendar",
                  "Perfect\nadd to calendar", "Add to my calendar\nThank you", "When is my flight? Add to my calendar",
                  "That time works for me. Put it on my calendar", "add all of it to my calendar", "add the last flight to my calendar",
                  "add the date and time to my calendar", "add this new flight to my calendar", "Danke! Add to my calendar", "Kiitos! Add to my calendar",
                  "Thanks a lot! Add to my calendar", "Thanks so much. Add to my calendar", "My flight is confirmed. Add to my calendar", "That's great news. Add to my calendar",
                  "Interesting. Add to my calendar", "Add to my calendar.\nMany thanks", "Add to my calendar. Set a reminder too", "add the flight time to my calendar",
                  "add the departure time to my calendar", "add the departure date and time to my calendar"] {
            XCTAssertEqual(fromRome(s), "2026-12-22 14:30", s)
        }
        // Of two flights "the last one" or "both" is not the first.
        let two = "Your next flights: LF718 to Rome on 22 December 2026 at 14:30. LF719 to Berlin on 26 December 2026 at 10:00."
        for s in ["add the last one to my calendar", "add the last flight to my calendar", "add both flights to my calendar", "add the first one to my calendar",
                  "add all flights to my calendar", "add them to my calendar", "Both look good. Add to my calendar"] {
            XCTAssertNil(event(s, two), s)
        }
        XCTAssertEqual(event("add the flight to Berlin to my calendar", two), "2026-12-26 10:00")
        // One flight with its booking code or its check-in is one event.
        for more in ["Booking code XK1234.", "Your booking reference is XK1234.", "XK1234 is your booking code.", "Check-in opens on 21 December 2026 at 14:30.", "Boarding is on 22 December 2026 at 13:50.", "Booking XK1234."] {
            for s in ["add all of it to my calendar", "add all details to my calendar", "add these details to my calendar"] {
                XCTAssertEqual(event(s, "Your flight LF718 to Rome is on 22 December 2026 at 14:30. " + more), "2026-12-22 14:30", s + ", " + more)
                XCTAssertNil(event(s, two + " " + more), s + ", " + more)
            }
        }
        XCTAssertNil(event("add both to my calendar", "Your flight LF718 to Rome is on 22 December 2026 at 14:30. Your return is LF719."))
        XCTAssertNil(event("add all of it to my calendar", "Check-in opens on 21 December 2026 at 14:30. Your flight LF718 to Rome is on 22 December 2026 at 14:30."))
        XCTAssertNil(event("add all of it to my calendar", "Your flight LF718 to Rome is on 22 December 2026 at 14:30. Check-in at the hotel is on 22 December 2026 at 18:00."))
        // A train by its number.
        for train in ["Your ICE 599 to Munich leaves on 22 December 2026 at 14:30.", "Your RE 7 to Munich is on 22 December 2026 at 14:30."] {
            for s in ["add the train to my calendar", "add my train to Munich to my calendar"] { XCTAssertEqual(event(s, train), "2026-12-22 14:30", s + ", " + train) }
        }
        XCTAssertNil(event("add ICE 600 to my calendar", "Your ICE 599 to Munich leaves on 22 December 2026 at 14:30."))
        let flight = "Your flight LF718 to Hangzhou is on 22 December 2026 at 14:30."
        XCTAssertEqual(event("put it on my calendar", "I will add it.", flight), "2026-12-22 14:30")
        XCTAssertEqual(event("add my flight to Hangzhou to my calendar", flight), "2026-12-22 14:30")
        XCTAssertEqual(event("put it on my calendar", "Today is 20 December. I added the flight on 22 December.", flight), "2026-12-22 14:30")
        XCTAssertNil(event("add my flight to Rome to my calendar", flight))
        XCTAssertNil(event("put it on my calendar", "Dinner is on 23 December 2026.", flight))
        XCTAssertNil(event("add a dinner reservation to my calendar", "When is it?", flight))
        XCTAssertNil(event("add dentist on Friday at 10 to my calendar", "Sure, I will add the dentist appointment.", flight))
        // An answer that tells of two events: the one the request names, or none.
        let both = "Your flight LF718 to Hangzhou is on 22 December 2026 at 14:30. Your meeting with Anna is on 23 December 2026 at 10:00."
        XCTAssertEqual(event("add the meeting with Anna to my calendar", both), "2026-12-23 10:00")
        XCTAssertEqual(event("add my flight to my calendar", both), "2026-12-22 14:30")
        XCTAssertEqual(event("add my flight to my calendar", "Your flight is LF718. It departs on 22 December 2026 at 14:30.\nYour hotel: 23 December 2026, 15:00"), "2026-12-22 14:30")
        XCTAssertEqual(event("add my flight to my calendar", "Your flight departs on 22 December 2026 at 14:30, arriving at 08:45 on 23 December."), "2026-12-22 14:30")
        XCTAssertNil(event("add the meeting with Tom to my calendar", "Meeting with Anna on 22 December 2026 at 10:00. Meeting with Tom at 14:00."))
        XCTAssertNil(event("add the meeting with Tom to my calendar", "You meet Anna on 22 December 2026 at 10:00, Tom on 23 December 2026 at 11:00."))
        XCTAssertNil(event("add the meeting with Tom to my calendar", both))
        // Dinner is another thing than the flight; a flight that was moved is not.
        XCTAssertEqual(event("add my flight to my calendar", "Dinner is on 23 December 2026 at 19:00.", flight), "2026-12-22 14:30")
        XCTAssertNil(event("add my flight to Hangzhou to my calendar", "It was moved to 23 December 2026 at 10:00.", flight))
    }

    /// "Flight AY123 to Jyv" for Jyväskylä, and no place at all for München.
    func testPlaceNamesAreKeptWhole() {
        for place in ["Jyväskylä", "München", "Åbo", "Malmö", "Düsseldorf", "Äänekoski", "Rio Órbigo"] {
            let text = "Your flight AY123 to \(place) is on 22 December 2026 at 14:30."
            for written in [text, text.decomposedStringWithCanonicalMapping] {
                XCTAssertEqual(MailDates.eventArgs(from: written, now: day(2026, 12, 20), calendar: cal)?["title"], "Flight AY123 to " + place)
            }
            XCTAssertNotNil(MailDates.chatEvent(for: "add my flight to \(place) to my calendar", answers: [text], now: day(2026, 12, 20), calendar: cal), place)
            XCTAssertNil(MailDates.chatEvent(for: "add my flight to Örebro to my calendar", answers: [text], now: day(2026, 12, 20), calendar: cal), place)
        }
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
