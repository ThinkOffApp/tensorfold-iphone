import Foundation

/// What Voice Remote answers itself, without the board, and the words for the sound: volume, mute, play, the next song.
/// Whole sentences only, as for the other commands: one word more ("what time is it in Tokyo") and it is talk.
extension PendantHIDCore {
    /// A question the app answers aloud. The last two iOS does not let an app do behind another one, and the remote says so.
    /// The flashlight belongs to the camera, and "camera usage is prohibited while in the background" (AVCaptureSession.h).
    /// For the brightness Apple documents no change from the background (UIScreen.brightness).
    public enum Answer: String, Equatable, Sendable { case time, date, battery, flashlight, brightness, phone, clock, shortcut }

    public struct Battery: Equatable, Sendable {
        public let percent: Int?, plugged: Bool, full: Bool
        /// `level` as UIDevice gives it: 0 to 1, negative when iOS does not say.
        public init(level: Float, plugged: Bool, full: Bool) {
            percent = level < 0 ? nil : Int((level * 100).rounded())
            (self.plugged, self.full) = (plugged, full)
        }
    }

    // MARK: What is said

    /// One short English sentence, as the commands are English.
    public static func sentence(for answer: Answer, at now: Date = Date(), zone: TimeZone = .current, clock24: Bool, battery: Battery) -> String {
        func write(_ format: String) -> String {
            let f = DateFormatter()
            f.calendar = Calendar(identifier: .gregorian)
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = zone
            f.dateFormat = format
            return f.string(from: now)
        }
        switch answer {
        case .time: return "It’s \(write(clock24 ? "H:mm" : "h:mm a"))."
        case .date: return "It’s \(write("EEEE, MMMM d"))."
        case .battery:
            guard let percent = battery.percent else { return "The iPhone does not tell the battery level." }
            if battery.full || battery.plugged && percent == 100 { return "The battery is full." }
            return "The battery is at \(percent) percent\(battery.plugged ? " and charging" : "")."
        case .flashlight: return "I can’t switch the flashlight from here."
        case .brightness: return "I can’t change the brightness from here."
        case .phone: return "The iPhone does not let me change that."
        case .shortcut: return "First add the shortcut for that. It’s in the app, in Settings, Hardware, under Remote."
        case .clock: return "I can’t set timers or alarms from here. Say open Clock."
        }
    }

    // MARK: The questions

    private static let ask = "(?:tell me|give me|say|read me|check)"
    private static let level = "(?: level| percentage| percent| status| charge| life)"
    private static let lamp = "(?:the |my )?(?:flashlight|flash light|torch)"
    private static let light = "(?:the |my )?(?:screen |display )?brightness"

    private static let questions: [(Answer, String)] = [
        (.time, "(?:\(ask) |do you know )?what time (?:is it|it is)"),
        (.time, "what is (?:the |the current |the exact |current )time|\(ask) the (?:current )?time|(?:the )?current time"),
        (.date, "(?:\(ask) |do you know )?(?:what|which) (?:day|date|weekday|day of the week) (?:(?:is it|it is)(?: today)?|is today|today is)"),
        (.date, "what is (?:the |the current |current |today s |todays )date(?: today)?|what is the day(?: today)?|what is today"),
        (.date, "\(ask) (?:the |the current |today s |todays )date(?: today)?|(?:the )?current date|today s date|todays date"),
        (.battery, "what is (?:the |my )?(?:current )?(?:(?:i ?)?phone s )?battery\(level)?|(?:the |my )?battery\(level)"),
        (.battery, "how much (?:battery|charge|battery life|battery charge)(?: is| do i have| have i got)?(?: still)?(?: left| remaining)?"),
        (.battery, "how (?:full|charged) is (?:the|my) (?:battery|phone|iphone)|how is (?:the|my) battery"),
        (.battery, "\(ask) (?:the |my )?battery\(level)?|is (?:the|my) (?:battery|phone|iphone) charging"),
        (.flashlight, "(?:turn|switch|put) (?:on|off) \(lamp)|(?:turn|switch|put) \(lamp) (?:on|off)|\(lamp) (?:on|off)|open \(lamp)"),
        (.brightness, "\(light) (?:up|down)|(?:turn|put) \(light) (?:up|down)|(?:turn (?:up|down)|increase|raise|lower|decrease|reduce) \(light)"),
        (.brightness, "(?:max|maximum|full|highest|minimum|lowest) brightness|(?:set|change) \(light)(?: to (?:\\w+ ?){1,3})?"),
        (.brightness, "dim (?:the|my) (?:screen|display)|make (?:the|my) (?:screen|display) (?:brighter|darker|dimmer)"),
    ]

    static func question(_ said: [String]) -> Answer? {
        guard said.count > 1, said.count <= 10 else { return nil }
        let line = plain(said)
        return questions.first { whole($0.1, line) }?.0
    }

    /// "What's", "whats" and "what is" are the same, and so is "right now" at the end.
    private static func plain(_ said: [String]) -> String {
        var w = said
        if w.count > 2, w.last == "right" { w.removeLast() }   // the "now" behind it is gone already
        if w[0] == "whats" { w.replaceSubrange(0...0, with: ["what", "is"]) }
        if w.count > 1, ["what", "how"].contains(w[0]), w[1] == "s" { w[1] = "is" }
        return w.joined(separator: " ")
    }

    private static func whole(_ pattern: String, _ line: String) -> Bool {
        line.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil
    }

    // MARK: Sound

    private static let song = "(?:music|song|songs|track|playback|audio|podcast|video)"
    private static let loudness = "(?:the |my )?(?:phone |iphone )?volume"
    private static let quiet = "(?: (?:the |my )?(?:phone|iphone|audio|sound|volume|music))?"
    private static let bit = "(?: a (?:little|bit|little bit))?"

    /// The board has one key to mute and unmute, and one to play and pause.
    private static let mediaWords: [(String, String)] = [
        ("volup", "(?:\(loudness) up|(?:turn|put) (?:\(loudness)|the sound) up|turn up (?:\(loudness)|the sound)|(?:increase|raise) \(loudness))\(bit)|louder"),
        ("voldown", "(?:\(loudness) down|(?:turn|put) (?:\(loudness)|the sound) down|turn down (?:\(loudness)|the sound)|(?:decrease|reduce|lower) \(loudness))\(bit)|quieter"),
        ("mute", "(?:mute|unmute|un mute)\(quiet)"),
        ("play", "play|pause|play pause|play (?:the |some |my )?(?:music|song)|resume (?:the |my )?\(song)|continue the music|(?:pause|unpause) (?:the |this |my )?\(song)|stop (?:the )?(?:music|song|playback)"),
        ("next", "(?:(?:play|go to|skip to) )?(?:the )?next (?:song|track)|skip (?:this |the )?(?:song|track)"),
        ("prev", "(?:(?:play|go to|go back to) )?(?:the )?previous (?:song|track)|(?:play|go back to) the last (?:song|track)|go back (?:a|one) (?:song|track)"),
    ]

    static func media(_ said: [String]) -> AgentToolsCore.Call? {
        guard !said.isEmpty, said.count <= 8 else { return nil }
        let line = plain(said)
        return mediaWords.first { whole($0.1, line) }.map { AgentToolsCore.Call(name: toolName, args: ["action": "media", "text": $0.0]) }
    }

    /// A command for the sound, also under the names the model has for the keys.
    static func isMedia(_ call: AgentToolsCore.Call) -> Bool {
        if case .success(let cmd) = wireCommand(for: call) { return cmd.wire.hasPrefix("media ") }
        return false
    }

    static func mediaCommand(_ word: String) -> Command? {
        let done = ["volup": "Turned the volume up", "voldown": "Turned the volume down", "mute": "Muted or unmuted", "play": "Played or paused",
                    "next": "Next song", "prev": "Previous song"]
        return done[word].map { Command(wire: "media \(word)", summary: $0) }
    }

    public static let needsNewerBoard = "The board needs its newer software for the volume and for music."

    /// What went wrong with `wire`, for the user. Boards before 0.2.19 answer "media" with "unknown command"; no answer is only a lost one.
    /// A board that is not connected or not paired is told as that.
    public static func problem(_ wire: String, _ said: String) -> String {
        let old = ["unknown", "usage:"].contains(where: said.contains)
        return wire.hasPrefix("media ") && old ? needsNewerBoard : said
    }
}
