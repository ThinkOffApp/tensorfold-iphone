import Foundation

/// What a short spoken reply means while a card asks whether to do something (send a Slack message, store a calendar
/// event, set a timer): a tester, 20 Dec 2026, "let's make it smooth, all talk. I can say 'store the event' … and 'send'".
/// Only a whole utterance counts, so a sentence that merely contains "send" is a new request, not a yes.
public enum VoiceConfirm {
    public enum Answer: Equatable, Sendable { case yes, no, other }

    private static let yes: Set<String> = [
        "yes", "yep", "yeah", "ok", "okay", "sure", "confirm", "do it", "go ahead",
        "send", "send it", "send that", "send the message", "send message", "yes send", "yes send it", "post", "post it",
        "store", "store it", "store the event", "store event", "save", "save it", "save the event", "save event",
        "add", "add it", "add the event", "add event", "set it", "start it", "run it",
        "allow", "allow it", "allow that", "yes allow", "yes allow it",
        "yes yes", "yes ok", "yes okay", "ok yes", "okay yes", "yeah sure", "yes sure", "sure yes", "yes do it", "yes do that",
        "do that", "please do", "yes it is", "that's right", "correct", "right", "yes that's right", "sounds good", "perfect",
        // What the recognizer makes of "save" and "send" often enough.
        "safe", "safe it", "sent", "sent it", "saved", "save that", "send this", "add that", "add this", "store that",
        // "Add it" heard as "edit" on the Duo (20 Dec 2026), and its near forms.
        "edit", "edit it", "added", "added it",
        // Finnish.
        "kyllä", "joo", "juu", "jep", "kyllä joo", "joo joo", "selvä", "tee se", "kyllä tee se", "sopii", "ok sopii", "joo sopii",
        "lähetä", "lähetä se", "lähetä viesti", "kyllä lähetä", "joo lähetä", "kyllä lähetä se", "joo lähetä se",
        "lisää", "lisää se", "kyllä lisää", "joo lisää", "kyllä lisää se", "joo lisää se",
        "tallenna", "tallenna se", "kyllä tallenna", "joo tallenna", "kyllä tallenna se", "joo tallenna se",
    ]
    private static let no: Set<String> = [
        "no", "nope", "cancel", "cancel it", "cancel that", "don't", "don't send", "don't send it", "do not send",
        "do not send it", "don't save", "don't save it", "don't store it", "stop", "never mind", "nevermind", "discard",
        "discard it", "no thanks", "no thank you", "drop it", "forget it",
        "ei", "ei ei", "älä", "peru", "peru se", "peruuta", "peruuta se", "ei peru", "ei peruuta", "unohda", "unohda se",
        "älä lähetä", "älä lähetä sitä", "ei lähetetä", "älä lisää", "älä lisää sitä", "älä tallenna", "älä tallenna sitä",
    ]

    /// The app's own spoken questions end in "Shall I?", which is in neither list, so the microphone catching the end
    /// of the question is not taken for an answer.
    /// `button`: the card's own button ("Send", "Add"), when known. A yes that names an action must name the card's:
    /// "send it" does not confirm a calendar card, "add it" does not send a Slack message.
    public static func reading(_ heard: String, button: String? = nil) -> Answer {
        let lowered = heard.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let kept = String(String.UnicodeScalarView(lowered.unicodeScalars.filter {
            CharacterSet.letters.contains($0) || $0 == " " || $0 == "'"
        }))
        var words = kept.split(separator: " ").map(String.init)
        while let last = words.last, ["please", "now", "thanks", "kiitos", "nyt"].contains(last) { words.removeLast() }
        let said = words.joined(separator: " ")
        if no.contains(said) { return .no }
        func finnish(_ pattern: String) -> Bool { said.range(of: "^(?:" + pattern + ")$", options: .regularExpression) != nil }
        // "älä lähetä viestiä", "joo peruuta", "ei vielä": a no comes before the button's own words below.
        if finnish("(?:(?:ei|joo|kyllä|no|ok|okei)\\s+)*(?:(?:älä|ei|en)\\s+(?:lähetä|lähetetä|lisää|lisätä|tallenna|tallenneta)"
                   + "|peru|peruuta|lopeta|unohda|keskeytä|en halua|ei tarvitse|ei tarvii|ei vielä)"
                   + "(?:\\s+(?:se|sitä|tätä|viesti|viestiä|tapahtuma|tapahtumaa))?(?:\\s+vielä)?") { return .no }
        // A number is more than a yes ("send 2" lost its digit and became "send": a reviewer's replay).
        if heard.contains(where: \.isNumber) { return .other }
        if let button = button?.lowercased() {
            // "sent" and "safe": what the recognizer often hears for "send" and "save".
            let sends = ["send", "sent", "post", "lähetä"]
            let saves = ["add", "save", "safe", "saved", "store", "put", "edit", "added", "lisää", "tallenna"]
            let cardSends = sends.contains { button.contains($0) }, cardSaves = saves.contains { button.contains($0) }
            if !cardSends, words.contains(where: sends.contains) { return .other }
            if !cardSaves, words.contains(where: saves.contains), !words.contains("don't"), !words.contains("not") { return .other }
        }
        if yes.contains(said) { return .yes }
        // "kyllä, lähetä viesti", "okei", "joo tee se"; "lähetä se huomenna" and "lähetä viesti Annalle" are new requests.
        if finnish("(?:(?:kyllä|joo|juu|jep|ok|okei|selvä)\\s+)*(?:kyllä|joo|okei|(?:lähetä|lisää|tallenna|tee)(?:\\s+(?:se|viesti|tapahtuma))?"
                   + "(?:\\s+(?:kalenteriin|slackiin))?)") { return .yes }
        // The same said in the user's own words, as the card itself puts it: "add to calendar" (the card asks "Add to
        // Calendar?"; it was not in the list and the card was dropped: Duo, 20 Dec 2026), "send it to the team",
        // "yes, save it to my calendar". Still the whole utterance, and the thing named is "it" or "the/my …", so
        // "send a message to Anna" or "add milk to my list" stays a new request.
        func whole(_ pattern: String) -> Bool { said.range(of: "^(?:" + pattern + ")$", options: .regularExpression) != nil }
        let lead = "(?:(?:yes|yep|yeah|ok|okay|sure|please|and|just|then|go ahead and)\\s+)*"
        // Only the card's own thing: any other noun or a word after it ("send that tomorrow", "send the invoice":
        // a reviewer's replay, 20 Dec 2026) is a new request.
        let thing = "(?:\\s+(?:it|that|this|them|message|event|(?:the|my)\\s+(?:message|event|flight|meeting|trip|reminder|timer|one)))?"
        let place = "(?:\\s+(?:to|on|in|into)\\s+(?:it|slack|(?:(?:the|my)\\s+)?(?:calendar|team|channel|slack)(?:\\s+(?:calendar|channel))?))?"
        if whole(lead + "(?:add|save|store|send|post|put|confirm|allow|do)" + thing + place) { return .yes }
        if whole("(?:(?:no|nope|please)\\s+)*(?:cancel|stop|discard|drop|forget|don't|do not)(?:\\s+(?:add|save|store|send|post))?"
                 + thing) { return .no }
        return .other
    }

    /// For the log when an answer to a card was not understood: its shape, never its words.
    public static func shape(_ heard: String) -> String {
        let words = heard.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init)
        let sends = words.contains { ["send", "sent", "post"].contains($0) }
        let saves = words.contains { ["add", "save", "safe", "store", "put"].contains($0) }
        let agrees = words.contains { ["yes", "yeah", "yep", "ok", "okay", "sure"].contains($0) }
        return "\(words.count) words, a send word \(sends), a save word \(saves), a yes word \(agrees)"
    }

    /// A note or a card's question as the voice says it: letters, digits and plain punctuation only (no emoji, no "#").
    public static func spoken(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(.whitespaces).union(CharacterSet(charactersIn: ".,:;!?'\"-()"))
        let kept = String(String.UnicodeScalarView(text.unicodeScalars.filter { allowed.contains($0) && !$0.properties.isVariationSelector }))
        return kept.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }
}
