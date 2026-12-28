import Foundation

/// How Voice Remote listens: when a command is finished, and which app was meant when the name was heard a little wrong.
/// (a tester's iPhone, 27 Dec 2026: "Type hello" was cut after "type", "Open notifications" after "open".)
public enum RemoteHearing {
    /// Silence after the last new word that ends a command.
    public static let pause = 0.8
    /// The same, when what was heard so far cannot be the whole command.
    public static let longPause = 2.0

    public static func pause(after heard: String) -> Double { RemoteTap.pause(after: heard) ?? (isUnfinished(heard) ? longPause : pause) }

    static func isUnfinished(_ heard: String) -> Bool {
        let words = PendantHIDCore.withoutLead(heard).lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard let first = words.first, let last = words.last else { return !heard.isEmpty }   // "Could you …"
        guard words.count <= 6 else { return false }
        if starts.contains(words.joined(separator: " ")) { return true }
        // "Open Chrome and …", "scroll to the …", "delete the last …"
        return verbs.contains(first) && goesOn.contains(last)
    }

    private static let starts: Set<String> = [
        "type", "open", "open up", "launch", "search", "google", "scroll", "swipe", "flick", "go", "press", "hit", "move", "move cursor",
        "move pointer", "cursor", "pointer", "show", "volume", "turn", "turn volume", "turn up", "turn down", "turn off", "switch", "stop", "app",
        "open app", "show app", "control", "open control", "show control", "quick", "open quick", "show quick", "recent", "open recent", "show recent",
        "open google", "open microsoft", "scroll all the way", "close this", "delete", "delete last", "clear", "close", "reopen", "double", "long",
        "new", "next", "previous", "select", "play", "skip this", "battery", "check", "turn the volume", "volume the", "what time is", "play the next", "play the previous", "play next", "what", "what is", "what s", "what time", "what day", "what date", "what is today", "what s today", "what is today s", "what s today s",
        "how much", "how much battery", "tell me", "turn on", "increase", "lower", "skip", "look", "look up", "hide", "page", "address", "bring", "bring up", "pull", "pull down",
    ]
    private static let verbs: Set<String> = [
        "open", "launch", "search", "google", "go", "switch", "show", "scroll", "swipe", "move", "press", "hit", "click", "tap", "type", "turn",
        "close", "reopen", "reload", "refresh", "delete", "clear", "erase", "copy", "paste", "hide", "bring", "pull", "look", "what",
        "tell", "check", "increase", "lower", "raise", "decrease", "reduce", "skip", "play", "pause", "mute", "resume",
    ]
    private static let goesOn: Set<String> = ["and", "for", "the", "my", "to", "then", "a", "on", "in", "from", "of", "new", "next", "previous", "last"]

    // MARK: Names of apps

    /// Apps by their names. Only these are opened after "go to" or "show", and a name heard a little wrong becomes one of them.
    private static let apps: [String: String] = {
        let names = ["Chrome", "Google Chrome", "Safari", "Firefox", "Brave", "Edge", "Microsoft Edge", "DuckDuckGo", "Opera", "Settings", "Calendar",
                     "Messages", "WhatsApp", "Instagram", "Facebook", "Messenger", "YouTube", "Spotify", "Notes", "Photos", "Gmail", "Slack", "Telegram",
                     "Signal", "Camera", "Reminders", "Contacts", "Weather", "Podcasts", "Shortcuts", "Calculator", "Discord", "LinkedIn", "Maps",
                     "Google Maps", "Mail", "Music", "Apple Music", "Clock", "Files", "News", "Books", "Health", "Wallet", "Phone", "FaceTime", "Translate",
                     "Freeform", "Notion", "Motion", "Teams", "Microsoft Teams", "Zoom", "Reddit", "Netflix", "GitHub", "Uber", "Outlook", "App Store",
                     "Find My", "ChatGPT", "Claude", "Gemini", "TikTok", "Snapchat", "Threads", "Google", "Google Home", "DoorDash", "Voice Memos", "LocalFrontier"]
        var out = Dictionary(uniqueKeysWithValues: names.map { (letters($0), $0) })
        // Said in another way, or heard so wrong that no rule finds it.
        for (said, name) in ["crom": "Chrome", "email": "Mail", "note": "Notes", "insta": "Instagram", "whatsup": "WhatsApp", "findmyiphone": "Find My", "spottyfy": "Spotify", "spotifi": "Spotify",
                             "browser": "Safari", "gallery": "Photos", "pictures": "Photos", "chromebrowser": "Chrome", "safaribrowser": "Safari", "bravebrowser": "Brave"] { out[said] = name }
        return out
    }()

    private static func letters(_ name: String) -> String { String(name.lowercased().filter { $0.isLetter || $0.isNumber }) }

    /// The app of exactly this name; spaces and capitals do not count ("you tube", "chat GPT").
    static func known(_ name: String) -> String? { apps[letters(name)] }

    /// The known app when `name` is nearly its name, else `name` as it was heard. Short names have to be right.
    public static func app(_ name: String) -> String {
        if let known = known(name) { return known }
        let said = letters(name)
        guard said.count >= 5 else { return name }
        let near = apps.filter { $0.key.count >= 6 }.map { ($0.value, distance(said, $0.key), $0.key.count) }.filter { $0.1 <= ($0.2 >= 8 ? 2 : 1) }
        guard let best = near.min(by: { $0.1 < $1.1 }), Set(near.filter { $0.1 == best.1 }.map(\.0)).count == 1 else { return name }
        return best.0
    }

    // MARK: What deserves an answer

    /// Whether something that was not understood was clearly meant for the remote, so that the user hears the short sound for
    /// "no". Talk in the room must not make the phone beep.
    public static func isAttempt(_ heard: String) -> Bool {
        let words = PendantHIDCore.commandWords(heard)
        guard let first = words.first, words.count <= 6 else { return false }
        // "Open Chrome and scroll down" is two commands at once. "Open the door" is nothing to the remote.
        if ["open", "launch"].contains(first) { return words.dropFirst().contains { known($0) != nil } }
        guard words.count <= 4 else { return false }
        return ["scroll", "scrolling", "swipe", "cursor", "pointer"].contains(first) || words == ["type"] || words == ["type", "in"] || words.starts(with: ["click", "on"])
            || first == "press" && words.last == "key" || words.contains("switcher") || words.starts(with: ["voice", "remote"])
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for i in 1...max(a.count, 1) where i <= a.count {
            var before = row[0]
            row[0] = i
            for j in 1...max(b.count, 1) where j <= b.count {
                let here = min(row[j] + 1, row[j - 1] + 1, before + (a[i - 1] == b[j - 1] ? 0 : 1))
                before = row[j]
                row[j] = here
            }
        }
        return row[b.count]
    }
}
