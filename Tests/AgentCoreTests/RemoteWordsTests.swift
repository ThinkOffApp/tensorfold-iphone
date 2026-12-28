import XCTest
@testable import AgentCore

/// Tables of what people say to Voice Remote and what it does, and of talk that must do nothing (27 Dec 2026).
final class RemoteWordsTests: XCTestCase {
    typealias Core = PendantHIDCore

    /// What an order does, in short.
    private func does(_ said: String) -> String {
        guard let order = Core.remoteOrder(for: said) else { return "-" }
        switch order {
        case .stop: return "stop"
        case .tap: return "tap"
        case .flip: return "flip"
        case .open(let app): return "open \(app)"
        case .search(let what, let app): return "search \(what)" + (app.map { " in \($0)" } ?? "")
        case .typeAndEnter(let text): return "type \(text), enter"
        case .back: return "back"
        case .page(let key): return "page \(key)"
        case .answer(let what): return "answer \(what)"
        case .erase(let what): return "erase \(what)"
        case .tool(let call):
            switch Core.wireCommand(for: call) {
            case .success(let cmd): return cmd.wire
            case .failure: return "refused"
            }
        case .bare(let call), .inText(let call):
            if case .success(let cmd) = Core.wireCommand(for: call) { return cmd.wire } else { return "refused" }
        }
    }

    private func check(_ table: [String: [String]], line: UInt = #line) {
        for (want, phrases) in table { for said in phrases { XCTAssertEqual(does(said), want, said, line: line) } }
    }

    func testOpen() {
        check([
            "open Chrome": ["Please open Chrome", "Can you open Chrome?", "Could you open Chrome please?", "Hey, open Chrome", "Um, open Chrome", "So open Chrome",
                            "Let's open Chrome", "Let’s open Chrome", "I want to open Chrome", "Open up Chrome", "Open open Chrome", "Open Chrome again", "Open app Chrome",
                            "Open the Chrome app for me please", "Open Chrome. Open Chrome.", "Open Chrome, please open Chrome", "Open Chrome Chrome", "Open crom",
                            "Open Chrome and", "Start Chrome", "Go to Chrome", "Go back to Chrome", "Switch to Chrome", "Open chrome browser"],
            "open Settings": ["Open, settings", "Open. Settings.", "Opens settings", "Open the settings", "Open setting", "Go to Settings"],
            "open WhatsApp": ["Open Whats App", "Open What's App", "Open what's up", "Go to WhatsApp."],
            "open Mail": ["Open mail", "Open my email", "Open the Mail app", "Open email"],
            "open YouTube": ["Open You Tube", "Now open YouTube"], "open Facebook": ["Open Face Book"], "open Telegram": ["Open Tele gram"],
            "open FaceTime": ["Open Face time"], "open Spotify": ["Open spotty fy", "Open spot if I", "Run Spotify"], "open ChatGPT": ["Open chat GPT"],
            "open Find My": ["Open Find My", "Open find my iPhone"], "open Photos": ["Open photo", "Show me Photos", "Show Photos"], "open Notes": ["Open note"],
            "open Motion": ["Open motion"], "open Maps": ["Bring up Maps"], "open Safari": ["Open the browser", "Switch back to Safari", "Switch over to Safari"],
            "open App Store": ["Open the App Store", "Open App Store"],
            // Names it does not know, as they were said.
            "open Lufthansa": ["Open Lufthansa"], "open DB Navigator": ["Open DB Navigator", "Could you open the DB Navigator app?"], "open Tesla": ["Open the Tesla app, please"],
            "open Duolingo": ["Switch to the Duolingo app", "Launch the Duolingo app"],
        ])
    }

    /// From a reviewer's 372 lines: a microphone people think is off must be off.
    func testListeningEndsAndThePageMoves() {
        check([
            "stop": ["Stop listening", "Pause listening", "Cancel listening", "Turn off the mic", "Please pause listening"],
            "scroll -5 0": ["Move the page down", "Scroll down"], "scroll 5 0": ["Move the page up"],
        ])
        XCTAssertEqual(Core.commandWords("Tap OK"), ["tap", "ok"])
        XCTAssertEqual(Core.commandWords("Scroll down ok"), ["scroll", "down"])
    }

    func testPages() {
        check([
            "search spiegel.de": ["Open spiegel.de", "Go to spiegel.de."],
            "search thinkoff.io": ["go to thinkoff.io", "Please open thinkoff.io"],
            "search spiegel.de in Chrome": ["Open Chrome and go to spiegel.de"],
            "page cmd+t": ["New tab", "Open a new tab", "Open new tab", "Can you open a new tab?"],
            "page cmd+w": ["Close tab", "Close the tab", "Close this tab"],
            "page cmd+shift+t": ["Reopen the tab", "Reopen closed tab"],
            "page cmd+r": ["Reload", "Reload the page", "Refresh the page"],
            "page ctrl+tab": ["Next tab", "Switch to the next tab"], "page ctrl+shift+tab": ["Previous tab", "Go to the previous tab"],
            "page cmd+]": ["Go forward"], "page cmd+l": ["Address bar", "Click on the address bar"],
            "back": ["Go back", "Go back.", "Go back please", "Go back again", "Can you please go back?", "Go back one page", "Go to the previous page", "Press the back button", "Go beck"],
        ])
    }

    func testSearch() {
        check([
            "search ramen": ["Please search for ramen", "Can you search for ramen?", "OK, search for ramen", "Search for. ramen.", "Search for, ramen", "Search. ramen.",
                             "Search up ramen", "Look up ramen", "Search for ramen, thanks", "Search for ramen on Google", "Open Google and search for ramen"],
            "search ramen in Chrome": ["Go to Chrome and search for ramen", "Open crome and search for ramen", "Please open Chrome and search for ramen",
                                       "Can you open Chrome and search for ramen?", "Open Chrome and such for ramen", "Search Chrome for ramen", "Search in Chrome for ramen",
                                       "Search for ramen in Chrome"],
            "search ramen in Safari": ["Open the browser and search for ramen"],
            "search how to clear the cache in Safari": ["Search for how to clear the cache in Safari"],
        ])
    }

    func testScrollAndSwipe() {
        check([
            "scroll -5 0": ["Scroll it down", "Scroll the page down", "Scroll down the page", "Scroll down on the page", "Scroll down for me", "Scroll down here", "Scroll a bit",
                            "Scroll a little down", "Scroll down a little bit", "Scroll down slowly", "Keep scrolling", "Continue scrolling", "Scrolling down", "Scrolled down",
                            "Scroll down. Scroll down.", "Scroll down OK", "Scroll-down", "Scrolldown", "Scrawl down", "Scroll town", "Scroll dawn", "Scroll done",
                            "Scroll downwards", "Would you scroll down", "Next page"],
            "scroll -10 0": ["Scroll down a bit more", "Scroll down a lot", "Scroll down further", "Scroll more down", "Scroll down twice", "Scroll down two times"],
            "scroll -15 0": ["Scroll down three pages"],
            "scroll 5 0": ["Scroll-up", "Scroll it up", "Scroll upwards", "Scroll the page up", "Scroll op", "Scroll app", "Scroll up up", "Previous page"],
            "scroll 20 0": ["Scroll to the very top", "Scroll to the top of the page", "Scroll all the way to the top", "Scroll to the start", "Go to the top", "Back to top"],
            "scroll -20 0": ["Scroll to the bottom of the page", "Scroll all the way down", "Go to the bottom"],
            "scroll 0 5": ["Scroll to the right"], "scroll 0 -5": ["Scroll to the left", "Scroll left a bit"],
            "flick -300 0": ["Swipe to the left", "Swipe it left", "Sweep left", "Swype left", "Swiped left", "Next photo"],
            "flick 300 0": ["Swipe to the right", "Swipe write", "Swipe ride"],
            "flick 0 -300": ["Swipe a bit up", "Swipe upwards"], "flick 0 300": ["Sweep down"],
        ])
        XCTAssertEqual(Core.strokes(does("Swipe left twice")).filter { $0.hasPrefix("flick") }, ["flick -180 0", "flick -180 0"])
    }

    func testClickMoveAndKeys() {
        check([
            "click": ["Click there", "Click that", "Click on it", "Tap on this", "Click the button", "Click once", "Mouse click", "Clique", "Click click", "Clicked"],
            "double click": ["Double click", "Double-click", "Double tap", "Tap twice", "Double click on it"],
            "long press": ["Long press", "Press and hold", "Tap and hold"],
            "move 0 -120": ["Move the cursor up", "Move up a little", "Mouse up"], "move 0 120": ["Move the mouse down"],
            "move -120 0": ["Move the pointer left", "Move the cursor a bit to the left", "Pointer to the left"], "move 120 0": ["Move cursor to the right", "Move mouse right"],
            "key enter": ["Enter", "Press the enter key", "Press-enter", "Hit the enter key", "Hit and enter", "Press center"],
            "key space": ["Press space"], "key tab": ["Press tab", "Next field", "Go to the next field"], "key shift+tab": ["Previous field"],
            "key esc": ["Escape", "Cancel", "Press escape"], "key down": ["Press down", "Press the down arrow"], "key backspace": ["Backspace", "Press delete"],
            "key eject": ["Hide the keyboard", "Show keyboard"],
            "key cmd+a": ["Select all"], "key cmd+c": ["Copy", "Copy this"], "key cmd+v": ["Paste", "Paste it"], "key cmd+z": ["Undo", "Undo that"], "key cmd+shift+z": ["Redo"],
            "erase that": ["Delete that", "Scratch that", "Can you delete that?"], "erase word": ["Delete the last word", "Delete word"], "erase all": ["Clear the text", "Clear text"],
            "stop": ["Stop listening please", "Please stop listening", "OK stop listening", "Stop listening now", "Turn off the voice remote", "Turn the microphone off", "Stop listing"],
        ])
    }

    func testTheSystemsScreens() {
        check([
            "show apps": ["Open up the app switcher", "Bring up the app switcher", "Switch the app", "Switch between apps", "App-switcher", "Open the app switch", "Open App Switzer",
                          "Switch to another app", "Switch to the next app", "Previous app", "Go back to the last app", "Apps witcher"],
            "show notifications": ["Open notification", "Open the notification bar", "Open notification screen", "Open up notifications", "Pull down notifications", "See my notifications",
                                   "Check my notifications", "Open no locations", "Swipe down from the top"],
            "show controls": ["Open control-center", "Open controls", "Open controls center", "Open control panel", "Open control sensor", "Show the controls", "Quick setting"],
            "key cmd+h": ["Go-home", "Open the home screen", "Go to the home screen", "Go to my home screen", "Go back home", "Go back to the home screen", "Press the home button",
                          "Homescreen", "Show the home screen", "Close the app", "Close Chrome", "Swipe up from the bottom"],
            "show close": ["Close the notifications", "Hide notifications", "Close Control Center"],
        ])
    }

    func testType() {
        check([
            "type hello": ["Please type hello", "Can you type hello?", "OK type hello", "Type, hello", "Type: hello", "Type in hello", "Type the word hello", "Type \"hello\"", "Type “hello”."],
            "type Hello": ["Type. Hello."],
            "type hello, enter": ["Type hello and press enter", "Type hello, enter", "Type hello. Press enter.", "Please type hello and then hit the enter key"],
            "type how are you?, enter": ["Type how are you? Press enter."],
            "type hello please": ["Type hello please"], "type see you now": ["Type see you now"], "type the end": ["Type the end"],
            "key space": ["Type space"], "key enter": ["Type enter"], "type ,": ["Type comma"], "type ?": ["Type question mark"],
            // The board stops at the first letter that is not plain.
            "type I don't know": ["Type I don’t know"], "type hyvaa paivaa": ["Type hyvää päivää"], "type cafe - \"now\"...": ["Type café – “now”…"],
            "refused": ["Type 東京"], "-": ["Type in", "Type", "Type ."],
        ])
    }

    func testTalkDoesNothing() {
        for said in [
            // Open, launch, switch to
            "Open the door", "Open the window please", "Open a window", "Open your mouth", "Open your eyes", "Open the fridge", "Open the bottle", "Open a beer", "Open the garage", "Open the box",
            "Open the letter", "Open my bag", "Open the curtains", "Open bar tonight", "Open up", "Open wide", "Open source", "Open AI", "Open minded people", "Open until late", "Open question",
            "Open to ideas", "Open now", "Open 24 hours", "Open tomorrow", "Open fire", "Open mom's present", "Open heart surgery", "Open relationship", "Open it", "Open this one first",
            "Open the window, it's hot in here", "Open house on Sunday", "Open app", "Open the app", "Open an app", "Open the message", "Open up your mind", "Open the door and",
            "Launch day", "Launch party tonight", "Launch was great", "Launch the rocket", "Switch to English", "Switch to German please", "Switch to plan B", "Switch to decaf", "Switch to channel five",
            "Switch to the other lane", "Switch to winter tyres", "Do not open Chrome", "I said open Chrome", "You open Chrome",
            // Go, back, show, close
            "Go", "Go ahead", "Go on", "Go away", "Go to bed", "Go to sleep", "Go to school", "Go to the shop", "Go get your shoes", "Go home and get some sleep", "Go back to your room",
            "Go back to sleep", "Go back and tell him", "Go down the stairs", "Go to the bottom of the garden", "You go home", "You go home now", "Back to work", "Back then", "Back off", "Back in five minutes",
            "Close", "Close the door", "Close the window please", "Close your eyes", "Close enough", "Close to home", "Close it", "Close this app store thing later", "Show me", "Show me the way",
            "Show me your hands", "Show me the money", "Show me all the apps you have", "Show off", "Bring up the kids", "Home sweet home", "Home", "Home alone", "New tab on my shirt",
            // Type, delete, copy, press
            "Type two diabetes", "Type 2 diabetes is common in my family", "Type of thing", "Type A personality", "Type A people", "Type O negative", "Presenter", "The presenter", "Back", "Back again?", "Back now", "So, back", "Will you go back?", "Can you go back?", "Type C cable", "Type C or lightning?", "Type faster",
            "Type slower please", "Type it up and send it to me", "Type that up for me", "Type this down", "Type your password", "Type your PIN and press the green button", "Type safety matters", "Type-C cable",
            "Delete", "Delete it", "Delete everything", "Delete that picture", "Delete that photo of me when you get home", "Can you delete that email", "Clear", "Copy that.", "Copy that, see you there",
            "Paste is on the shopping list", "I need to undo the damage", "Select all of them for the team", "Reload the dishwasher", "Refresh my memory", "Cancel my order", "Forward.", "Forward it to me",
            "Send", "Send it", "Submit", "Enter the room", "Enter your PIN", "Press conference at noon", "Press one for English", "Press enter to continue", "Hit me up", "Hit the brakes",
            // Scroll, swipe, click, move
            "Scroll through the pictures", "Scroll down and you'll see it", "Now scroll down and click on the link", "Swipe right on him", "He told me to swipe left", "Click on the link below", "Click subscribe",
            "Click and collect", "You tap", "Now you click", "You swipe right", "Tap water", "Tap water is fine", "Tap on the shoulder", "Double tap at the pub", "Long press conferences are boring",
            "Move over", "Move on", "Move right along", "Page two", "Next!", "Next field over is a football field", "The last app I bought was terrible",
            // Search
            "Search teams found the boy", "Search dogs were brought in", "Search warrants were issued", "Search costs a lot of money", "Search over there", "Search behind the sofa", "Search upstairs",
            "Search for survivors continues tonight", "Search for the missing plane has ended", "Google shares fell today", "Google employees protested", "Google fired two hundred people", "Google now",
            "Google that for me", "Look up there", "Look up from your phone", "Find my keys",
            // Stop, sound
            "Stop", "Stop it", "Stop that", "Stop the car", "Stop listening to him", "Stop listening to that music", "Mute him", "Mute the TV", "Play with the dog", "Pause for a second and think",
            "Turn the light down", "Turn it down", "Yes", "Okay thanks", "OK", "Could you", "Well done", "",
        ] {
            XCTAssertEqual(does(said), "-", said)
        }
    }

    func testOnlyAClearAttemptGetsTheSoundForNo() {
        for said in ["Scroll sideways", "Swipe", "Swipe light", "Type", "Open Chrome and scroll down", "Open ChatGPT and type hello", "Click on Settings", "Press the blue key"] {
            XCTAssertTrue(does(said) == "-" && RemoteHearing.isAttempt(said), said)
        }
        for said in ["What a nice day", "Yes", "Okay thanks", "Open the door", "Open a beer", "Open it", "Go away", "Stop it", "Type two diabetes", "Tap water", "Delete that picture", "Close the door", "Show me",
                     "Search upstairs", "Launch was great", "Turn it down", "I scroll a lot", ""] {
            XCTAssertFalse(RemoteHearing.isAttempt(said), said)
        }
    }

    // MARK: What depends on the app in front

    private var clock = Date(timeIntervalSinceReferenceDate: 0)

    /// The steps for what is said `after` seconds after the last order.
    private func wires(_ said: String, _ front: Core.RemoteFront, after: Double = 5) -> [String] {
        guard let order = Core.remoteOrder(for: said) else { return ["-"] }
        return front.steps(for: order, at: clock + after).map { step in
            switch step {
            case .open(let app): return "open \(app)"
            case .wait(let ms): return "\(ms)"
            case .call(let call): if case .success(let cmd) = Core.wireCommand(for: call) { return cmd.wire } else { return "refused" }
            }
        }
    }

    private func say(_ said: String, _ front: inout Core.RemoteFront, after: Double = 5, ok: Bool = true) {
        clock += after
        guard let order = Core.remoteOrder(for: said) else { return XCTFail(said) }
        for step in front.steps(for: order, at: clock) {
            if case .open(let app) = step { front.opened(app, at: clock) }
            if case .call(let call) = step { front.did(call, ok: ok, at: clock) }
        }
    }

    func testBackIsTheBrowsersKeyOrTheSwipeFromTheEdge() {
        var front = Core.RemoteFront()
        XCTAssertEqual(wires("Go back", front), ["back"])
        XCTAssertEqual(Core.strokes("back"), ["home down", "move 0 -300 40", "flick 400 0 40"])
        say("Open Chrome", &front)
        XCTAssertEqual(wires("Go back", front), ["key cmd+["])
        say("Type hello", &front); say("Go back", &front)
        XCTAssertEqual(wires("Type hello", front).first, "key cmd+l")   // another page: the cursor is nowhere
        say("Open Notes", &front)
        XCTAssertEqual(wires("Go back", front), ["back"])
    }

    func testTabsOnlyInABrowser() {
        var front = Core.RemoteFront()
        for said in ["New tab", "Close tab", "Reload"] { XCTAssertEqual(wires(said, front), [], said) }
        XCTAssertTrue(front.refusal(for: .page("cmd+t")).contains("browser"))
        say("Open Safari", &front)
        XCTAssertEqual(wires("Close tab", front), ["key cmd+w"])
        say("Type hello", &front); say("New tab", &front)
        XCTAssertEqual(wires("Type hello", front), ["key cmd+l", "400", "type hello"])
        XCTAssertEqual(wires("Type hello and press enter", front), ["key cmd+l", "400", "type hello", "key enter"])
    }

    func testOnlyTheRemotesOwnTextIsDeleted() {
        let all = ["Delete that", "Delete the last word", "Clear the text", "Press delete", "Enter", "Cut this"]
        func back(_ n: Int) -> [String] { Array(repeating: "key backspace", count: n) }
        var front = Core.RemoteFront()
        for said in all { XCTAssertEqual(wires(said, front), [], said) }
        say("Open Notes", &front); say("Type hyvää", &front)
        for said in ["Delete that", "Delete the last word", "Clear the text"] { XCTAssertEqual(wires(said, front), back(5), said) }   // never cmd+a: the note is the owner's
        XCTAssertEqual(wires("Press delete", front), back(1))
        XCTAssertEqual(wires("Enter", front), ["key enter"])
        for said in all { XCTAssertEqual(wires(said, front, after: 200), [], said) }
        say("Scroll down", &front)
        XCTAssertEqual(wires("Delete that", front), back(5))
        say("Delete that", &front)
        for said in all { XCTAssertEqual(wires(said, front), [], said) }   // it is gone, and what stands before it is not the remote's
        // Word by word, with the spaces behind it.
        say("Type hello big world", &front); say("Type yes sir", &front)
        XCTAssertEqual(wires("Delete that", front), back(7))
        XCTAssertEqual(wires("Clear the text", front), back(22))
        say("Delete the last word", &front)
        XCTAssertEqual(wires("Delete the last word", front), back(4))
        say("Delete the last word", &front)
        XCTAssertEqual(wires("Delete that", front), back(15))
        say("Clear the text", &front)
        XCTAssertEqual(wires("Delete the last word", front), [])
        // The cursor or the app may be another now, or nobody knows how much was typed.
        for said in ["Click", "Press enter", "Swipe left", "Go home", "Open Mail", "Go back", "App switcher", "Double click", "Select all"] {
            say("Type hello", &front); say(said, &front)
            for erase in all where said != "Select all" || erase != "Cut this" { XCTAssertEqual(wires(erase, front), [], "\(said), \(erase)") }
        }
        XCTAssertEqual(wires("Cut this", front), ["key cmd+x"])   // the last one was "select all"
        XCTAssertEqual(wires("Cut this", front, after: 200), [])
        say("Type hello", &front, ok: false)
        for said in all { XCTAssertEqual(wires(said, front), [], said) }
        // A text of two minutes ago does not count again because of a new one.
        say("Type hello", &front); say("Type you", &front, after: 200)
        XCTAssertEqual(wires("Clear the text", front), back(3))
    }

    /// Asked before every key of a deletion: this app came to the front in the middle.
    func testADeletionEndsWhenTheAppChanges() {
        var front = Core.RemoteFront()
        say("Type hello", &front)
        XCTAssertTrue(front.canErase(at: clock + 5))
        front.did(AgentToolsCore.Call(name: Core.toolName, args: ["action": "key", "text": "backspace"]), at: clock)
        XCTAssertTrue(front.canErase(at: clock + 5))
        front.left()
        XCTAssertFalse(front.canErase(at: clock + 5))
    }

    /// The browser completes an address; cmd+l selects all of it.
    func testTheAddressBarIsClearedAsAWhole() {
        var front = Core.RemoteFront()
        say("Open Chrome", &front); say("Type hello", &front)
        for said in ["Delete that", "Clear the text"] { XCTAssertEqual(wires(said, front), ["key cmd+l", "400", "key backspace"], said) }
        say("Clear the text", &front)
        XCTAssertTrue(front.canErase(at: clock))
        XCTAssertEqual(wires("Type world", front), ["type world"])
        say("Click", &front); say("Type hello", &front)
        XCTAssertEqual(wires("Clear the text", front).count, 5)
    }

    func testTheBrowserMayBeGoneAfterAWhile() {
        var front = Core.RemoteFront()
        say("Open Chrome", &front)
        for said in ["Reload", "Close tab", "New tab"] { XCTAssertEqual(wires(said, front, after: 600), [], said) }
        XCTAssertEqual(wires("Go back", front, after: 600), ["back"])
        say("Scroll down", &front, after: 100)
        XCTAssertEqual(wires("Reload", front, after: 100), ["key cmd+r"])
        XCTAssertEqual(wires("Go back", front, after: 100), ["key cmd+["])
    }

    func testClosingAPanelIsNotGoingHome() {
        XCTAssertEqual(Core.strokes("show close"), Core.homeFlick)
        var front = Core.RemoteFront()
        say("Open Chrome", &front); say("Close the notifications", &front)
        XCTAssertFalse(front.inBrowser)
    }

    // MARK: From the review of 707705c (27 Dec 2026)

    func testEnterIsPressedOnlyWhenItWasAsked() {
        check([
            "type don't press enter": ["Type don't press enter"], "type I told him to hit enter": ["Type I told him to hit enter"],
            "type he will press enter": ["Type he will press enter"], "type if you want to leave press enter": ["Type if you want to leave press enter"],
            "type don't. Press enter": ["Type don't. Press enter"],
            "type see you, enter": ["Type see you, and press enter.", "Type see you then press enter", "Type see you, press enter"],
        ])
        let long = Array(repeating: "seven77", count: 45).joined(separator: " ")   // 359 letters
        XCTAssertEqual(does("Type \(long) and press enter"), "type \(long), enter")
        XCTAssertEqual(does("Type \(long)"), "type \(long)")
        XCTAssertEqual(does("Type " + String(repeating: "a", count: 1200)), "refused")   // not a part of it
        XCTAssertEqual(Core.pieces("type " + long).map { $0.dropFirst(5) }.joined(), long)
    }

    func testSentencesThatOnlyLookLikeTalkAreTyped() {
        for said in ["A friend is coming", "C is the answer", "your email arrived", "your name is on the list", "your answer is right", "of course I will come", "it in German",
                     "this in the chat", "two errors in the code", "safety first", "in Berlin we have a house", "in five minutes", "in front of the house", "in case you need me call",
                     "the word of the day is joy", "A friend of mine is coming"] {
            XCTAssertEqual(does("Type \(said)"), "type \(said)")
            XCTAssertEqual(does("Type. \(said)."), "type \(said)")
        }
        check(["type hello there": ["Type in hello there"], "type \"yes\" and \"no\"": ["Type \"yes\" and \"no\""]])
        XCTAssertTrue(RemoteHearing.isAttempt("Type in"))
    }

    func testSignsWithAMeaningAreWrittenOut() {
        for (said, typed) in ["it costs 20 €": "it costs 20 EUR", "£5": "GBP 5", "€20, please": "EUR 20, please", "20€.": "20 EUR.", "5°": "5 degrees", "20 °C": "20 C", "90° left": "90 degrees left",
                              "2 × 3": "2 x 3", "−5": "-5", "nice 👍 day": "nice day", "10 $": "10 $"] {
            XCTAssertEqual(Core.typable(said), typed, said)
        }
        for said in ["5 ₿", "a ≠ b", "§ 5", "東京"] { XCTAssertNil(Core.typable(said), said) }
    }

    func testKnownAppsWithAnArticle() {
        check([
            "open Settings": ["Switch to the settings", "Go to the settings", "Show me the settings"], "open Calendar": ["Switch to my calendar"],
            "open Safari": ["Switch to the browser", "Go back to the browser"], "open Calculator": ["Switch to the calculator"],
            "open Messages": ["Go to my messages"], "open Weather": ["Show me the weather"], "open Tesla": ["Launch Tesla"], "open Phone": ["Go to the phone app"],
            "-": ["Go to the phone", "Switch to the music", "Show me the photos", "Show me the messages", "Start the music", "Switch to the news", "Go to St.Pauli", "Launch day", "Go to the kitchen"],
            "search x.com": ["Go to x.com"], "search open.spotify.com": ["Go to open.spotify.com"], "open report.docx": ["Open report.docx"], "open file.pdf": ["Open file.pdf"],
        ])
    }

    func testLookUpIsAlsoSaidToPeople() {
        for said in ["everyone", "guys", "kids it's a plane", "please", "higher", "if you can", "because it is raining", "she is coming", "Anna, it's a plane", "kids", "mom!"] {
            XCTAssertEqual(does("Look up \(said)"), "-", said)
        }
        check(["search baby names": ["Look up baby names"], "search what it means": ["Look up what it means"], "search ramen in Berlin": ["Look up ramen in Berlin"]])
    }

    func testDoubleClickAndLongPress() {
        XCTAssertEqual(Core.strokes("double click"), ["click", "click"])
        XCTAssertEqual(Core.strokes("long press"), ["press_for 900", "wait 1000"])
    }

    /// Every key the app allows is one the board's keyCode() knows (hid_bridge.ino): these names, or a single character.
    func testTheBoardKnowsEveryKey() {
        let names: Set<String> = ["enter", "esc", "tab", "backspace", "space", "up", "down", "left", "right", "cmd", "ctrl", "alt", "shift"]
        for key in Core.allowedKeys {
            guard case .success(let cmd) = Core.wireCommand(for: AgentToolsCore.Call(name: Core.toolName, args: ["action": "key", "text": key])) else { return XCTFail(key) }
            let wire = cmd.wire.dropFirst("key ".count)
            XCTAssertTrue(wire == "eject" || wire.split(separator: "+", omittingEmptySubsequences: false).allSatisfy { names.contains(String($0)) || $0.count == 1 }, key)
        }
    }

    func testTheChatKeepsWhatIsAboutTheChat() {
        for said in ["Search for ramen", "Delete that", "Undo that", "Copy this", "New tab", "Go back", "Cancel.", "Dismiss", "Enter.", "Next field", "Next page", "Another app."] { XCTAssertEqual(Core.remoteOrder(for: said)?.isForTheChat, true, said) }
        for said in ["Open Chrome", "Scroll down", "Press enter", "App switcher", "Type hello"] { XCTAssertEqual(Core.remoteOrder(for: said)?.isForTheChat, false, said) }
        // Typed in the chat with the board connected.
        for said in ["Cancel", "Enter", "Next page", "Another app", "Press delete"] { XCTAssertNil(Core.directCall(for: said), said) }
        for said in ["Press enter", "Scroll down", "App switcher"] { XCTAssertNotNil(Core.directCall(for: said), said) }
    }

    func testWaitsForTheRest() {
        for heard in ["Scroll to the", "Scroll all the way", "Press the", "Click on", "Turn the", "Turn up", "Swipe to the", "Page", "Double", "Delete the last", "Can you", "Can you open", "Move the",
                      "Open Google", "Open Microsoft", "Type in", "Open a new", "Switch to the next", "Close this", "Swipe up from the", "Clear the", "Next"] {
            XCTAssertEqual(RemoteHearing.pause(after: heard), RemoteHearing.longPause, heard)
        }
        for heard in ["Go back", "Delete that", "Close tab", "Next field", "Double click", "Stop listening", "Open Chrome", "Type hello", "Reload", "New tab", "Scroll down", "Clear the text"] {
            XCTAssertEqual(RemoteHearing.pause(after: heard), RemoteHearing.pause, heard)
        }
    }
}
