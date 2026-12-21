import Foundation

/// The personal answers (all optional): a name, what the user works on, what they would like help with, how answers
/// should be and the language to answer in. They become one or two short sentences added to the chat's system message
/// on this phone (never to a connected app's or Server mode's requests, which bring their own messages). Nothing here
/// leaves the phone. The Android app's PersonalStart, word for word.
public struct PersonalStart: Equatable, Sendable {
    /// The choices offered for "What would you like help with?", in the order shown.
    public static let helpChoices = ["Coding", "Research", "Writing", "Hardware", "Learning"]
    /// The choices offered for "How should answers be?"; one or none.
    public static let styleChoices = ["Short", "Detailed", "Code first"]
    /// Longest name kept, in characters.
    public static let nameLimit = 40
    /// Longest "What do you work on?" kept, in characters.
    public static let workLimit = 120
    /// Longest "Answer in" kept, in characters.
    public static let languageLimit = 30
    /// Longest name for the assistant kept, in characters.
    public static let agentLimit = 30

    public var name: String
    public var work: String
    public var help: [String]
    public var style: String
    public var language: String
    /// What the user calls the assistant ("Ada"); blank: no name.
    public var agent: String

    public init(name: String = "", work: String = "", help: [String] = [], style: String = "", language: String = "",
                agent: String = "") {
        self.agent = agent
        self.name = name
        self.work = work
        self.help = help
        self.style = style
        self.language = language
    }

    /// A typed answer as kept: one line (tabs become spaces), no control characters, no surrounding or doubled spaces,
    /// at most `limit` characters.
    public static func cleanLine(_ raw: String, limit: Int) -> String {
        let oneLine = raw.components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .components(separatedBy: .controlCharacters).joined()
        let squeezed = oneLine.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return String(squeezed.prefix(limit)).trimmingCharacters(in: .whitespaces)
    }

    /// The name as kept: one line, at most `nameLimit` characters.
    public static func cleanName(_ raw: String) -> String {
        cleanLine(raw, limit: nameLimit)
    }

    /// "What do you work on?" as kept: one line, at most `workLimit` characters.
    public static func cleanWork(_ raw: String) -> String {
        cleanLine(raw, limit: workLimit)
    }

    /// "Answer in" as kept: one line, at most `languageLimit` characters. Blank: the language the user writes in.
    public static func cleanLanguage(_ raw: String) -> String {
        cleanLine(raw, limit: languageLimit)
    }

    /// The assistant's name as kept: one line, at most `agentLimit` characters.
    public static func cleanAgent(_ raw: String) -> String {
        cleanLine(raw, limit: agentLimit)
    }

    /// The help choices as kept: only the offered ones, each once, in the offered order. Answers saved by older
    /// versions (Ideas, Work, Fun) are not offered any more and so are dropped here.
    public static func cleanHelp(_ raw: [String]) -> [String] {
        helpChoices.filter { raw.contains($0) }
    }

    /// The answer style as kept: one of the offered ones, or "" for none.
    public static func cleanStyle(_ raw: String) -> String {
        styleChoices.contains(raw) ? raw : ""
    }

    /// This with every answer cleaned.
    public var cleaned: PersonalStart {
        PersonalStart(name: Self.cleanName(name), work: Self.cleanWork(work), help: Self.cleanHelp(help),
                      style: Self.cleanStyle(style), language: Self.cleanLanguage(language), agent: Self.cleanAgent(agent))
    }

    /// What is stored, as labelled lines for the About you sheet's first page, in the order asked. Empty: nothing.
    public var stored: [(label: String, value: String)] {
        let c = cleaned
        return [("Your name", c.name), ("Assistant's name", c.agent), ("You work on", c.work),
                ("Help with", c.help.joined(separator: ", ")), ("Answers", c.style), ("Answer in", c.language)]
            .filter { !$0.1.isEmpty }.map { (label: $0.0, value: $0.1) }
    }

    /// "The user is Ana, who works on iOS apps in Swift; they want help with coding and hardware. Answer in Finnish and
    /// keep answers short." Nil when nothing was answered.
    public var systemLine: String? {
        let n = Self.cleanName(name)
        let w = Self.trimEnd(Self.cleanWork(work))
        let h = Self.cleanHelp(help).map { $0.lowercased() }
        let s = Self.cleanStyle(style)
        let l = Self.trimEnd(Self.cleanLanguage(language))

        var who = ""
        if !n.isEmpty { who = "The user is \(n)" + (w.isEmpty ? "" : ", who works on \(w)") }
        else if !w.isEmpty { who = "The user works on \(w)" }
        if !h.isEmpty {
            who = who.isEmpty ? "The user wants help with \(Self.list(h))" : who + "; they want help with \(Self.list(h))"
        }

        var how: [String] = []
        if !l.isEmpty { how.append("answer in \(l)") }
        if s == "Short" { how.append("keep answers short") }
        if s == "Detailed" { how.append("give detailed answers") }
        if s == "Code first" { how.append("lead with code, then explain briefly") }
        let answers = how.joined(separator: " and ")

        var sentences: [String] = []
        let a = Self.trimEnd(Self.cleanAgent(agent))
        if !a.isEmpty { sentences.append("Your name is \(a).") }
        if !who.isEmpty { sentences.append(who + ".") }
        if !answers.isEmpty { sentences.append(answers.prefix(1).uppercased() + answers.dropFirst() + ".") }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// "Ana · iOS apps in Swift · Coding, Hardware · Short · Finnish", for the download screen. Nil: nothing.
    public var summary: String? {
        let parts = [Self.cleanName(name), Self.cleanWork(work), Self.cleanHelp(help).joined(separator: ", "),
                     Self.cleanStyle(style), Self.cleanLanguage(language),
                     Self.cleanAgent(agent).isEmpty ? "" : "Assistant: " + Self.cleanAgent(agent)].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Without trailing spaces and punctuation, so the sentence ends with one full stop.
    static func trimEnd(_ s: String) -> String {
        var out = s
        while let last = out.last, " .,;:!".contains(last) { out.removeLast() }
        return out
    }

    /// "a", "a and b", "a, b and c".
    static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items.last!
    }
}
