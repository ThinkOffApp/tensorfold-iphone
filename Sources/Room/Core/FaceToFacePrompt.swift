// The text rules of a face to face turn: what the model is asked, and what is done with its words. No microphone, sound
// or network code, so every build has this file: the chat uses these rules too. Group mode itself is compiled only with
// SENSORS_ENABLED=YES (project.yml, FaceToFaceLogic.swift).
import Foundation

/// Who said a line heard face to face.
enum FaceSpeaker: Equatable, Hashable {
    case person
    case phone(Int)
}

/// One finished line: who said it and what speech recognition heard.
struct FaceLine: Equatable {
    var speaker: FaceSpeaker
    var text: String

    /// "Fold8" for a named phone, "Phone 2" for an unnamed one, "person" for a person.
    func author(names: [Int: String]) -> String {
        switch speaker {
        case .person: return "person"
        case .phone(let id): return names[id] ?? "Phone \(id)"
        }
    }

    /// The line as the model gets it: "[Face to face] Fold8: <text>" or "[Face to face] person: <text>".
    func modelLine(names: [Int: String]) -> String { "[Face to face] \(author(names: names)): \(text)" }
}

enum FaceToFacePrompt {
    static func asks(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") }

    /// A lone "oh" or "ok" at the table is not a question to the phones; "yes" and "no" are only after one of theirs.
    /// (16 Dec 2026: the Duo answered "No", "No" and "Oh", and both phones then talked about nothing.)
    static func isAside(_ text: String, afterQuestion: Bool) -> Bool {
        let joined = text.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
        let words = RoomText.normalized(joined).split(separator: " ").map(String.init)
        // "Hey, stop": they have stopped, and there is nothing to answer (16 Dec 2026: the Fold worked out an answer to "stop").
        let halts: Set<String> = ["stop", "wait", "cancel", "quiet", "enough"]
        let around: Set<String> = ["hey", "ok", "okay", "please", "now", "duo", "fold", "fold8", "both", "it", "thats", "be", "no"]
        if words.count <= 5, words.contains(where: halts.contains), words.allSatisfy({ halts.contains($0) || around.contains($0) }) { return true }
        guard (1...3).contains(words.count) else { return false }
        // One word of a sentence the microphone caught only a piece of ("There's": the Duo made up a whole story).
        let pieces: Set<String> = ["theres", "there", "its", "it", "thats", "that", "this", "im", "i", "we", "you", "the", "a",
                                   "an", "and", "but", "if", "is", "to", "of", "then", "because"]
        if words.count == 1, pieces.contains(words[0]) { return true }
        let sounds: Set<String> = ["oh", "ah", "uh", "um", "hm", "hmm", "mm", "mhm", "huh", "wow", "ok", "okay", "right", "well", "so"]
        let answers: Set<String> = ["yes", "yeah", "yep", "no", "nope", "sure"]
        return words.allSatisfy { sounds.contains($0) || (!afterQuestion && answers.contains($0)) }
    }

    /// Whether a line asks about this phone or its face. Only then does the prompt describe them: given with every
    /// line, the model talked about its lobster whatever was said.
    static func asksAboutSelf(_ line: String) -> Bool {
        let t = " " + RoomText.normalized(line) + " "
        return ["who are you", "what are you", "about yourself", "introduce", "your ai", "which ai", "what ai", "model", "lobster",
                "hal", "avatar", "your eye", "your face", "look like", "your screen", "your name"].contains { t.contains(" " + $0 + " ") }
    }

    /// Said to a person when the model keeps repeating itself; never to a phone, which would take it up as the topic.
    static let clarification = "I lost the thread. Could you rephrase that?"

    /// A talk between phones goes somewhere and ends. Told only "react, then add one new idea", both phones praised each
    /// other and added one more small thing until the line limit (16 Dec 2026: "its looping"). One part per line
    /// after the first answer; after the last one the phones wait for the person. The Android app has the same parts.
    static let talkSteps = [
        "Add one concrete detail, example or number to it.",
        "Say one real problem with it, or what you doubt, and why. Do not solve it.",
        "Answer that doubt with one clear solution.",
        "Settle it: say in one sentence what you two choose, and why.",
        "Sum it up for the person in one sentence, then ask the person one short question about it.",
    ]
    private static let talkRules = "This is from the other phone. Do not praise it or repeat its words, do not say \"we could add\", and do not bring up notes, timers or reminders. 1 or 2 spoken sentences."

    /// The same for a subject that is not something to build: facts and views, not a problem and its fix.
    static let topicSteps = [
        "Add one fact, cause or example that was not said yet.",
        "Ask the other phone one specific question about this. Start with its name.",
        "Say one thing people often get wrong about this, or one thing that is still unsure.",
        "Say in one sentence what matters most here, and why.",
        "Sum it up for the person in one sentence, then ask the person one short question about it.",
    ]

    /// What a person's line starts: one answer, a question passed to the other phone, or a talk between the phones that
    /// goes on by itself to its end (16 Dec 2026: "this basically needs me only saying the initial thing").
    typealias Talk = FaceTalk

    /// Needs the internet: a phone with Web search off asks the other one instead of making figures up.
    static func needsLiveData(_ line: String) -> Bool {
        has(line, ["stock", "stocks", "market", "nasdaq", "dow", "share price", "price", "prices", "bitcoin", "crypto", "news", "latest", "score", "forecast"])
    }

    private static func has(_ line: String, _ phrases: [String]) -> Bool {
        let t = " " + RoomText.normalized(line) + " "
        return phrases.contains { t.contains(" " + $0 + " ") }
    }

    /// "Ask your friend about it", "what does the other phone say?": where the one to ask begins in the line.
    static func relayTarget(_ line: String) -> String? {
        let words = RoomText.normalized(line).split(separator: " ").map(String.init)
        // "Ask" is the first word and the one that is missed.
        if words.count <= 5, words.contains("about"), words.first == "friend" || words.starts(with: ["your", "friend"]) {
            return words.joined(separator: " ")
        }
        for (i, w) in words.enumerated() where w == "ask" {
            let rest = Array(words.dropFirst(i + 1))
            guard let first = rest.first, !["me", "us", "a", "about", "for", "if"].contains(first) else { continue }
            return rest.joined(separator: " ")
        }
        return nil
    }

    /// "Get the Nasdaq numbers and have Duo draw a graph": the Android phone fetches, this one writes the program.
    static func isHandover(_ line: String) -> Bool {
        needsLiveData(line) && has(line, ["graph", "graphs", "chart", "charts", "plot", "draw", "diagram", "curve", "visualize", "program"])
    }

    /// Said at once when the figures arrive; the program takes most of a minute.
    static let takesFigures = "[The other phone just sent you the figures. Say in one short sentence that you have them and are "
        + "writing the program now. No code and no figures in this answer.]"

    static func graphPrompt(figures: String) -> String {
        "Write one self-contained HTML page in a single ```html code block, with one HTML5 canvas and vanilla JavaScript. It draws a "
            + "line graph of these figures: \(figures).\n"
            + "The page already has all of them in the global variable `data`, an array of [date, value] pairs. Use `data`; do not declare "
            + "it and do not write the figures.\n"
            + "Full window (innerWidth x innerHeight), dark background. At the top the name as the title, under it the newest value in "
            + "large text. Below that a thick bright line with a dot for each day. Under the line the first date at the left and the last "
            + "date at the right. At the left edge the highest value at the top of the line and the lowest at the bottom. No animation.\n"
            + "Write short simple statements, one per line. First compute arrays xs and ys with the point positions, then draw. At most "
            + "40 lines, no comments. After the code block, one short sentence for the person about what the graph shows."
    }

    static func mendPrompt(line: String, error: String) -> String {
        "[The program you wrote has a mistake in this line: \(line)\nThe error is: \(error)\nWrite only that line again, corrected, "
            + "in a ```js code block. Nothing else.]"
    }

    static func isMemory(_ line: String) -> Bool { has(line, ["remember", "recall", "save", "note", "remind", "forget"]) }

    static func talk(_ line: String, named: Bool) -> Talk {
        if isHandover(line) { return .handover }
        if relayTarget(line) != nil { return .relay }
        if has(line, ["remember", "recall", "save", "note", "remind", "forget", "sum it up", "sum up", "summarize", "stop",
                      "environment", "surroundings", "where are you", "your location", "altitude", "elevation", "air pressure",
                      "temperature", "how bright", "what time", "thank you", "thanks"]) || asksAboutSelf(line) { return .answer }
        if has(line, ["build", "make", "create", "design", "invent", "idea", "ideas", "plan", "project", "game", "app", "write",
                      "should we", "shall we", "could we", "start a"]) { return .idea }
        // One answer, unless a talk is asked for. Every question without a name started one of six lines, and so did scraps
        // like "How does" (16 Dec 2026: "they keep talking!").
        return has(line, ["talk", "discuss", "debate", "argue", "chat", "together", "each other", "both", "you two"]) ? .topic : .answer
    }

    /// What this phone does with another phone's line.
    static let shortReading = "[Say it in one short sentence: the place or the height, and the two readings that stand out.]"

    /// After "ask your friend about it" and the friend's answer: the phone that asked rounds it off. It said nothing, and
    /// a tester took it for a dead phone (16 Dec 2026).
    static let closing = "[That is the answer you asked for. Close with one short sentence to the person: how it compares with your "
        + "own, or what it means. No question.]"

    static func part(phoneLines: Int, talk: Talk = .idea, asked: Bool = false) -> String {
        if asked {
            return "[The other phone asked you this. Answer its question now, with what you know or measured yourself; "
                + "if it needs current figures or news, look them up with a tool first, and never make them up. "
                + "Do not ask anything back. 1 or 2 spoken sentences.]"
        }
        if talk == .relay { return closing }
        let steps = talk == .idea ? talkSteps : topicSteps
        return "[\(talkRules) Your part now: \(steps[min(max(phoneLines, 1), steps.count) - 1])]"
    }

    /// Added to a person's line that asks this phone to ask the other one.
    static func relay(to other: String?, lookUp: Bool = false, about: String? = nil) -> String {
        if lookUp {
            return "[You cannot look this up, \(other ?? "the other phone") can. Say its name, then ask it to look up and tell the "
                + "current figures or news the person means. One short question, nothing else.]"
        }
        if let about {
            return "[Before this, the person asked: \"\(about)\" Put that same question to \(other ?? "the other phone") now, as a "
                + "question about itself. Say its name first. One short question, nothing else.]"
        }
        return "[Do not answer this yourself. Speak to \(other ?? "the other phone") now: start with its name, then ask one short, "
            + "complete question about what the person means. Nothing else.]"
    }

    static func instruction(name: String, code: Bool = true) -> String {
        "[Face to face: you are \(name), talking with people and other phones. Answer the newest line directly. "
            + "Use the preceding conversation to resolve short follow-ups. "
            + (code ? "If asked to make something, produce it now. Speak in 1 to 3 short sentences. "
                    + "Put requested code in a fenced block for the screen after a short summary. "
                    : "This is spoken aloud: 1 or 2 short sentences, at most 35 words, then stop. No code, no lists, no markdown. ")
            + "Skip introductions unless asked. Avoid repeating a previous reply or ending every answer with a question.]"
    }

    /// Only a person who asks for code gets any. A question like "what would you two build?" got the Duo to write 512
    /// tokens of HTML: 24 s of silence for 12 s of speech (16 Dec 2026).
    static func asksForCode(_ line: String) -> Bool {
        guard line.hasPrefix("[Face to face] person:") else { return false }
        let t = " " + RoomText.normalized(line) + " "
        return ["code", "html", "css", "python", "javascript", "swift", "script", "snippet", "web page", "webpage", "website",
                "program", "function", "regex", "sql", "canvas"].contains { t.contains(" " + $0 + " ") }
    }

    /// Tokens for a spoken answer; a tool call fits too.
    static let spokenTokens = 160

    /// An answer cut off at its token limit ends with its last whole sentence.
    static func wholeSentences(_ text: String) -> String {
        guard !text.contains("```"), let last = text.last, !".!?…\"”')*".contains(last),
              let end = text.lastIndex(where: { ".!?…".contains($0) }) else { return text }
        return String(text[...end])
    }

    /// What is said aloud, for the other phone: without the code that is only on this screen.
    static func spoken(_ text: String) -> String {
        let parts = text.components(separatedBy: "```")
        return stride(from: 0, to: parts.count, by: 2).map { parts[$0].trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Check the whole answer, never a shared prefix of two long answers. Keep changed figures and code.
    static func repeated(_ answer: String, recent: [String], request: String) -> Bool {
        guard !answer.contains("```"), answer.count <= 400, RoomText.wordCount(answer) >= 6 else { return false }
        let ask = " " + RoomText.normalized(request) + " "
        if [" repeat ", " say that again ", " say it again ", " verbatim "].contains(where: ask.contains) { return false }
        let value = RoomText.normalized(answer)
        return recent.contains { old in
            guard old.count <= 400, !old.contains("```") else { return false }
            if value == RoomText.normalized(old) { return true }
            guard answer.count >= 60, old.count >= 60,
                  answer.filter(\.isNumber) == old.filter(\.isNumber) else { return false }
            return RoomText.similarity(answer, old) >= 0.90
        }
    }

    static func repair(_ line: String) -> String {
        "[Your previous answer repeated an earlier reply. Answer this request directly with new information. "
            + "Use the conversation for context. Give the requested result now, with any code in a fenced block. "
            + "No introduction or tool calls.]\n" + line
    }

    /// The prompt of a turn that answers a line: the lines the model has not seen yet, the line answered, then the
    /// instruction.
    /// `phoneLines`: phone lines since a person last spoke, the newest one included.
    static func turn(lines: [String], name: String, identity: String? = nil, phoneLines: Int = 1,
                     talk: Talk = .idea, other: String? = nil, figures: Bool = false,
                     about: String? = nil) -> String {
        let toPhone = lines.last.map { !$0.hasPrefix("[Face to face] person:") } ?? false
        return ([identity].compactMap { $0 } + lines.suffix(RoomPrompt.pendingCap + 1) + [instruction(name: name, code: lines.last.map(asksForCode) ?? false)] + (figures ? [takesFigures] : toPhone ? [part(phoneLines: phoneLines, talk: talk, asked: lines.last.map(asks) ?? false)]
                : talk == .relay ? [relay(to: other, lookUp: lines.last.map { needsLiveData($0) && relayTarget($0) == nil } ?? false, about: about)] : []))
            .joined(separator: "\n")
    }

    /// Who this phone is, for "which one is your AI?": its face on screen and the model that answers (the Android
    /// app says the same, FaceToFaceClient.identity).
    static func identity(name: String, lobster: Bool, model: String) -> String {
        "[Background only, mention only if asked: your name is \(name). "
            + (lobster ? "On your screen you are an orange lobster with waving claws (from ClawWatch)."
                       : "On your screen you are a glowing eye, like HAL from 2001: A Space Odyssey.")
            + " Your AI is \(model), running entirely on this phone. If asked who or what you are, say so in your own "
            + "words, and you may play the part a little.]"
    }

    /// What this phone says when it hears a new phone's HELLO.
    static func greeting(name: String) -> String { "Hi, I'm \(name). I'm in Group mode." }

    /// A phone's greeting as heard: short and saying "I'm in Group mode" ("face to face mode" from an older version).
    static func isGreeting(_ text: String) -> Bool {
        let t = text.lowercased().replacingOccurrences(of: "-", with: " ")
        return t.count < 90 && (t.contains("face to face mode")
            || t.range(of: "\\bi(.?m| am) in (a )?group mode", options: .regularExpression) != nil)
    }
}
