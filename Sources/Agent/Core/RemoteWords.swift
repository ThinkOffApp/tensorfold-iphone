import Foundation

/// The many ways to say one command to Voice Remote. A few rules instead of lists of sentences: polite words are taken
/// off, repeated words count once, and then every word that is left has to belong to the command. One word that does
/// not ("scroll down and you'll see it", "delete that email") makes it talk, and talk does nothing.
extension PendantHIDCore {
    // MARK: The same for every command

    private static let leadPattern = "^(?:(?:please|hey|ok|okay|now|so|well|um+|uh+|uhm|(?:can|could|would|will)\\s+you)(?:[\\s,.!:;]+|$))+"

    /// "OK, could you please open Chrome" is "open Chrome". A bare "you" stays: "you go home" is said to somebody.
    static func withoutLead(_ raw: String) -> String {
        let said = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let order = said.replacingOccurrences(of: leadPattern, with: "", options: [.regularExpression, .caseInsensitive])
        // The question mark of "can you type hello?" belongs to "can you".
        let asked = order.hasSuffix("?") && said.dropLast(order.count).lowercased().contains("you")
        return asked ? String(order.dropLast()) : order
    }

    /// Polite words at the end are taken off, and what was said twice out of impatience counts once.
    private static func essence(_ said: [String]) -> [String] {
        var w = said.filter { $0.lowercased() != "please" }
        while w.count > 1 {
            let end = w.suffix(2).joined(separator: " ").lowercased()
            if w.count > 2, ["for me", "thank you"].contains(end) { w.removeLast(2); continue }
            let last = w[w.count - 1].lowercased()
            // "Tap OK" is the button with that name.
            if ["ok", "okay"].contains(last), ["tap", "click", "press", "hit", "select", "choose", "the", "on"].contains(w[w.count - 2].lowercased()) { break }
            guard ["now", "thanks", "again", "ok", "okay"].contains(last) || last == "pendant" && w[0].lowercased() != "reset" else { break }
            w.removeLast()
        }
        var once: [String] = []
        for word in w where word.lowercased() != once.last?.lowercased() || word.lowercased() == "duck" { once.append(word) }   // Duck Duck Go
        let half = once.count / 2
        if half > 0, once.count % 2 == 0, once[..<half].map({ $0.lowercased() }) == once[half...].map({ $0.lowercased() }) { once.removeLast(half) }
        return once
    }

    /// The words of a command without a text of its own. "Go-home" and "Scroll. Down." are as good as with a space.
    static func commandWords(_ raw: String) -> [String] {
        essence(withoutLead(raw).lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    private static let bareWords: Set<String> = [
        "enter", "escape", "cancel", "dismiss", "backspace", "back space", "next field", "previous field", "next page", "previous page", "next photo", "previous photo",
        "next picture", "previous picture", "another app", "next app", "last app", "previous app", "apps", "play", "pause", "louder", "quieter",
    ]
    static func isBare(_ words: [String]) -> Bool { bareWords.contains(words.filter { $0 != "the" }.joined(separator: " ")) }

    /// "Will you go back?" is asked of a person; "can you please go back" is not.
    static func isAskedOfSomebody(_ raw: String) -> Bool {
        parts("(\\b(?:can|could|would|will)\\s+you\\s+(?!please\\b))", raw) != nil && parts("(\\bplease\\b)", raw) == nil
    }

    // MARK: Scroll, swipe, move the pointer

    private static let motionVerbs = [
        "scroll": "scroll", "scrolling": "scroll", "scrolled": "scroll", "scrawl": "scroll", "crawl": "scroll", "page": "page",
        "swipe": "swipe", "swiped": "swipe", "swiping": "swipe", "swype": "swipe", "sweep": "swipe", "flick": "swipe",
        "move": "move", "cursor": "move", "pointer": "move", "mouse": "move",
    ]
    private static let directions = ["up": "up", "upward": "up", "upwards": "up", "down": "down", "downward": "down", "downwards": "down",
                                     "left": "left", "right": "right"]
    /// How the recognizer writes "down", "up" and "right" after these two words.
    private static let misheard = ["scroll": ["town": "down", "dawn": "down", "done": "down", "op": "up", "app": "up"],
                                   "swipe": ["write": "right", "ride": "right"]]
    private static let motionFillers: Set<String> = ["the", "a", "an", "it", "this", "page", "pages", "screen", "screens", "bit", "little", "back", "to", "on",
                                                     "here", "there", "very", "slowly", "time", "times", "of", "way", "all"]
    private static let numbers = ["once": 1, "one": 1, "twice": 2, "two": 2, "2": 2, "three": 3, "3": 3, "four": 4, "4": 4]

    /// "Scroll the page down a little bit", "swipe to the left", "move the mouse up", "scroll down three pages".
    static func motion(_ said: [String]) -> AgentToolsCore.Call? {
        var w = said
        if w.count == 1, let way = ["scrolldown": "down", "scrollup": "up"][w[0]] { w = ["scroll", way] }
        if w.count > 1, ["keep", "continue"].contains(w[0]), w[1] == "scrolling" { w.removeFirst() }
        switch w.joined(separator: " ") {
        case "next page": w = ["page", "down"]
        case "previous page": w = ["page", "up"]
        case "move the page down", "move page down": w = ["scroll", "down"]
        case "move the page up", "move page up": w = ["scroll", "up"]
        case "next photo", "next picture": w = ["swipe", "left"]
        case "previous photo", "previous picture": w = ["swipe", "right"]
        case "go to the top", "back to top", "back to the top": w = ["scroll", "to", "top"]
        case "go to the bottom": w = ["scroll", "to", "bottom"]
        default: break
        }
        guard let first = w.first, let verb = motionVerbs[first] else { return nil }
        var way: String?, end = false, strokes = 1
        for word in w.dropFirst() {
            if let d = directions[word] ?? misheard[verb]?[word] {
                guard way == nil || way == d || end else { return nil }
                way = d
            } else if verb == "scroll", ["top", "start", "beginning"].contains(word) {
                (way, end) = ("up", true)
            } else if verb == "scroll", ["bottom", "end"].contains(word) {
                (way, end) = ("down", true)
            } else if ["more", "further", "lot"].contains(word) {
                strokes = max(strokes, 2)
            } else if let n = numbers[word], verb != "page" {
                strokes = n
            } else if !motionFillers.contains(word), !(verb == "move" && motionVerbs[word] == "move") {
                return nil
            }
        }
        if verb == "scroll", way != nil, w.contains("all"), w.contains("way") { end = true }
        if verb == "scroll" { way = way ?? "down" }
        guard let way else { return nil }
        func call(_ action: String, _ dx: Int, _ dy: Int) -> AgentToolsCore.Call {
            AgentToolsCore.Call(name: toolName, args: ["action": action, "dx": "\(dx)", "dy": "\(dy)"])
        }
        let sideways = way == "left" || way == "right", sign = way == "up" || way == "right" ? 1 : -1
        switch verb {
        case "move": return sideways ? call("move", 120 * sign, 0) : call("move", 0, -120 * sign)
        case "swipe" where strokes == 1: return sideways ? call("flick", 300 * sign, 0) : call("flick", 0, -300 * sign)
        // More than one swipe is that many strokes, and those are scrolls: up is further down the page, left is to the right.
        case "swipe": return sideways ? call("scroll", -5 * sign * strokes, 0) : call("scroll", 0, -5 * sign * strokes)
        default:
            let steps = (end ? 20 : 5 * strokes) * sign
            return sideways ? call("scroll", steps, 0) : call("scroll", 0, steps)
        }
    }

    // MARK: Click, keys, Home Screen

    private static let keyNames = [
        "enter": "enter", "return": "enter", "and enter": "enter", "center": "enter", "inter": "enter", "escape": "esc", "esc": "esc",
        "space": "space", "spacebar": "space", "space bar": "space", "tab": "tab", "backspace": "backspace", "back space": "backspace", "delete": "backspace",
        "up": "up", "down": "down", "left": "left", "right": "right",
        "up arrow": "up", "down arrow": "down", "left arrow": "left", "right arrow": "right",
        "arrow up": "up", "arrow down": "down", "arrow left": "left", "arrow right": "right",
    ]

    /// "Press the enter key", "click on it", "double click", "go back to the home screen".
    static func press(_ said: [String]) -> AgentToolsCore.Call? {
        func call(_ action: String, _ text: String? = nil) -> AgentToolsCore.Call {
            AgentToolsCore.Call(name: toolName, args: text.map { ["action": action, "text": $0] } ?? ["action": action])
        }
        let w = said.filter { $0 != "the" }, line = w.joined(separator: " ")
        if let first = w.first, ["press", "hit"].contains(first), w.count > 1 {
            let named = w.dropFirst().filter { $0 != "key" && $0 != "button" }.joined(separator: " ")
            if let key = keyNames[named] { return call("key", key) }
        }
        switch line {
        case "enter": return call("key", "enter")
        case "escape", "cancel", "dismiss": return call("key", "esc")
        case "backspace", "back space": return call("key", "backspace")
        case "next field", "go to next field": return call("key", "tab")
        case "previous field", "go to previous field", "go back to previous field": return call("key", "shift+tab")
        case "show keyboard", "hide keyboard", "open keyboard", "close keyboard": return call("key", "eject")   // iOS has one key for both
        case "press and hold", "tap and hold", "click and hold": return call("long_press")
        case "go home", "gohome", "go back home", "home button", "press home", "press home button", "minimize",
             "swipe up from bottom", "close app", "close this app", "exit app", "leave app": return call("key", "cmd+h")
        case "close notifications", "hide notifications", "close control center", "hide control center": return call("show", "close")
        default: break
        }
        // "Go back to my home screen", "homescreen", "show the home screen".
        if (line.hasSuffix("home screen") || line.hasSuffix("homescreen")),
           w.dropLast().allSatisfy({ ["go", "back", "to", "my", "show", "me", "open", "return", "home"].contains($0) }) { return call("key", "cmd+h") }
        // "Close Chrome". iOS keeps the app; it only goes away.
        if w.count > 1, w[0] == "close", said.count == w.count, RemoteHearing.known(w.dropFirst().joined(separator: " ")) != nil { return call("key", "cmd+h") }

        var clicks = w
        let kind = ["double", "long", "left", "mouse"].contains(clicks.first ?? "") && clicks.count > 1 ? clicks.removeFirst() : ""
        guard let verb = clicks.first, ["click", "clicked", "clique", "tap"].contains(verb) || kind == "long" && verb == "press" else { return nil }
        clicks.removeFirst()
        let twice = clicks.contains("twice")
        guard clicks.allSatisfy({ ["on", "it", "that", "this", "here", "there", "once", "button", "twice"].contains($0) }) else { return nil }
        if kind == "long" { return call("long_press") }
        return call(kind == "double" || twice ? "double_click" : "click")
    }

    // MARK: What depends on the app in front

    /// What to take back of the text the remote typed.
    public enum Erase: Equatable, Sendable { case that, word, all }

    static func isStop(_ words: [String]) -> Bool {
        let line = words.filter { $0 != "the" }.joined(separator: " ")
        return ["stop listening", "stop listening to me", "stop listing", "stop listen", "stop voice remote", "stop remote", "stop voice control", "quit voice remote",
                "voice remote off", "voice remote stop", "turn off voice remote", "turn voice remote off", "turn off remote", "turn remote off",
                "turn off microphone", "turn microphone off", "microphone off", "pause listening", "cancel listening", "end listening", "quit listening",
                "turn off mic", "turn mic off", "mic off", "pause remote", "pause voice remote", "cancel voice remote"].contains(line)
    }

    /// Going back, the browser's own commands, editing. Whole sentences only: most of these words are common in talk.
    static func pageOrder(_ words: [String]) -> RemoteOrder? {
        func key(_ combo: String) -> RemoteOrder { .tool(AgentToolsCore.Call(name: toolName, args: ["action": "key", "text": combo])) }
        switch words.filter({ $0 != "the" }).joined(separator: " ") {
        case "go back", "go back a page", "go back one page", "go one page back", "go to previous page", "go back to previous page",
             "back button", "press back", "press back button", "navigate back", "go beck", "go bag": return .back
        case "go forward", "go forward a page", "go forward one page", "go one page forward", "go to next page": return .page("cmd+]")
        case "reload", "refresh", "reload page", "refresh page", "reload this page", "refresh this page": return .page("cmd+r")
        case "new tab", "open new tab", "open a new tab", "open another tab": return .page("cmd+t")
        case "close tab", "close this tab": return .page("cmd+w")
        case "reopen tab", "reopen closed tab", "reopen last tab", "open closed tab", "open last tab": return .page("cmd+shift+t")
        case "next tab", "go to next tab", "switch to next tab": return .page("ctrl+tab")
        case "previous tab", "go to previous tab", "switch to previous tab": return .page("ctrl+shift+tab")
        case "address bar", "go to address bar", "click on address bar", "tap on address bar", "open address bar": return .page("cmd+l")
        case "delete that", "scratch that", "erase that": return .erase(.that)
        case "delete word", "delete last word", "delete that word", "erase last word": return .erase(.word)
        case "clear text", "clear field", "clear text field", "erase text", "delete text", "delete all text": return .erase(.all)
        case "select all", "select everything", "select all text": return key("cmd+a")
        case "copy", "copy this", "copy text": return key("cmd+c")   // not "copy that": people say it for yes
        case "cut this", "cut text": return .inText(AgentToolsCore.Call(name: toolName, args: ["action": "key", "text": "cmd+x"]))
        case "paste", "paste it", "paste here", "paste text": return key("cmd+v")
        case "undo", "undo that": return key("cmd+z")
        case "redo", "redo that": return key("cmd+shift+z")
        default: return nil
        }
    }

    // MARK: "Type …"

    /// What to type, or nil. "Type. Hello." and "Type: hello" come from the pause behind the first word.
    static func typeOrder(_ said: String) -> RemoteOrder? {
        guard let m = parts("^type(?:[.,:]\\s*|\\s+)(.*)$", said) else { return nil }
        func call(_ action: String, _ text: String) -> AgentToolsCore.Call { AgentToolsCore.Call(name: toolName, args: ["action": action, "text": text]) }
        var text = m[0].trimmingCharacters(in: .whitespacesAndNewlines), enter = false
        guard !isTypeTalk(text) else { return nil }
        // "And", "then" or a sign has to come before it: "I told him to hit enter" and "don't press enter" are text.
        if let cut = parts("^(.+?)(?:(?:(?:[,.!?]\\s*|\\s+)(?:(?:and|then)\\s+)+|[,.!?]\\s+)(?:press|hit)\\s+(?:the\\s+)?(?:enter|return)(?:\\s+key)?|,\\s*enter)[.]?$", text),
           parts("((?:n['’]t|\\b(?:not|never|to|will|would|should|can|could|must))[,.!?]?)$", cut[0]) == nil {
            // The sign before "press enter" is the recognizer's, but for a question's.
            text = cut[0] + (said.contains(cut[0] + "?") ? "?" : "")
            enter = true
        }
        // "Type in hello", "type the word hello". More words than that, or "in five minutes", are the text itself.
        if let rest = parts("^(?:in[:,]\\s+(.+)|in\\s+(?!(?:\\d+|\(inPhrases))\\b)(\\S+(?:\\s+\\S+)?)|the\\s+word\\s+(\\S+))$", text) { text = rest.joined() }
        text = withoutFullStop(text)
        if let quoted = parts("^[\"“”„]([^\"“”„]+?)[.]?[\"“”]$", text) { text = quoted[0] }
        let plain = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if plain == "in" { return nil }   // the rest never came
        if !enter, let key = ["enter": "enter", "space": "space"][plain] { return .tool(call("key", key)) }
        text = ["comma": ",", "question mark": "?", "exclamation mark": "!", "full stop": ".", "at sign": "@"][plain] ?? text
        guard !text.isEmpty else { return nil }
        return enter ? .typeAndEnter(text) : .tool(call("type", text))
    }

    /// What "in" makes a phrase with: "in five minutes", "in front of", "in case".
    private static let inPhrases = "the|a|an|my|your|our|his|her|its|their|this|that|these|those|which|what|here|there|front|case|time|order|fact|general|total|short|love|bed|"
        + "town|stock|addition|between|other|all|both|some|many|most|no|any|every|each|half|and|or|one|two|three|four|five|six|seven|eight|nine|ten|twenty|thirty"

    /// "Type two diabetes", "type of thing", "type A people", "type it up for me", "type your password". Only these: everything
    /// else that begins with "type" is typed.
    static func isTypeTalk(_ text: String) -> Bool {
        parts("^((?:A|B|AB|C|O)\\s+(?:people|person|personality|personalities|positive|negative|blood|cables?|chargers?|ports?|plugs?|connectors?|adapters?|or\\s+lightning)\\b.*"
              + "|of\\s+(?:things?|person|people|guy|stuff)\\b.*|(?:one|two|1|2|i|ii)\\s+diabet(?:es|ic|ics)\\b.*|(?:faster|slower)(?:\\s+please)?[.!]?|safety\\s+matters\\b.*"
              + "|(?:it|that|this)\\s+(?:up|down|out)\\b.*|your\\s+(?:password|passcode|pin|code|name|email|address|answer)(?:[.!?]?$|\\s+(?:here|again|now|and|in|into|first|below|please)\\b.*))$", text) != nil
    }

    /// Signs the board has no key for, in letters: half a price would be a wrong one.
    private static let written = ["€": "EUR", "£": "GBP", "¥": "JPY", "₹": "INR", "₽": "RUB", "₩": "KRW", "¢": "cents"]

    /// What the board can type, or nil: its keyboard has plain letters only and stops at the first other one, with half of
    /// the text typed. "Hyvää päivää" becomes "Hyvaa paivaa", "20 €" becomes "20 EUR"; other letters, currencies and signs of
    /// arithmetic are refused. A search engine finds "Koln" and "cafe" as well.
    public static func typable(_ text: String) -> String? {
        var said = text
        func write(_ pattern: String, _ words: String) { said = said.replacingOccurrences(of: pattern, with: words, options: .regularExpression) }
        for (sign, word) in written where said.contains(sign) {
            write("(?<=[\\p{L}\\d])\\s*\(sign)", " " + word)
            write("\(sign)\\s*(?=[\\p{L}\\d])", word + " ")
            write(sign, word)
        }
        write("\\s*°\\s*(?=[CF]\\b)", " ")
        write("\\s*°", " degrees")
        write("(?<=°| degrees)(?=[\\p{L}\\d])", " ")
        write("×", "x")
        write("−", "-")
        guard !said.contains("≠"),   // its stroke would go like an accent and leave "="
              let plain = said.applyingTransform(StringTransform("Latin-ASCII"), reverse: false)?
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX")),
              !plain.unicodeScalars.contains(where: { s in
                  !s.isASCII && (CharacterSet.alphanumerics.contains(s) || [.currencySymbol, .mathSymbol].contains(s.properties.generalCategory) || "§‰".unicodeScalars.contains(s))
              }) else { return nil }
        // Signs without a meaning of their own (an emoji) are left out.
        let kept = String(String.UnicodeScalarView(plain.unicodeScalars.map { $0.isASCII && $0.value >= 32 && $0.value < 127 ? $0 : " " }))
            .split(separator: " ").joined(separator: " ")
        return kept.isEmpty ? nil : kept
    }

    // MARK: "Open …"

    /// Words that no app is opened for unless its whole name is known: what people open in a room, and what goes on with a
    /// sentence ("open until late", "open source").
    private static let notAnApp: Set<String> = [
        "it", "that", "this", "the", "a", "an", "your", "his", "her", "our", "their", "me", "us", "him", "them", "one", "app", "apps",
        "message", "link", "file", "document", "chat", "pdf", "mail", "email", "picture", "tab", "page", "keyboard",
        "up", "wide", "now", "again", "to", "until", "till", "from", "tomorrow", "tonight", "today", "later", "and", "or", "for", "with", "on", "in", "at", "is", "was",
        "are", "when", "if", "not", "no", "new", "next", "last", "previous", "another", "other", "first",
        "door", "doors", "window", "windows", "mouth", "eyes", "letter", "bar", "house", "source", "ai", "minded", "question", "questions", "relationship",
        "fire", "heart", "hours", "day", "air", "access", "space", "season", "mic", "sesame", "mind", "wound", "end", "presents",
    ]

    /// Apps whose names are also things and places: "go to the phone", "switch to the music", "start the camera".
    private static let things: Set<String> = ["Phone", "Mail", "Music", "News", "Camera", "Clock", "Books", "Health", "Wallet", "Signal", "Edge", "Opera", "Uber", "Zoom",
                                              "Teams", "Threads", "Motion", "Translate"]
    /// What "show me the …" opens; "show me the messages" is said to a person.
    private static let shown: Set<String> = ["Weather", "Settings", "Calendar", "Calculator", "Reminders", "Safari"]

    /// "thinkoff.io", "x.com". Not "report.docx", "St.Pauli" or "e.g".
    private static let address = "^((?:[a-z0-9-]+\\.)*(?:[a-z0-9-]{2,}|x)\\.(?:[a-z]{2}|com|org|net|info|biz|app|dev|edu|gov|int|xyz|shop|store|blog|news|online|site|tech|cloud|"
        + "live|world|games|berlin|hamburg|page|wiki|club|today|media|studio|social|chat|design|europa|museum|travel)(?:/\\S*)?)$"

    /// "Open Chrome", "Go back to Settings", "Open the Tesla app". A name that is not known is looked for only after "open" and
    /// without "the" ("open the fridge"), after "launch" when it is one word with a capital, or when the word "app" was said;
    /// the other verbs need a known name ("go to bed").
    static func openOrder(_ raw: String) -> RemoteOrder? {
        let trim = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        var said = essence(withoutLead(raw).split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: trim) }.filter { !$0.isEmpty })
        var cut = false   // "Open Chrome and …": the rest never came
        while said.count > 2, let last = said.last?.lowercased(), ["and", "then", "to"].contains(last) { said.removeLast(); cut = true }
        guard let m = parts("^(let'?’?s open|i want to open|open up|opens?|launch|start|run|switch (?:over |back )?to|go (?:back )?to|show(?: me)?|bring up) (.+)$",
                            said.joined(separator: " ")) else { return nil }
        let verb = m[0].lowercased(), open = verb.contains("open"), strong = open || verb == "launch"
        var name = m[1].split(separator: " ").map(String.init), article = false, app = false
        func known() -> RemoteOrder? {
            guard let k = RemoteHearing.known(name.joined()) else { return nil }
            return strong || !article || app || (verb.hasPrefix("show") ? shown.contains(k) : !things.contains(k)) ? .open(k) : nil
        }
        if name.count == 1, !cut, open || verb.hasPrefix("go"),
           parts(address, name[0]) != nil { return .search(name[0], in: nil) }   // "go to thinkoff.io"
        if let k = known() { return k }
        while name.count > 1, ["the", "my"].contains(name[0].lowercased()) { name.removeFirst(); article = true }
        if let k = known() { return k }   // before "app" goes: "the App Store"
        if name.count > 1, name[0].lowercased() == "app" { name.removeFirst(); app = true }
        if name.count > 1, ["app", "application"].contains(name[name.count - 1].lowercased()) { name.removeLast(); app = true }
        if let k = known() { return k }
        let words = name.map { $0.lowercased() }
        guard strong || !article || app, !words.contains(where: notAnApp.contains) else { return nil }
        if name.count <= 3 {
            let near = RemoteHearing.app(name.joined(separator: " "))
            if RemoteHearing.known(near) != nil { return .open(near) }
        }
        guard !cut, app || (open && !article) || (verb == "launch" && !article && name.count == 1 && name[0].first?.isUppercase == true), name.count <= 2, name.joined(separator: " ").count <= 24,
              !words.contains(where: { $0.allSatisfy(\.isNumber) }),                                    // "open 24 hours"
              name.count == 1 || app || parts("^(\\S+['’]s)\\s", name.joined(separator: " ")) == nil     // "open mom's present"
        else { return nil }
        return .open(name.joined(separator: " "))
    }

    // MARK: "Search …"

    /// "Look up" is also said to people.
    private static let notLookedUp = "the|a|an|there|here|at|from|to|in|on|and|when|it|that|now|into|over|again|please|everyone|everybody|guys|folks|"
        + "(?:kids|children|boys?|girls?|people|mate|honey|dear|darling|baby|buddy|dude|bro|mom|mum|dad)(?=[,.!?]|$)|higher|high|straight|ahead|above|below|behind|if|because|since|while|as|before|after|until|so|but|or|for|with|of|by|"
        + "i|i['’]m|you|he|she|we|they|him|her|me|them|us|quickly|quick|slowly|more|once|sometimes|always|never|not|often|just|right|toward|towards|through|out|down|instead|tonight|later"

    /// The same request in the words searchOrder knows, or nil for talk.
    static func searchText(_ raw: String) -> String? {
        var said = withoutLead(raw)
        if let m = parts("^(.+?)(?:,?\\s+(?:thanks|thank you)|(?<=\\w)\\s+on\\s+google)[.!]?$", said) { said = m[0] }
        func inBrowser(_ name: String, _ what: String) -> String? {
            let app = RemoteHearing.app(name)
            if app.lowercased() == "google" { return "search for " + what }
            return browser(app) == nil ? nil : "open \(app) and search for \(what)"
        }
        let verbs = "(?:search|such|research|look up|find|google)"
        if let m = parts("^(?:open(?: up)?|launch|switch to|go to)\\s+(?:the\\s+|my\\s+)?(\\S+(?:\\s\\S+){0,2}?)(?:\\s+(?:app|browser))?[,.]?\\s+(?:(?:and|then|to)\\s+)+\(verbs)\\b(?:\\s+for\\b)?[:,.]?\\s+(.+)$", said),
           let line = inBrowser(m[0], m[1]) { return line }
        if let m = parts("^(?:open|go to)\\s+(\\S+(?:\\s\\S+)?)\\s+and\\s+(?:go to|open)\\s+(\\S+\\.[a-z]{2,})[.]?$", said), let line = inBrowser(m[0], m[1]) { return line }
        if let m = parts("^search\\s+(?:in\\s+|on\\s+)?(\(browserWords))\\s+for\\s+(.+)$", said), let line = inBrowser(m[0], m[1]) { return line }
        // Not in a longer question: "search for how to clear the cache in Safari".
        if let m = parts("^search\\s+for\\s+((?!how\\b|what\\b|why\\b|where\\b)\\S+(?:\\s\\S+){0,2})\\s+in\\s+(\(browserWords))[.]?$", said), let line = inBrowser(m[1], m[0]) { return line }
        if let m = parts("^search(?:(?:\\s+(?:for|up))?[.,:]|\\s+up)\\s+(.+)$", said) { said = "search for " + m[0] }
        // Not "look up, everyone" and "look up Anna, it's a plane".
        if let m = parts("^look\\s+up\\s+((?!(?:\(notLookedUp))\\b)\\S.*)$", said),
           parts("^((?:who|what|why|how|which)\\b)", m[0]) != nil
            || parts("(\\b(?:i|you|he|she|it|we|they|there)(?:['’](?:s|m|re|ll|ve|d)\\b|\\s+(?:is|are|was|were|has|have|had|will|would|can|could|should|do|does|did|looks?|comes?|goes)\\b))", m[0]) == nil {
            said = "search for " + m[0]
        }
        // "Search teams found the boy", "Google shares fell", "search upstairs".
        if parts("^(search\\s+(?:teams?|dogs?|warrants?|operations?|committees?|parties|continue[sd]?|costs?|over|behind|between|inside|upstairs|downstairs|yourself|myself)\\b.*"
                 + "|google\\s+(?:it|that|this|them)\\s+for\\b.*|google\\s+(?:shares?|stocks?|employees?|ceo|executives?|fired|now|pays|paid)\\b.*"
                 + "|search\\s.*\\b(?:continues|continued|resumed|(?:has|have|had)\\s+(?:ended|begun|started))\\b.*)$", said) != nil { return nil }
        return said
    }
}
