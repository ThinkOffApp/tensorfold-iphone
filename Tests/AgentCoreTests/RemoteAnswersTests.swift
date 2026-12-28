import XCTest
@testable import AgentCore

/// What Voice Remote answers itself and the commands for the sound (27 Dec 2026).
final class RemoteAnswersTests: XCTestCase {
    typealias Core = PendantHIDCore

    private func does(_ said: String) -> String {
        switch Core.remoteOrder(for: said) {
        case .answer(let what)?: return what.rawValue
        case .tool(let call)?, .bare(let call)?:
            if case .success(let cmd) = Core.wireCommand(for: call) { return cmd.wire } else { return "refused" }
        case nil: return "-"
        default: return "other"
        }
    }

    func testQuestions() {
        let table: [Core.Answer: [String]] = [
            .time: ["What time is it", "What time is it?", "What time is it now?", "What time is it right now", "What's the time?", "What’s the time", "Whats the time", "What is the time please",
                    "Tell me the time", "Can you tell me the time?", "Can you tell me what time it is?", "Current time", "What is the current time", "Hey, what time is it?", "Check the time"],
            .date: ["What is today's date", "What’s today’s date?", "What day is it today", "What day is it?", "Today's date", "What is the date", "What's the date today?", "Tell me the date", "What day of the week is it?",
                    "What weekday is it", "Which day is it today?", "What's today?", "What date is it", "Tell me what day it is", "What day is today", "Current date"],
            .battery: ["What is my battery level", "How much battery is left", "Check battery", "Battery level", "What's the battery level?", "How much battery do I have left?", "Battery percentage", "Check the battery",
                       "How much charge is left", "How full is the battery?", "Tell me the battery level", "Is the phone charging?", "Is my iPhone charging", "What is my phone's battery level", "Battery status", "My battery level"],
            .flashlight: ["Turn on the flashlight", "Flashlight on", "Switch on my torch", "Turn off the flashlight", "Flashlight off", "Switch off my torch", "Turn on flashlight", "Turn the torch on", "Turn the flashlight off please"],
            .brightness: ["Brightness up", "Increase screen brightness", "Brightness down", "Lower the brightness", "Max brightness", "Full brightness", "Lowest brightness", "Increase brightness", "Set brightness to fifty percent",
                          "Set the brightness to 50%", "Turn the brightness down", "Turn up the brightness", "Dim the screen", "Make the screen brighter"],
        ]
        for (want, phrases) in table { for said in phrases { XCTAssertEqual(does(said), want.rawValue, said) } }
    }

    func testSound() {
        let table = [
            "media volup": ["Volume up", "Turn up the volume", "Turn the volume up", "Turn up volume", "Turn volume up please", "Increase the volume", "Louder", "Volume up a bit", "Volume up. Volume up.", "Can you turn the volume up?"],
            "media voldown": ["Volume down", "Turn down the volume", "Turn the volume down", "Lower the volume", "Quieter", "Turn the volume down a little"],
            "media mute": ["Mute", "Mute the phone", "Mute sound", "Mute audio", "Please mute audio", "Unmute", "Unmute the phone", "Unmute sound", "Un-mute"],
            "media play": ["Play", "Pause", "Pause the music", "Stop the music", "Resume music", "Play some music", "Play pause", "Pause music", "Play music", "Play/pause", "Pause the video", "Pause please"],
            "media next": ["Next song", "Play the next song", "Next track", "Skip this song", "Next song please"],
            "media prev": ["Previous song", "Go back a song", "Previous track", "Play the previous song", "Play the last song"],
        ]
        for (want, phrases) in table { for said in phrases { XCTAssertEqual(does(said), want, said) } }
    }

    func testTalkDoesNothing() {
        for said in [
            "Time", "Time please", "What a time", "What time is it in Tokyo?", "What time is the meeting?", "What time does the train leave", "It's time to go", "Do you have time", "What was the time of the accident",
            "Give me time", "Last time", "I told him what time it is", "He asked what time it is", "What time is it going to rain", "What is time?", "Time is it", "The time is now",
            "What is the date of the wedding?", "What day is the party", "What day is it tomorrow", "It's a date", "We have a date today", "What day was that", "What a day", "Date", "Today", "What is today's plan", "What is today's special",
            "What is", "What", "What is it", "What's up", "Tell me", "Tell me about it",
            "Battery", "The battery is dead", "My battery is low", "The car battery level is low", "How much battery does it use?", "Buy a battery", "Battery acid", "Is the car charging?", "How much is left", "How much charge does it take", "Is it charging?",
            "Turn on the light", "Turn the light off", "Turn on the lights", "Torch the place", "He has a flashlight", "Bring the flashlight", "Turn on the flashlight and look under the bed", "Flashlight", "Turn on the TV",
            "Brightness", "The brightness of the sun", "Brighter", "You look brighter today", "Set the table",
            "Volume", "Volume two", "Volume up to page ten", "The volume is too loud", "Speak louder", "It got louder", "Turn it up", "Turn it down", "Turn the music down in your room", "A volume of poems",
            "Mute him", "Mute the TV", "You're on mute", "You are muted", "Mute swans are big",
            "Play with the dog", "Play chess", "Play a game", "Let's play", "Play it by ear", "Pause for a second and think", "Pause for thought", "Let's pause here", "Music", "I like this music", "Stop playing", "Stop the car",
            "Next", "Next!", "Next week", "Next song is my favourite", "The next song I wrote", "Skip", "Skip it", "Skip school", "Skip the line", "Last song", "The last song was good", "Previous", "Resume", "My resume is ready",
        ] {
            XCTAssertEqual(does(said), "-", said)
            XCTAssertFalse(RemoteHearing.isAttempt(said), said)
        }
        // Text and searches with these words stay what they are.
        XCTAssertEqual(does("Type what time is it"), "type what time is it")
        XCTAssertEqual(Core.remoteOrder(for: "Search for what time is it in Tokyo"), .search("what time is it in Tokyo", in: nil))
        XCTAssertEqual(Core.remoteOrder(for: "Open Music"), .open("Music"))
    }

    func testSentences() {
        let berlin = TimeZone(identifier: "Europe/Berlin")!, now = Date(timeIntervalSince1970: 1_798_380_300)   // 27 Dec 2026, 15:05 in Berlin
        func say(_ what: Core.Answer, _ clock24: Bool = true, _ level: Float = 0.8, plugged: Bool = false, full: Bool = false, zone: TimeZone? = nil) -> String {
            Core.sentence(for: what, at: now, zone: zone ?? berlin, clock24: clock24, battery: .init(level: level, plugged: plugged, full: full))
        }
        XCTAssertEqual(say(.time), "It’s 15:05.")
        XCTAssertEqual(say(.time, false), "It’s 3:05 PM.")
        XCTAssertEqual(say(.date), "It’s Sunday, December 27.")
        XCTAssertEqual(say(.date, zone: TimeZone(identifier: "Pacific/Auckland")), "It’s Monday, December 28.")
        XCTAssertEqual(say(.battery), "The battery is at 80 percent.")
        XCTAssertEqual(say(.battery, true, 0.8, plugged: true), "The battery is at 80 percent and charging.")
        XCTAssertEqual(say(.battery, true, 1, plugged: true, full: true), "The battery is full.")
        XCTAssertEqual(say(.battery, true, 1), "The battery is at 100 percent.")
        XCTAssertEqual(say(.battery, true, -1), "The iPhone does not tell the battery level.")
        for what in [Core.Answer.flashlight, .brightness] { XCTAssertTrue(say(what).contains("can’t")) }
    }

    func testABoardWithoutTheSoundSaysSo() {
        for wire in ["media volup", "media play"] {
            XCTAssertEqual(Core.problem(wire, "pendant returned: unknown command"), Core.needsNewerBoard)
            let lost = "Pendant timed out waiting for reply to 'media'."   // a lost reply says nothing about the board's software
            XCTAssertEqual(Core.problem(wire, lost), lost)
            for said in ["pendant returned: Bluetooth HID not paired", "Pendant disconnected.", "Pendant is not connected. Open Settings -> Hardware -> Pendant to connect."] { XCTAssertEqual(Core.problem(wire, said), said) }
        }
        XCTAssertEqual(Core.problem("click", "pendant returned: unknown command"), "pendant returned: unknown command")
        // The names the model has for the keys.
        for (key, wire) in ["volup": "media volup", "voldown": "media voldown", "mute": "media mute", "playpause": "media play"] {
            let call = AgentToolsCore.Call(name: Core.toolName, args: ["action": "key", "text": key])
            XCTAssertEqual(try? Core.wireCommand(for: call).get().wire, wire)
        }
        XCTAssertEqual(Core.strokes("media next"), ["media next"])
        XCTAssertThrowsError(try Core.wireCommand(for: .init(name: Core.toolName, args: ["action": "media", "text": "stop"])).get())
    }

    func testTheSoundLeavesTheAppInFrontAlone() {
        func call(_ action: String, _ text: String) -> AgentToolsCore.Call { .init(name: Core.toolName, args: ["action": action, "text": text]) }
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var front = Core.RemoteFront()
        front.opened("Chrome", at: start)
        front.did(call("type", "hello"), at: start + 2)
        front.did(call("media", "volup"), at: start + 4)
        front.did(call("media", "next"), ok: false, at: start + 5)
        XCTAssertEqual(front.steps(for: .erase(.that), at: start + 6).count, 5)
        // Nor does it say that the browser is still in front.
        front.did(call("media", "volup"), at: start + 100)
        XCTAssertEqual(front.steps(for: .page("cmd+r"), at: start + 130), [])
        XCTAssertEqual(front.steps(for: .answer(.time), at: start + 6), [])
    }

    func testInTheChat() {
        for said in ["What time is it", "Battery level", "Turn on the flashlight", "Play", "Pause", "Louder"] {
            XCTAssertEqual(Core.remoteOrder(for: said)?.isForTheChat, true, said)
            XCTAssertNil(Core.directCall(for: said), said)
        }
        XCTAssertEqual(Core.remoteOrder(for: "Volume up")?.isForTheChat, false)
    }

    func testWaitsForTheRestOfAQuestion() {
        for said in ["What", "What time", "What's the", "Tell me", "How much battery", "Turn on the", "What is today's"] { XCTAssertEqual(RemoteHearing.pause(after: said), RemoteHearing.longPause, said) }
        for said in ["What time is it", "Battery level", "Volume up", "Pause", "Next song", "Mute"] { XCTAssertEqual(RemoteHearing.pause(after: said), RemoteHearing.pause, said) }
    }
}
