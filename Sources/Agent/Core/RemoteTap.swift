import CoreGraphics
import Foundation

/// "Tap Done", "press the Settings button": which button is meant by its name. Pure, so every phrase is tested on a Mac.
/// RemoteTapper looks at the screen and presses. Commands that existed before ("tap", "press enter") are asked first.
public enum RemoteTap {
    /// A button asked for by its name.
    public struct Order: Equatable, Sendable {
        /// 1 to 4 words, small letters, no signs.
        public let name: String
        /// Not "press on with it" or "tap water": names like these count only when a button is called exactly that.
        public let isPlain: Bool
        /// Also said with a word that means a button and little else. "Hit the road" and "choose life" are not clear.
        public let isClear: Bool
        /// "Now" was said at the end: a part of the button's name ("Buy now"), or only of the sentence ("tap done now").
        public let endsInNow: Bool
    }

    private static let clearVerbs: Set<String> = ["tap", "click", "press"]
    private static let otherVerbs: Set<String> = ["hit", "select", "choose"]
    private static let polite: Set<String> = ["please", "hey", "ok", "okay", "now", "so", "can", "could", "would", "will", "you", "just"]
    private static let noName: Set<String> = ["the", "button", "key", "it", "that", "this", "here", "there", "one", "screen"]
    /// What goes on with a sentence, at the start of the name and anywhere in it.
    private static let talkStart: Set<String> = ["on", "with", "in", "into", "out", "for", "from", "to", "and", "or", "of", "a", "an", "the", "up", "down",
                                                 "ahead", "away", "against", "through", "by", "at", "if", "when", "any", "some", "between", "twice", "again"]
    private static let talkAnywhere: Set<String> = ["it", "that", "this", "these", "those", "me", "you", "him", "her", "us", "them", "your", "his", "our", "their",
                                                    "is", "was", "are", "were", "has", "had", "will", "would"]
    private static let compounds: [String: Set<String>] = [
        "tap": ["water", "dance", "dancing", "dancer", "dancers", "beer", "shoes"],
        "click": ["bait", "baiting", "track", "farm", "farms", "rate", "rates", "wheel"],
        "press": ["release", "releases", "conference", "conferences", "kit", "office", "officer", "secretary", "coverage", "freedom", "charges"],
    ]

    static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.map { $0 == "okay" ? "ok" : String($0) }
    }

    public static func order(for said: String) -> Order? {
        var w = words(said)
        while let first = w.first, polite.contains(first) { w.removeFirst() }
        guard let verb = w.first, clearVerbs.contains(verb) || otherVerbs.contains(verb) else { return nil }
        w.removeFirst()
        var goesOn = false   // "press on" is talk more often than a button
        if w.count > 1, w[0] == "on" { w.removeFirst(); goesOn = verb != "tap" && verb != "click" }
        var now = false
        while w.count > 1, let last = w.last {
            if last == "please" || last == "thanks" { w.removeLast() }
            else if last == "now", w[w.count - 2] != "not" { w.removeLast(); now = true }   // the button "Not now"
            else if w.count > 2, w.suffix(2) == ["thank", "you"] { w.removeLast(2) }
            else { break }
        }
        // "Tap Done, tap Done".
        if let again = w.firstIndex(of: verb), w[..<again] == w[(again + 1)...] { w.removeSubrange(again...) }
        if w.count > 1, w[0] == "the" { w.removeFirst() }
        if w.count > 1, w.last == "button" { w.removeLast() }
        guard (1...4).contains(w.count), !(w.count == 1 && noName.contains(w[0])) else { return nil }
        let plain = !goesOn && !talkStart.contains(w[0]) && !w.contains(where: talkAnywhere.contains)
            && !(w.count <= 2 && compounds[verb]?.contains(w[0]) == true)
        return Order(name: w.joined(separator: " "), isPlain: plain, isClear: plain && clearVerbs.contains(verb), endsInNow: now)
    }

    /// Silence that ends the command when the name may still follow; nil: no such command. "Tap" alone is a whole command, a
    /// click at the pointer's place, so it waits only a little longer than others do.
    static func pause(after heard: String) -> Double? {
        var w = words(heard)
        while let first = w.first, polite.contains(first) { w.removeFirst() }
        guard let verb = w.first, clearVerbs.contains(verb) || otherVerbs.contains(verb) else { return nil }
        if w.count == 1 { return verb == "tap" || verb == "click" ? 1.4 : RemoteHearing.longPause }
        return [["on"], ["the"], ["on", "the"]].contains(Array(w.dropFirst())) ? RemoteHearing.longPause : nil
    }

    // MARK: Which button

    /// One button on the screen: the names it answers to and its place. `.null`: the place is not known.
    public struct Button: Sendable {
        public let names: [String], frame: CGRect
        public init(names: [String], frame: CGRect) { self.names = names; self.frame = frame }
    }

    public enum Match: Equatable, Sendable {
        /// One button. More than one index: the same button seen more than once, such as a switch and its row.
        case found([Int])
        case none, several
        /// Only nearly the name of a button that sends, deletes, buys or publishes.
        case needsFullName
    }

    /// The whole name first, then its first words, then one letter heard wrong.
    public static func match(_ order: Order, among buttons: [Button]) -> Match {
        let said = letters(order.name)
        func search(_ fits: ([String]) -> Bool) -> [Int] {
            buttons.indices.filter { i in buttons[i].names.contains { fits(words($0)) } }
        }
        var exact = order.endsInNow ? search { $0.joined() == said + "now" } : []
        if exact.isEmpty { exact = search { $0.joined() == said } }
        if !exact.isEmpty { return onePlace(exact, buttons) ? .found(exact) : .several }
        guard order.isPlain else { return .none }
        var near = search { label in label.indices.dropFirst().contains { label[..<$0].joined() == said } }
        // Not with a number: "model 1" is not nearly "model 2". Short words are too easily another one ("one", "done").
        if near.isEmpty, order.isClear, said.count >= 4, !said.contains(where: \.isNumber) {
            near = search { let name = $0.joined(); return name.count >= 4 && RemoteHearing.distance(said, name) == 1 }
        }
        guard !near.isEmpty else { return .none }
        if near.contains(where: { buttons[$0].names.contains(where: isSerious) }) { return .needsFullName }
        return onePlace(near, buttons) ? .found(near) : .several
    }

    private static func letters(_ name: String) -> String { words(name).joined() }

    /// Whether all of these lie on one another: the middle of each is inside the first, or the other way round.
    private static func onePlace(_ found: [Int], _ buttons: [Button]) -> Bool {
        let first = buttons[found[0]].frame
        func middle(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
        return found.dropFirst().allSatisfy {
            let f = buttons[$0].frame
            return !first.isNull && !f.isNull && (first.contains(middle(f)) || f.contains(middle(first)))
        }
    }

    private static let seriousStarts = ["delet", "remov", "eras", "clear", "reset", "trash", "discard", "forget", "uninstall", "overwrit", "replac",
                                        "buy", "pay", "purchas", "subscri", "unsubscri", "order", "checkout", "donat", "upgrad", "transfer",
                                        "send", "submit", "publish", "post", "shar", "upload", "repl", "call", "allow", "approv", "accept", "agree",
                                        "confirm", "disconnect", "block", "logout", "signout", "leav", "trial", "redeem", "yes"]

    /// Whether a button of this name sends, deletes, buys or publishes something, or gives leave to. It needs its full name.
    public static func isSerious(_ label: String) -> Bool {
        let w = words(label)
        return w.contains { word in seriousStarts.contains(where: word.hasPrefix) }
            || w.starts(with: ["log", "out"]) || w.starts(with: ["sign", "out"])
            || w.first == "cancel" && w.count > 1   // "Cancel" alone only closes
            || w.first == "new" && w.last == "key"   // the old one stops working
            || label.unicodeScalars.contains { $0.properties.generalCategory == .currencySymbol }
    }

    // MARK: Other apps

    /// The only names that iOS's own search for a button is asked in another app. The app sees nothing of that screen, and no
    /// list of dangerous names is complete in every language; this one can grow when the way has been seen working.
    /// "Allow" gives leave to something: a tester asked for it (28 Dec 2026), for prompts such as Chrome's.
    public static let elsewhere = ["done", "cancel", "back", "next", "close", "settings", "allow"]

    /// Phrases the recognizer should expect.
    public static let hints = ["tap Done", "tap Send", "tap Cancel", "tap Save", "tap Next", "tap Allow", "press Settings"]
}
