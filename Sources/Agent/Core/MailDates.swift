import Foundation

/// Finds the calendar days written in an email, so the app (not the model) can tell which of several emails is
/// about the nearest day still ahead: "my next flight". The phone's model picked the wrong email from the short
/// previews (Duo, 20 Dec 2026). Pure text work; nothing here is logged.
public enum MailDates {
    public struct Found: Equatable, Sendable {
        public let day: Date     // noon of that day
        public let offset: Int   // UTF-16 offset in the text
        public let end: Int      // where the written day ends
    }

    private static let monthNumbers: [String: Int] = {
        var m: [String: Int] = [:]
        let names: [[String]] = [
            ["january", "jan", "januar", "tammikuuta", "tammikuu"], ["february", "feb", "februar", "helmikuuta", "helmikuu"],
            ["march", "mar", "märz", "maerz", "maaliskuuta", "maaliskuu"], ["april", "apr", "huhtikuuta", "huhtikuu"],
            ["may", "mai", "toukokuuta", "toukokuu"], ["june", "jun", "juni", "kesäkuuta", "kesäkuu"],
            ["july", "jul", "juli", "heinäkuuta", "heinäkuu"], ["august", "aug", "elokuuta", "elokuu"],
            ["september", "sept", "sep", "syyskuuta", "syyskuu"], ["october", "oct", "oktober", "okt", "lokakuuta", "lokakuu"],
            ["november", "nov", "marraskuuta", "marraskuu"], ["december", "dec", "dezember", "dez", "joulukuuta", "joulukuu"],
        ]
        for (i, list) in names.enumerated() { for n in list { m[n] = i + 1 } }
        return m
    }()
    private static let monthPattern = monthNumbers.keys.sorted { $0.count > $1.count }.joined(separator: "|")

    /// The days written in `text`. A date without a year takes the year that puts it within half a year of
    /// `reference` (the email's own date).
    public static func days(in text: String, reference: Date, calendar: Calendar = .current) -> [Found] {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var out: [Found] = []
        var taken: [NSRange] = []
        func make(_ y: Int, _ m: Int, _ d: Int) -> Date? {
            guard (1...12).contains(m), (1...31).contains(d), (2000...2100).contains(y),
                  let date = calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12)),
                  calendar.component(.day, from: date) == d else { return nil }
            return date
        }
        func add(_ year: Int?, _ m: Int, _ d: Int, _ range: NSRange) {
            var y = year
            if let yy = y, yy < 100 { y = 2000 + yy }
            if y == nil {
                // The year that puts the day within half a year of the email: "9 Jan" in a December email is next
                // January, "departed 1 December" in an email of 15 December is this year's and stays in the past
                // (a reviewer's replay, 20 Dec 2026), "28 December" in a January email was last year's.
                let refYear = calendar.component(.year, from: reference)
                let half = 183.0 * 86400
                if let same = make(refYear, m, d) {
                    let gap = same.timeIntervalSince(reference)
                    y = gap < -half ? refYear + 1 : (gap > half ? refYear - 1 : refYear)
                } else if let next = make(refYear + 1, m, d), next.timeIntervalSince(reference) <= half {
                    y = refYear + 1   // 29 February: only next year can have it
                } else { return }
            }
            guard let y, let date = make(y, m, d) else { return }
            out.append(Found(day: date, offset: range.location, end: NSMaxRange(range)))
            taken.append(range)
        }
        func each(_ pattern: String, _ body: (NSTextCheckingResult) -> Void) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
            for m in re.matches(in: text, options: [], range: all)
            where !taken.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) { body(m) }
        }
        func int(_ m: NSTextCheckingResult, _ i: Int) -> Int? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : Int(ns.substring(with: r))
        }
        func month(_ m: NSTextCheckingResult, _ i: Int) -> Int? { monthNumbers[ns.substring(with: m.range(at: i)).lowercased()] }

        // 2026-12-22
        each("(?<![\\d-])(20\\d{2})-(\\d{1,2})-(\\d{1,2})(?![\\d-])") { m in
            if let y = int(m, 1), let mo = int(m, 2), let d = int(m, 3) { add(y, mo, d, m.range) }
        }
        // 22.12.2026, 22/12/26: day first, unless only the other way round is a date.
        each("(?<![\\d./])(\\d{1,2})[./](\\d{1,2})[./](20\\d{2}|\\d{2})(?!\\d|[./]\\d)") { m in
            guard let a = int(m, 1), let b = int(m, 2), let y = int(m, 3) else { return }
            if b > 12, a <= 12 { add(y, a, b, m.range) } else { add(y, b, a, m.range) }
        }
        // 22 December 2026, 22. Dezember, 22nd of Dec, 22DEC
        each("(?<![\\d:])(\\d{1,2})(?:st|nd|rd|th)?\\.?\\s{0,2}(?:of\\s+)?(" + monthPattern + ")\\b\\.?,?(?:\\s+(20\\d{2})(?!\\d))?") { m in
            if let d = int(m, 1), let mo = month(m, 2) { add(int(m, 3), mo, d, m.range) }
        }
        // December 22, 2026; Dec 22
        each("\\b(" + monthPattern + ")\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?(?![\\d:])\\b,?(?:\\s+(20\\d{2})(?!\\d))?") { m in
            if let mo = month(m, 1), let d = int(m, 2) { add(int(m, 3), mo, d, m.range) }
        }
        return out.sorted { $0.offset < $1.offset }
    }

    /// Of several emails, the one whose nearest day from today on (at most 400 days ahead) is the soonest, with that
    /// day and where it is written. nil: no email names a day ahead.
    public static func nearestAhead(texts: [String], references: [Date], now: Date,
                                    calendar: Calendar = .current) -> (index: Int, found: Found, withDates: Int)? {
        let from = calendar.startOfDay(for: now), until = from.addingTimeInterval(400 * 86400)
        var best: (index: Int, found: Found)?
        var withDates = 0
        for (i, text) in texts.enumerated() {
            let ahead = days(in: text, reference: i < references.count ? references[i] : now, calendar: calendar)
                .filter { $0.day >= from && $0.day <= until }
            guard let first = ahead.min(by: { $0.day < $1.day }) else { continue }
            withDates += 1
            if best == nil || first.day < best!.found.day { best = (i, first) }
        }
        return best.map { ($0.index, $0.found, withDates) }
    }

    /// The part of `text` around a UTF-16 offset: some before it, more after it.
    public static func excerpt(_ text: String, around offset: Int, before: Int = 300, after: Int = 900) -> String {
        let ns = text as NSString
        guard ns.length > 0 else { return "" }
        let start = max(0, min(offset, ns.length) - before), end = min(ns.length, offset + after)
        let range = ns.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: max(0, end - start)))
        let piece = ns.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
        return (start > 0 ? "…" : "") + piece + (end < ns.length ? "…" : "")
    }

    private static func regex(_ pattern: String, _ options: NSRegularExpression.Options = [.caseInsensitive]) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }
    private static func first(_ re: NSRegularExpression, _ text: String) -> NSTextCheckingResult? {
        re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }
    private static func has(_ re: NSRegularExpression, _ text: String) -> Bool { first(re, text) != nil }

    // "14:30", "14.30 Uhr", "klo 14.30", "2:30 PM", "7 p.m.", "19 Uhr": hour, mark, minutes, what follows. Phones and mails
    // write a narrow or no-break space before PM. The same rules as BridgesCore.java on Android.
    private static let gap = "[\\s\\u00a0\\u202f]?"
    private static let timeRegex = regex("\\b([01]?[0-9]|2[0-3])(?:([:.])([0-5][0-9]))?(?!\\d)(?:" + gap
        + "(uhr\\b(?!\\s\\d)|[ap]m\\b|[ap]\\.m\\b\\.?))?")
    // Finnish "klo" makes the number after it a time, "19" and "9.10." too.
    private static let klo = regex("(?<!\\p{L})(?:klo|kello|kl|ore)\\.?\\s?$")
    private static let timeWord = regex("(?<!\\p{L})(?:um|at|gegen|departs?|departing|à)\\s$")
    // Prices, shares, weights: "12.50 euros", "3.15%"; and "22.12." is a day without its year.
    private static let priceBefore = regex("(?:\\d\\.|[€$£]\\s?|\\b(?:eur|euros?|usd|chf|gbp)\\s?)$")
    private static let noTime = regex("^(?:\\.\\d|[a-gi-z]|\\s?(?:[%€$£]|euro|eur\\b|usd\\b|chf\\b|gbp\\b|dollar|kg\\b|km\\b))")
    // The German "am": "um 12:30 am Dienstag" is no 12:30 AM.
    private static let germanAm = regex("^\\s+(?:\\d{1,2}\\.|(?:(?:kommenden|nächsten|selben|gleichen|letzten|ersten|zweiten)\\s+)?"
        + "(?:(?:mon|diens|donners|frei|sams|sonn)?tag|mittwoch|sonnabend|morgen|vormittag|nachmittag|abend)\\b)")
    // "12:30 am Hauptbahnhof", but in English "leaves at 9 am Hauptbahnhof Munich, arriving 1 pm".
    private static let germanPlace = regex("^\\s+(?:bahnhof|hauptbahnhof|flughafen)\\b")
    private static let german = regex("\\b(?:uhr|um|ist|und|der|das|ihr|dein|nach|vom)\\b")
    private static let english = regex("\\b(?:the|is|at|on|your|with|from|to|and|pm|p\\.m|january|february|march|may|june|july|october|december)\\b")
    private static let umBefore = regex("\\b(?:um|gegen|ab|von|bis)\\s$")
    private static let moreWords = regex("^\\s+[\\p{L}\\d]")
    /// `am` as it is written, with more words after it: only then can it be the German word. "Dr. van der Meer ... at 9 AM"
    /// is an English text with a German name in it.
    private static func isGermanAm(_ mark: String, before: String, after: String, _ allGerman: Bool, _ inEnglish: Bool) -> Bool {
        mark == "am" && has(moreWords, after)
            && (allGerman || has(germanAm, after) || (!inEnglish && has(germanPlace, after)) || has(umBefore, before))
    }
    // The rest of "7 to 9 PM", "2:00 to 3:30 PM", "19 bis 21 Uhr", "14-16 Uhr" after its first time.
    private static let rangeRest = regex("^(\\s?[-–—]\\s?|\\s(?:to|until|till|bis|and|und)\\s)([01]?[0-9]|2[0-3])(?:[:.]([0-5][0-9]))?(?!\\d)(?:"
        + gap + "(uhr\\b|[ap]m\\b|[ap]\\.m\\b\\.?))?")
    // "Gate 7 - 2:30 PM": the number is no time. "a table for 2 - 7 PM" may be one.
    private static let numbered = regex("\\b(?:gate|terminal|platform|track|room|row|seats?|hall|stage|zone|door|floor|level|bus|line|gleis|saal|raum|reihe|platz|halle|no\\.?|nr\\.?)[:#]?\\s$")
    // These only before a dash: "Studio 2 – 20:15", but "group 5 to 6 pm" is a range.
    private static let numberedDash = regex("\\b(?:flight|train|tram|block|coach|carriage|car|wagon|wagen|pier|quay|table|desk|booth|pavilion"
        + "|unit|suite|apartment|building|room\\s?no|exit|entrance|stop|screen|chapter|episode|season|number"
        + "|zimmer|tisch|portti|laituri|raide|vaunu|paikka|huone)[:#]?\\s$")
    // These have a number too, but also name an event or a place: "Day 2 - 16:00" is 16:00, "Open day 10 - 16:00" and "Tennis
    // court 18-19:30" are ranges. "Session 10 - 12:30" and "Group 10 - 12:30" may be either: no time is certain.
    private static let named = regex("(?:\\b(?:kino|tag)|(?<=\\p{L}\\s)(?<!\\b(?:your|the|our|my|in|at|on|for|is|with)\\s)(?:day|week|group|court|gruppe))[:#]?\\s$")
    private static let namedOrNumbered = regex("\\b(?:day|week|group|court|gruppe|studio|part|lane|section|session|auditorium|theat(?:re|er)|round|teil|sali)[:#]?\\s$")
    /// "a table for 2", "booked for 10": people or a time.
    private static let tableFor = regex("\\btables?\\sfor\\s$"), plannedFor = regex("\\b(?:booked|scheduled|set|planned|reserved|confirmed|down)\\sfor\\s$")
    // "LH 12 – 14:30": a flight and its time.
    private static let flightCode = regex("\\b(?!(?:AM|PM|AT|UM|KL|ON|TO|AB)\\s)(?:[A-Z]{2}|[A-Z]\\d|\\d[A-Z]|ICE|TGV|RJX)\\s$", [])
    private static let rangeBegins = regex("(?:^|[,:;(\\n]|\\b(?:is|runs|lasts|opens?|(?:mon|tues|wednes|thurs|fri|satur|sun)day|today|tomorrow|meeting|lunch|dinner|breakfast|brunch"
        + "|appointment|class|course|concert|party|event|workshop|conference|visit|call|tour|interview|training|show|exam|konzert|termin|treffen))\\s?$")
    // "open until 9 PM": an end, no start.
    private static let until = regex("\\b(?:until|till|bis)\\s$")
    private static let rangeLead = regex("\\b(?:from|between|at|von|zwischen|um|klo|kl\\.?)\\s$")
    private static let forBefore = regex("\\bfor\\s\\z")
    private static let sentenceEnd = regex("\\A\\.(?:\\s|\\z)")
    private static let textEnd = regex("\\A\\.(?:\\s*\\z|\\s+\\p{Lu})", [])

    /// The times of day written in `text`. "7 to 9 PM" is one time, its start: 19:00. Not the "22.12" of a day in `days`
    /// (22.12.2026 was read as 22:12), nor a price; "2:30 PM" is 14:30.
    static func times(in text: String, days: [Found]) -> [(offset: Int, hour: Int, minute: Int)] {
        let ns = text as NSString
        var sure: [(Int, Int, Int)] = [], dotted: [(Int, Int, Int)] = [], last: [(Int, Int, Int)] = []
        let inEnglish = has(english, text), allGerman = has(german, text) && !inEnglish
        func inDay(_ start: Int, _ end: Int) -> Bool { days.contains { start < $0.end && end > $0.offset } }
        func group(_ s: NSString, _ m: NSTextCheckingResult, _ i: Int) -> String? {
            m.range(at: i).location == NSNotFound ? nil : s.substring(with: m.range(at: i))
        }
        var rangeEnd = 0
        for m in timeRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let at = m.range.location, end = NSMaxRange(m.range)
            if at < rangeEnd || inDay(at, end) { continue }
            let from = max(0, at - 12)
            let before = ns.substring(with: NSRange(location: from, length: at - from)), after = ns.substring(from: end)
            let afterNS = after as NSString
            guard var hour = group(ns, m, 1).flatMap({ Int($0) }) else { continue }
            let minutes = group(ns, m, 3), minute = minutes.flatMap { Int($0) } ?? 0
            var mark = (group(ns, m, 4) ?? "").lowercased()
            if isGermanAm(group(ns, m, 4) ?? "", before: before, after: after, allGerman, inEnglish) { mark = "" }
            let isKlo = has(klo, before), dot = group(ns, m, 2) == "."
            var isStart = false
            if let r = first(rangeRest, after), !inDay(end + r.range(at: 2).location, end + NSMaxRange(r.range)) {
                let rest = afterNS.substring(from: NSMaxRange(r.range)), endMinutes = group(afterNS, r, 3)
                var endMark = (group(afterNS, r, 4) ?? "").lowercased()
                let link = (group(afterNS, r, 1) ?? ""), word = link.trimmingCharacters(in: .whitespaces).lowercased()
                if isGermanAm(group(afterNS, r, 4) ?? "", before: word + " ", after: rest, allGerman, inEnglish) { endMark = "" }
                let bare = minutes == nil && mark.isEmpty && !isKlo
                let sign = ["-", "–", "—"].contains(word), endHour = Int(group(afterNS, r, 2) ?? "") ?? 0, endMinute = endMinutes.flatMap { Int($0) } ?? 0
                // "Kiosk 3 - 2:30 PM" is hardly from 3 in the night. But "6 - 12 PM" is a morning.
                // The number can be the start of a range that ends there: from 7 on, and at most 8 hours long.
                let endsAt = (endMark.hasPrefix("p") ? endHour % 12 + 12 : endHour) * 60 + endMinute
                let longest = [hour, hour + 12].filter { $0 == hour || (hour <= 12 && endMark.hasPrefix("p")) }.map { (endsAt - $0 * 60 + 2880) % 1440 }.min()!
                let canStart = hour >= 7 && longest > 0 && longest <= 480
                let forWhat = ns.substring(with: NSRange(location: max(0, at - 24), length: min(24, at)))
                let people = has(forBefore, before) && !has(plannedFor, forWhat) && hour < 13
                let notStart = has(numbered, before) || has(flightCode, before) || (sign && (has(numberedDash, before)
                    || (!canStart && (has(named, before) || has(namedOrNumbered, before))) || (people && (has(tableFor, forWhat) || longest > 480))))
                let night = sign && endMark.hasPrefix("p") && hour < 7 && endHour != 12 && hour * 60 >= endHour * 60 + endMinute
                if !endMark.isEmpty || endMinutes != nil,
                   !(bare && notStart) {
                    if endMark.isEmpty, has(noTime, rest) { rangeEnd = end + NSMaxRange(r.range); continue }   // "12.50 - 14.30 euros"
                    if bare, !has(rangeLead, before) {
                        // A number and a time, or a range? "9 to 10:30" and "9-16:30" are ranges, and "12 – 14:30" right after the
                        // day, a comma or the event's name. Else no time is certain ("Christmas market 11 - 20:00", "Dinner for
                        // 2 to 7 PM"): the end was saved as the start.
                        let clear = has(rangeBegins, before) || days.contains { $0.end <= at && at - $0.end <= 1 }
                            || (hour >= 6 && link == word) || (canStart && longest <= 240)   // "Yoga 18 – 19:30"
                        if word == "and" || word == "und" || people || (sign && !has(named, before) && has(namedOrNumbered, before))
                            || (!clear && (night || (endMark.isEmpty && (sign || hour > endHour)))) { rangeEnd = end + NSMaxRange(r.range); continue }
                    }
                    rangeEnd = end + NSMaxRange(r.range)
                    isStart = true
                    if mark.isEmpty, !endMark.isEmpty {
                        mark = endMark
                        if (1...12).contains(hour), endMark != "uhr" {
                            // The start takes the end's half of the day, unless it would then come after it: "11 to 1 PM".
                            let pm = endMark.hasPrefix("p"), half = pm ? 12 : 0
                            let first = (hour % 12 + half) * 60 + minute
                            let last = (endHour % 12 + half) * 60 + endMinute
                            if first >= last { mark = pm ? "am" : "pm" }
                        } else { mark = "uhr" }
                    }
                }
            }
            if (minutes == nil && mark.isEmpty && !isKlo && !isStart) || has(until, before) { continue }
            if dot, mark.isEmpty, has(noTime, after) || has(priceBefore, before) { continue }
            let named = isKlo || !mark.isEmpty || has(timeWord, before)
            // "22.12. um 14:30": a day and month. But "on 22 December 2026, 14.10." ends its sentence with a time.
            let maybeDay = dot && !named && has(sentenceEnd, after) && hour >= 1 && (1...12).contains(minute)
            if maybeDay, !(has(textEnd, after) && besideDay(ns, days, at)) { continue }
            if hour <= 12, !mark.isEmpty, mark != "uhr" { hour = hour % 12 + (mark.hasPrefix("p") ? 12 : 0) }
            if maybeDay { last.append((at, hour, minute)) } else if dot, !named { dotted.append((at, hour, minute)) } else { sure.append((at, hour, minute)) }
        }
        // A bare "3.15" counts only when no time is written more plainly.
        return !sure.isEmpty ? sure : !dotted.isEmpty ? dotted : last
    }

    /// Right after a day written with its year.
    private static func besideDay(_ text: NSString, _ days: [Found], _ at: Int) -> Bool {
        days.contains { d in
            d.end <= at
                && text.substring(with: NSRange(location: d.offset, length: d.end - d.offset)).range(of: "20\\d{2}\\z", options: .regularExpression) != nil
                && text.substring(with: NSRange(location: d.end, length: at - d.end)).range(of: "\\A,?\\s{0,2}\\z", options: .regularExpression) != nil
        }
    }

    /// The whole name, "Jyväskylä" and "München" too.
    private static let toPlace = regex("\\bto\\s+(\\p{Lu}[\\p{Ll}\\p{M}]+(?:\\s\\p{Lu}[\\p{Ll}\\p{M}]+)?)", [])
    /// "add a dinner reservation", "add Anna's flight": another event than the chat's.
    private static let anotherEvent = regex(
        "\\b(?:add|put|save|store|schedule|book|create|make)\\s+(?:me\\s+)?(?:(?:an?|another|one\\s+more|new)\\b|(?!(?:today|tonight)\\b)\\p{L}+['’]s\\b)")
    private static let monthWord = regex("(?<!\\bwith\\s)\\b(?!may\\b)(" + monthPattern + ")\\b|\\b(?:in|on|this|next|early|late)\\s+(may)\\b")
    private static let ordinal = regex("\\b(\\d{1,2})(?:st|nd|rd|th)\\b")
    private static let weekday = regex("\\b(next\\s+)?(sun|mon|tues|wednes|thurs|fri|satur)days?\\b")
    private static let nearDay = regex("\\b(today|tonight|tomorrow)\\b")
    private static let partOfDay = regex("\\b(morning|afternoon|evening|tonight|noon|midnight)\\b")
    private static let looseDay = regex("\\b(?:week|weekend|month|year|yesterday)\\b")
    private static let atHour = regex("\\bat\\s+(\\d{1,2})(?![:.]?\\d)(?!\\s?[ap]\\.?m)")

    /// The request's own day and time, where it has any, are those of `start`: "add my flight on Tuesday to my calendar" is
    /// the chat's flight on a Tuesday, "put it on my calendar tomorrow at 10" is not.
    private static func sameTime(_ request: String, start: String, now: Date, calendar: Calendar) -> Bool {
        let event = days(in: start, reference: now, calendar: calendar)
        guard let day = event.first?.day, let time = times(in: start, days: event).first else { return false }
        let ns = request as NSString, whole = NSRange(location: 0, length: ns.length)
        func words(_ re: NSRegularExpression) -> [String] {
            re.matches(in: request, range: whole).map { m in
                (1..<m.numberOfRanges).compactMap { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)).lowercased() }.last ?? ""
            }
        }
        if has(looseDay, request) { return false }
        let own = days(in: request, reference: now, calendar: calendar)
        if own.contains(where: { $0.day != day }) { return false }
        if times(in: request, days: own).contains(where: { $0.hour != time.hour || $0.minute != time.minute }) { return false }
        if words(atHour).contains(where: { Int($0) != time.hour && (Int($0) ?? 0) + 12 != time.hour }) { return false }
        if words(monthWord).contains(where: { monthNumbers[$0] != calendar.component(.month, from: day) }) { return false }
        if words(ordinal).contains(where: { Int($0) != calendar.component(.day, from: day) }) { return false }
        let away = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: day)).day ?? 0
        if words(nearDay).contains(where: { away != ($0 == "tomorrow" ? 1 : 0) }) { return false }
        let names = ["sun", "mon", "tues", "wednes", "thurs", "fri", "satur"]
        let reach = request.range(of: "\\bnext\\s+\\p{L}+day", options: [.regularExpression, .caseInsensitive]) == nil ? 7 : 14
        // With the date itself beside it, a weekday may be any week's.
        if words(weekday).contains(where: { names.firstIndex(of: $0) != calendar.component(.weekday, from: day) - 1 || (own.isEmpty && away > reach) }) { return false }
        return !words(partOfDay).contains { part in
            switch part {
            case "morning": return time.hour >= 12
            case "afternoon": return !(12..<18).contains(time.hour)
            case "noon": return time.hour != 12
            case "midnight": return time.hour != 0
            default: return time.hour < 17
            }
        }
    }

    /// Kinds of event, and the words that say the same in the answer. "Event", "booking", "trip" and "ticket" may be any.
    private static let kinds: [String: Set<String>] = {
        var out: [String: Set<String>] = [
            "flight": ["flight", "fly", "flie", "flying", "plane", "flug", "lento"], "train": ["train", "rail", "zug", "juna"],
            "hotel": ["hotel", "hostel", "airbnb"], "meeting": ["meeting", "meet"], "concert": ["concert", "gig", "konzert", "konsertti"],
            "appointment": ["appointment", "visit", "checkup", "consultation", "dentist", "doctor", "haircut", "termin"],
            "visit": ["visit", "visiting"], "dinner": ["dinner", "supper"], "class": ["class", "lesson", "course"],
            "movie": ["movie", "film", "cinema"], "doctor": ["doctor", "gp"],
        ]
        for one in ["lunch", "breakfast", "brunch", "dentist", "birthday", "party", "wedding", "funeral", "interview", "workshop", "conference",
                    "deadline", "exam", "bus", "ferry", "haircut", "tour", "webinar", "delivery", "surgery", "call", "match", "game", "lesson",
                    "course", "yoga", "gym", "pilates", "massage", "physio", "therapy", "opera", "museum", "exhibition", "film", "theatre", "theater", "festival", "training", "barbecue", "picnic", "supper", "gig"] { out[one] = [one] }
        return out
    }()
    /// Words of a request that say nothing about which event it means.
    private static let plainWords: Set<String> = Set(("it that this these those them the my our your a an and or of for from to on in at with into onto as is are "
        + "i we you me us can could would will may might please now too also just then so ok okay hey thank thanks next upcoming first last same above "
        + "trip booking reservation itinerary event date ticket detail info information invitation entry one thing journey travel airport airline "
        + "calendar kalenteri add put save store schedule book create make booked scheduled saved mentioned found told said showed gave have has had "
        + "starting departing leaving departure all both whole today tonight tomorrow morning afternoon evening noon midnight "
        + "sunday monday tuesday wednesday thursday friday saturday am pm st nd rd th").split(separator: " ").map { stem(String($0)) })
        .union(monthNumbers.keys.filter { $0 != "jan" }.map(stem))
    /// Said around "put it on my calendar", about no event.
    private static let smallTalk: Set<String> = Set(("great good perfect nice awesome cool excellent wonderful super amazing lovely fine right correct exactly "
        + "yes yeah yep sure alright well oh wow sorry actually again love like want need know think remember forget let sound look help hi hello "
        + "find check search see go do does did don not no be been was were if when what which where how but because important read tell show give get got "
        + "lot million bunch much many news interesting confirmed approved ready best reminder set useful helpful brilliant fantastic glad happy finally sound appreciate appreciated "
        + "there here he she they him her any some more soon very really all right qwen cheers danke vielen dank kiitos").split(separator: " ").map { stem(String($0)) })
    /// A reason to take the chat's event: a word that points at it, or a name any event has.
    private static let points = regex("\\b(?:it|that|this|these|those|them|both|all|the\\s+(?:\\p{L}+\\s+)?one|the\\s+(?:departure|start(?:ing)?)\\s+(?:date|time)|above|mentioned|found|told|said|showed|gave"
        + "|trips?|bookings?|reservations?|itinerary|events?|dates?|tickets?|details?|info|information|invitation|journey)\\b")
    /// Alone these are no reason: "schedule time for work", "add my first day".
    private static let weakWords = Set("work family personal shared day time new google apple outlook phone".split(separator: " ").map(String.init))
    /// Of a list: "add both flights", "the last one".
    private static let ofSeveral = regex("\\b(?:last|first|both|all|them|these|those|flights|trains|meetings|appointments|events|bookings|reservations|trips|dates|tickets)\\b")
    /// Without the words that have no meaning of their own: "my work calendar", "this new flight", "that works for me".
    private static func withoutPhrases(_ text: String) -> String {
        [("\\b(?:work|family|personal|shared|google|apple|outlook|phone)(?:['’]s)?\\s+(?=calendars?\\b)", ""),
         ("\\b(this|that|these|those)\\s+new\\b", "$1"),
         ("\\b(?:this|that|the)\\s+(?:day|time)\\s+and\\s+(?=(?:the\\s+)?(?:date|day|time)\\b)", ""),
         ("\\b(?:this|that|the)\\s+(?:date|day|time)(?:\\s+and\\s+(?:the\\s+)?(?:date|day|time))?(?=\\s*(?:$|[,.!?]|works\\b|is\\b|suits\\b))", "this"),
         ("\\bthe\\s+(?:departure|start(?:ing)?)\\s+(?:date|time)s?(?:\\s+and\\s+(?:date|time))?\\b", "this"),
         ("\\b((?:the|my|this|that)\\s+(?:flight|train|bus|ferry|meeting|appointment|concert|event))\\s+(?:date|time)s?(?:\\s+and\\s+(?:date|time))?\\b", "$1"),
         ("\\bworks\\b(?!\\s+(?:on|at)\\b)|\\b(?:on|in|this)\\s+time\\b|\\bon\\s+(?:my|the)\\s+phone\\b", " "),
        ].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: [.regularExpression, .caseInsensitive]) }
    }
    private static func stem(_ word: String) -> String { word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word }
    private static let spacedCode = regex("\\b(?!(?:AM|PM|AT|ON|IN|TO|UM|KL|NO)\\s)([A-Z]{2})\\s(\\d{2,4})\\b", [])
    private static let codeWord = regex("\\b(?!(?:AM|PM)\\d)[A-Z]{2}\\d{2,4}\\b", [])
    private static let trainCode = regex("\\b(ICE|ECE|IC|EC|EN|NJ|RE|RB|IRE|IR|RJX|RJ|TGV|TER|AVE)\\s?(\\d{1,5})\\b", [])
    /// "ICE 599", "RE 7" as "ice599", "re7".
    private static func trainCodes(_ text: String) -> Set<String> {
        let ns = text as NSString
        return Set(trainCode.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            (ns.substring(with: $0.range(at: 1)) + ns.substring(with: $0.range(at: 2))).lowercased()
        })
    }
    private static func flightCodes(_ text: String) -> Set<String> {
        let joined = joinedCodes(text) as NSString
        return Set(codeWord.matches(in: joined as String, range: NSRange(location: 0, length: joined.length)).map { joined.substring(with: $0.range).lowercased() })
    }
    private static func joinedCodes(_ text: String) -> String {
        spacedCode.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "$1$2")
    }
    private static func wordSet(_ text: String) -> Set<String> {
        let plain = joinedCodes(text).folding(options: [.diacriticInsensitive], locale: nil).lowercased()
            .replacingOccurrences(of: "['’]s\\b", with: "", options: .regularExpression)
        return Set(plain.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.map(stem))
    }
    private static func kindsIn(_ words: Set<String>) -> Set<String> {
        Set(kinds.filter { !$0.value.isDisjoint(with: words) }.keys)
    }
    private static func names(_ text: String, _ word: String) -> Bool {
        let words = wordSet(text)
        if !(kinds[word] ?? [word]).isDisjoint(with: words) || (word == "flight" && has(codeWord, joinedCodes(text))) { return true }
        let trains = trainCodes(text)
        return trains.contains(word) || (word == "train" && !trains.isEmpty && !words.contains("flight"))
    }

    // "add <what> to my calendar", "add to my calendar <what>".
    private static let object = regex("\\b(?:add|put|save|store|schedule|book)\\b((?:(?!\\b(?:add|put|save|store|schedule|book)\\b)(?:[^.?!]|\\.(?=\\S)|(?<=[ap]\\.m)\\.)){0,160}?)"
        + "\\b(?:to|on|in|into|onto)\\s+(?:(?:my|the|our|your)\\s+)?(?:(?!(?:to|on|in|into|onto)\\b)[\\p{L}]+\\s+){0,2}calendars?\\b([^.?!\\n]*)")
    private static let withName = regex("\\bwith\\s+(\\p{Lu}\\p{L}+)", [])
    /// Which event a request means.
    private struct Meant {
        /// "the meeting with Anna" gives meeting and anna, "it" none: all of them must be in the answer.
        var words: Set<String> = []
        /// What the request says around it, when it then only points: "Anna's coming over, put that on my calendar".
        var before: Set<String> = []
        /// "Dentist! Add to my calendar": nothing points at the chat, so all of `before` must be in the answer.
        var bare = false
        /// The request has a reason to mean the chat's event at all; "add my first day at work" has none.
        var reason = false
        /// "both flights", "the last one": no single event of an answer that has several.
        var several = false
    }
    private static func meant(_ request: String, dated: Bool) -> Meant {
        let ns = request as NSString
        func part(_ m: NSTextCheckingResult, _ i: Int) -> String { ns.substring(with: m.range(at: i)) }
        func telling(_ text: String) -> Set<String> {
            let plain = withoutPhrases(text)
            return wordSet(trainCode.stringByReplacingMatches(in: plain, range: NSRange(location: 0, length: (plain as NSString).length), withTemplate: " "))
                .filter { !plainWords.contains($0) && $0.range(of: "^\\d+(?:st|nd|rd|th|am|pm|h)?$", options: .regularExpression) == nil }
        }
        var out = Meant(), what = request, around = "", pointsOnly = false
        if let m = first(object, request) {
            let tail = part(m, 2), after = ns.substring(from: NSMaxRange(m.range))
            what = part(m, 1)
            out.bare = wordSet(what).isEmpty
            pointsOnly = !out.bare
            around = ns.substring(to: m.range.location)
            // "Add to my calendar.\nDinner with Tom", "add this to my calendar\nBob's visit".
            if out.bare || (after.hasPrefix("\n") && wordSet(what).contains("this")) { around += "\n" + after }
            if out.bare || tail.trimmingCharacters(in: .whitespaces).hasPrefix(":") { what += " " + tail }
        }
        out.words = telling(what)
        if out.bare { out.words.subtract(smallTalk) }
        out.reason = !out.words.isSubset(of: weakWords) || (out.bare && out.words.isEmpty) || dated || has(points, what)
        out.several = has(ofSeveral, out.bare ? what + " " + around : what)
        // "The concert is great, put it on my calendar": what "it" is stands before.
        if out.words.isEmpty, pointsOnly || out.bare {
            out.words = Set(kinds.keys).intersection(wordSet(request))
            out.before = telling(around).subtracting(smallTalk)
        }
        for re in [withName, toPlace] {
            for m in re.matches(in: request, range: NSRange(location: 0, length: ns.length)) { out.words.formUnion(telling(part(m, 1))) }
        }
        let codes = flightCodes(request).union(trainCodes(request))
        out.words.formUnion(codes)
        if !codes.isEmpty { out.reason = true }
        return out
    }

    private static let sentenceBreak = regex("\\n+|(?<=[.!?])(?<!\\b(?:Dr|Mr|Ms|St|Nr|No)\\.)(?<!\\d\\.)\\s+(?=\\p{Lu})"
        + "|(?<=[:.]\\d{2}\\.|\\d{4}\\.)\\s+(?=\\p{Lu})|;\\s+|,?\\s+and\\s+(?=(?:your|the|you)\\s)", [])
    private static let arrives = regex("\\b(?:arriv|land|reach|return)"), comesIn = regex("\\b(?:arriv|land|reach)")
    private static func pieces(_ answer: String) -> [String] {
        let ns = answer as NSString
        var out: [String] = [], from = 0
        for m in sentenceBreak.matches(in: answer, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: from, length: m.range.location - from)))
            from = NSMaxRange(m.range)
        }
        return out + [ns.substring(from: from)]
    }
    /// The text names a kind of event that is none of those asked for.
    private static func others(_ text: String, _ asked: Set<String>) -> Bool {
        kindsIn(wordSet(text)).contains { kind in !asked.contains { !kinds[$0]!.isDisjoint(with: kinds[kind]!) } }
    }
    /// The parts of an answer that can be the event `words` name, the likeliest first. An answer may tell of several.
    private static func parts(_ answer: String, _ words: Set<String>, dated: Bool, now: Date, calendar: Calendar) -> [String] {
        let pieces = pieces(answer)
        if words.isEmpty { return dated ? [answer] + pieces : [answer] }
        let asked = words.filter { kinds[$0] != nil }, other = words.subtracting(asked)
        func all(_ t: String) -> Bool { words.allSatisfy { names(t, $0) } }
        func others(_ t: String) -> Bool { self.others(t, asked) }
        func several(_ t: String) -> Bool { Set(days(in: t, reference: now, calendar: calendar).map(\.day)).count > 1 }
        // Two events in one sentence cannot be told apart, unless it is one that ends on another day.
        func clear(_ t: String) -> Bool {
            guard several(t) else { return !others(t) || times(in: t, days: days(in: t, reference: now, calendar: calendar)).count < 2 }
            if others(t) { return false }
            let head = (t as NSString).substring(to: days(in: t, reference: now, calendar: calendar)[0].offset)
            return has(arrives, t) || other.allSatisfy { names(head, $0) }
        }
        let full = pieces.indices.filter { all(pieces[$0]) }
        let starts = full.isEmpty ? pieces.indices.filter { i in words.contains { names(pieces[i], $0) } }.prefix(1).map { $0 } : full
        var out = full.map { pieces[$0] }.filter(clear)
        for start in starts {
            var text = pieces[start]
            for next in pieces[(start + 1)...] {
                if others(next) || !kindsIn(wordSet(next)).isDisjoint(with: asked) && several(text + "\n" + next) { break }
                text += "\n" + next
            }
            if all(text), clear(text) { out.append(text) }
        }
        if all(answer), !others(answer), other.isEmpty, !several(answer) { out.append(answer) }
        return out
    }

    /// "Booking code XK1234", "XK1234 is your reservation number": no flight.
    private static let bookingCode = regex("\\b(?:(?:booking|reservation|confirmation|ticket|order)\\s+(?:code|number|no|id|reference|ref)|confirmation|reference|ref|pnr|locator|seat|gate|terminal|code)\\b\\.?\\s*[:#]?\\s*(?:is\\s+)?"
        + "(?-i:[A-Z]{2})\\s?\\d{2,4}\\b|\\b(?-i:[A-Z]{2})\\s?\\d{2,4}\\s+(?:is|as)\\s+(?:your|the)\\s+(?:booking|reservation|confirmation|ticket|order|reference|pnr|code)\\b")
    /// "Booking XK1234.": where no day, time or flight stands beside it.
    private static let booked = regex("\\b(?:booking|reservation|ticket|order)\\b\\s*[:#]?\\s*(?:is\\s+)?(?-i:[A-Z]{2})\\s?\\d{2,4}\\b")
    /// "Check-in opens on 21 December 2026 at 14:30": part of the flight, no event beside it. A hotel's check-in is one.
    private static let besideTrip = regex("^\\W*(?:(?:the|your|online|please|you\\s+can|now)\\s+){0,3}(?:check[- ]?in|boarding|doors?|gates?|bag(?:gage)?|luggage|(?:booking|reservation)\\s+(?:code|number|reference))\\b")
    private static let trip = regex("\\b(?:flights?|trains?)\\b"), stay = regex("\\b(?:hotel|hostel|airbnb|apartment|room)\\b")
    /// The answer tells of more than one event with a day and a time (those of another kind than asked for left out), or of
    /// another than `chosen`.
    private static func severalEvents(_ answer: String, _ asked: Set<String>, chosen: String, now: Date, calendar: Calendar) -> Bool {
        var starts: Set<String> = [], codes: Set<String> = []
        for piece in pieces(answer) {
            if !asked.isEmpty, others(piece, asked) { continue }
            if has(besideTrip, piece), !has(stay, piece) { continue }
            let days = days(in: piece, reference: now, calendar: calendar), times = times(in: piece, days: days)
            let loose = days.isEmpty && times.isEmpty && !has(trip, piece)
            let plain = (loose ? [bookingCode, booked] : [bookingCode]).reduce(piece) {
                $1.stringByReplacingMatches(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length), withTemplate: " ")
            }
            codes.formUnion(flightCodes(plain).union(trainCodes(plain)))
            guard let start = eventArgs(from: piece, now: now, calendar: calendar)?["start"], !has(comesIn, piece) else { continue }
            if Set(days.map(\.day)).count > 1, times.count > 1 { return true }
            starts.insert(start)
        }
        return starts.count > 1 || codes.count > 1 || (!starts.isEmpty && !starts.contains(chosen))
    }

    /// The event `request` means, from the chat's answers, the newest first: the newest that names a day and a time, as
    /// add_event's arguments. "Put it on my calendar" is the event the chat just named; what the request says of its own
    /// (a kind of event, a name, a place, a flight, a day, a time) must be in the answer too, so "add the meeting with
    /// Anna" never saves the chat's flight. "Add work to my calendar" says nothing of the chat's event: none. Not an older one when a newer answer gives only other days ("Dinner is on 23
    /// December"). Nil: none.
    public static func chatEvent(for request: String, answers: [String], now: Date, calendar: Calendar = .current) -> [String: String]? {
        guard !has(anotherEvent, request) else { return nil }
        let dated = [monthWord, ordinal, weekday, atHour].contains { has($0, request) } || !days(in: request, reference: now, calendar: calendar).isEmpty
        let meant = meant(request, dated: dated)
        guard meant.reason else { return nil }
        let words = meant.words, before = meant.before, asked = words.filter { kinds[$0] != nil }
        let tomorrow = calendar.startOfDay(for: now).addingTimeInterval(86400)
        func aheadDays(_ text: String) -> [Date] { days(in: text, reference: now, calendar: calendar).map(\.day).filter { $0 >= tomorrow } }
        var newer: Set<Date> = []
        for answer in answers {
            // It points at its own words, and they are not in this answer.
            let pointed = meant.bare ? before.allSatisfy { names(answer, $0) } : before.isEmpty || before.contains { names(answer, $0) }
            if !pointed { newer.formUnion(aheadDays(answer)); continue }
            for part in parts(answer, words, dated: dated, now: now, calendar: calendar) {
                guard let args = eventArgs(from: part, now: now, calendar: calendar), let start = args["start"] else { continue }
                guard sameTime(request, start: start, now: now, calendar: calendar) else { continue }
                if meant.several, severalEvents(answer, asked, chosen: start, now: now, calendar: calendar) { return nil }
                let day = days(in: start, reference: now, calendar: calendar).first?.day
                return newer.isEmpty || day.map(newer.contains) == true ? args : nil
            }
            // Clearly about something else ("Dinner is on 23 December" for "add my flight"): it does not count.
            let found = kindsIn(wordSet(answer))
            let place = first(toPlace, answer).map { (answer as NSString).substring(with: $0.range(at: 1)) }
            if !asked.isEmpty, !found.isEmpty, found.isDisjoint(with: asked) { continue }
            if !words.isEmpty, !words.subtracting(asked).isEmpty, let place, wordSet(place).isDisjoint(with: words) { continue }
            newer.formUnion(aheadDays(answer))
        }
        return nil
    }

    /// The arguments for add_event taken from the chat's own words ("Your next flight is LF718 to Hangzhou on
    /// Tuesday, 22 December 2026, departing at 14:30"), for when the model will not write the call itself. The
    /// app saves it straight to the calendar, without a card, so a guess must not get this far (see chatEvent).
    /// Nil without a day ahead and a time in the same text.
    public static func eventArgs(from text: String, now: Date, calendar: Calendar = .current) -> [String: String]? {
        let days = days(in: text, reference: now, calendar: calendar)
        guard let first = days.first(where: { $0.day >= calendar.startOfDay(for: now) }) else { return nil }
        let times = times(in: text, days: days)
        // The departure time: the first after "depart"/"leave", else the time nearest the day ("departs at 14:30 on 22
        // December, arriving at 08:45 on 23 December" took 08:45: a reviewer's replay).
        let leaves = text.range(of: "\\b(?:depart|departs|departing|departure|leave|leaves|leaving)\\b",
                                options: [.regularExpression, .caseInsensitive]).map { NSRange($0, in: text).location }
        let afterLeave = leaves.flatMap { at in times.first(where: { $0.offset > at }) }
        guard let time = afterLeave ?? times.min(by: { abs($0.offset - first.offset) < abs($1.offset - first.offset) })
        else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day], from: first.day)
        let start = String(format: "%04d-%02d-%02d %02d:%02d", parts.year!, parts.month!, parts.day!, time.hour, time.minute)
        let code = text.range(of: "\\b[A-Z]{2}\\s?\\d{2,4}\\b", options: .regularExpression).map { String(text[$0]) }
        let place = self.first(toPlace, text).map { (text as NSString).substring(with: $0.range(at: 1)) }
        let isFlight = text.range(of: "\\bflight\\b", options: [.regularExpression, .caseInsensitive]) != nil
        var title = isFlight ? "Flight" : "Event"
        if let code { title += " " + code }
        if let place { title += " to " + place }
        return ["title": title, "start": start]
    }
}
