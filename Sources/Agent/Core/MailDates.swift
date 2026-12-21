import Foundation

/// Finds the calendar days written in an email, so the app (not the model) can tell which of several emails is
/// about the nearest day still ahead: "my next flight". The phone's model picked the wrong email from the short
/// previews (Duo, 20 Dec 2026). Pure text work; nothing here is logged.
public enum MailDates {
    public struct Found: Equatable, Sendable {
        public let day: Date     // noon of that day
        public let offset: Int   // UTF-16 offset in the text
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
                // (codexmb's replay, 20 Dec 2026), "28 December" in a January email was last year's.
                let refYear = calendar.component(.year, from: reference)
                guard let same = make(refYear, m, d) else { return }
                let gap = same.timeIntervalSince(reference), half = 183.0 * 86400
                y = gap < -half ? refYear + 1 : (gap > half ? refYear - 1 : refYear)
            }
            guard let y, let date = make(y, m, d) else { return }
            out.append(Found(day: date, offset: range.location))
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
        each("(?<![\\d./])(\\d{1,2})[./](\\d{1,2})[./](20\\d{2}|\\d{2})(?![\\d./])") { m in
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

    /// The arguments for add_event taken from the chat's own words ("Your next flight is LF718 to Hangzhou on
    /// Tuesday, 22 December 2026, departing at 14:30"), for when the model will not write the call itself: the app
    /// puts the event on a card and the user confirms it there, so a wrong guess is seen before anything is saved.
    /// Nil without a day ahead and a time in the same text.
    public static func eventArgs(from text: String, now: Date, calendar: Calendar = .current) -> [String: String]? {
        let ahead = days(in: text, reference: now, calendar: calendar)
            .filter { $0.day >= calendar.startOfDay(for: now) }
        guard let first = ahead.first else { return nil }
        let ns = text as NSString
        let timeRegex = try! NSRegularExpression(pattern: "\\b([01]?\\d|2[0-3])[:.]([0-5]\\d)\\b")
        let times = timeRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        // The departure time: the first after "depart"/"leave", else the time nearest the day ("departs at 14:30 on 22
        // December, arriving at 08:45 on 23 December" took 08:45: codexmb's replay).
        let leaves = text.range(of: "\\b(?:depart|departs|departing|departure|leave|leaves|leaving)\\b",
                                options: [.regularExpression, .caseInsensitive]).map { NSRange($0, in: text).location }
        let afterLeave = leaves.flatMap { at in times.first(where: { $0.range.location > at }) }
        guard let time = afterLeave ?? times.min(by: { abs($0.range.location - first.offset) < abs($1.range.location - first.offset) })
        else { return nil }
        let hour = Int(ns.substring(with: time.range(at: 1)))!, minute = Int(ns.substring(with: time.range(at: 2)))!
        let parts = calendar.dateComponents([.year, .month, .day], from: first.day)
        let start = String(format: "%04d-%02d-%02d %02d:%02d", parts.year!, parts.month!, parts.day!, hour, minute)
        let code = text.range(of: "\\b[A-Z]{2}\\s?\\d{2,4}\\b", options: .regularExpression).map { String(text[$0]) }
        let place = text.range(of: "\\bto\\s+([A-Z][a-z]+(?:\\s[A-Z][a-z]+)?)", options: .regularExpression)
            .map { String(text[$0]).replacingOccurrences(of: "to ", with: "") }
        let isFlight = text.range(of: "\\bflight\\b", options: [.regularExpression, .caseInsensitive]) != nil
        var title = isFlight ? "Flight" : "Event"
        if let code { title += " " + code }
        if let place { title += " to " + place }
        return ["title": title, "start": start]
    }
}
