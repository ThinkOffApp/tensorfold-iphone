import XCTest
@testable import AgentCore

final class RemoteSetupTests: XCTestCase {
    private typealias F = RemoteSetup.Facts
    private typealias S = RemoteSetup.State

    /// Everything up to and without `step` is proven.
    private func before(_ step: RemoteSetup.Step?, _ change: (inout F) -> Void = { _ in }) -> F {
        var f = F()
        let n = step?.rawValue ?? 7
        if n > 1 { f.radio = .near; f.sinceNear = 0 }
        if n > 2 { f.paired = true }
        if n > 3 { f.pointer = .arrived }
        if n > 4 { f.voice = .on; f.heard = true }
        if n > 5 { f.pageMoved = true }
        if n > 6 { f.homeWorked = true }
        change(&f)
        return f
    }

    /// The table: what is known, and what the person reads.
    func testStates() {
        let table: [(S, F)] = [
            (.plugIn, F()),
            (.looking, before(.pendant) { $0.radio = .searching; $0.looking = 2 }),
            (.gone, before(.pendant) { $0.radio = .searching; $0.looking = 2; $0.wasNear = true; $0.sinceNear = 3 }),
            (.notFound, before(.pendant) { $0.radio = .searching; $0.looking = 8 }),
            (.notFoundLong, before(.pendant) { $0.radio = .searching; $0.looking = 25 }),
            (.bluetoothOff, before(.pendant) { $0.radio = .off; $0.looking = 20 }),
            (.bluetoothRefused, before(.pendant) { $0.radio = .refused }),
            (.meeting, before(.pair)),
            (.askPair, before(.pair) { $0.pairAnswer = .silent; $0.freshPower = true }),
            (.pairReplug, before(.pair) { $0.pairAnswer = .silent }),
            (.pairNoLink, before(.pair) { $0.pairAnswer = .silent; $0.pairWanted = true; $0.radio = .searching; $0.sinceNear = 9 }),
            (.pairWaiting, before(.pair) { $0.pairAnswer = .silent; $0.askedToPair = 3 }),
            (.pairFailed, before(.pair) { $0.pairAnswer = .silent; $0.askedToPair = 10 }),
            (.pairInSettings, before(.pair) { $0.pairAnswer = .silent; $0.showDevices = true }),
            (.pairForgotten, before(.pair) { $0.pairAnswer = .silent; $0.pairingForgotten = true; $0.askedToPair = 3 }),
            (.cable, before(.pair) { $0.pairAnswer = .cable }),
            (.switching, before(.pair) { $0.pairAnswer = .switching; $0.radio = .searching; $0.sinceNear = 5 }),
            (.onlyCable, before(.pair) { $0.pairAnswer = .onlyCable }),
            (.pointerWaiting, before(.pointer)),
            (.notFullScreen, before(.pointer) { $0.fullScreen = false }),
            (.pointerChecking, before(.pointer) { $0.pointer = .checking }),
            (.pointerOff, before(.pointer) { $0.pointer = .missing(opened: false) }),
            (.pointerFailed, before(.pointer) { $0.pointer = .missing(opened: true) }),
            (.pointerTouched, before(.pointer) { $0.pointer = .touched }),
            (.pointerByHand, before(.pointer) { $0.pointer = .byHand }),
            (.pageStill, before(.pointer) { $0.doubt = .page; $0.advice = .replug; $0.voice = .on; $0.heard = true }),
            (.homeFailed, before(.pointer) { $0.doubt = .home; $0.voice = .on; $0.heard = true; $0.pageMoved = true }),
            (.adviceReplug, before(.pointer) { $0.pointer = .missing(opened: true); $0.advice = .replug; $0.radio = .searching; $0.sinceNear = 9 }),
            (.adviceToggle, before(.pointer) { $0.advice = .toggle }),
            (.stuck, before(.pointer) { $0.advice = .stuck }),
            (.startListening, before(.listen)),
            (.voiceRefused, before(.listen) { $0.voice = .refused }),
            (.englishKeyboard, before(.listen) { $0.voice = .noEnglish }),
            (.englishDictation, before(.listen) { $0.voice = .noEnglish; $0.english = .dictation }),
            (.englishReady, before(.listen) { $0.voice = .noEnglish; $0.english = .ready }),
            (.englishNotYet, before(.listen) { $0.voice = .noAnswer }),
            (.noMicrophone, before(.listen) { $0.voice = .noMicrophone }),
            (.voiceTaken, before(.listen) { $0.voice = .taken }),
            (.voiceIdle, before(.listen) { $0.voice = .idle }),
            (.sayScroll, before(.listen) { $0.voice = .on; $0.waitingForWords = 7.9 }),
            (.heardElse, before(.listen) { $0.voice = .on; $0.waitingForWords = 30; $0.heardElse = true }),
            (.notHeard, before(.listen) { $0.voice = .on; $0.waitingForWords = 8 }),
            (.notHeardLong, before(.listen) { $0.voice = .on; $0.waitingForWords = 24 }),
            (.pageMoving, before(.page) { $0.moving = true; $0.pageTouched = true }),
            (.sayScrollAgain, before(.page)),
            (.pageTouched, before(.page) { $0.pageTouched = true }),
            (.sayHome, before(.home)),
            (.homeElse, before(.home) { $0.heardElse = true }),
            (.homeStill, before(.home) { $0.homeFailures = 1; $0.homeByHand = true }),
            (.homeByHand, before(.home) { $0.homeByHand = true }),
            (.finished, before(nil)),
            (.ready, before(.listen) { $0.quick = true; $0.voice = .on }),
            (.finishedWithoutVoice, before(.listen) { $0.voiceBuild = false }),
        ]
        for (state, facts) in table {
            XCTAssertEqual(RemoteSetup.state(facts), state)
            XCTAssertEqual(RemoteSetup.row(state).step, RemoteSetup.step(facts), state.rawValue)
        }
        XCTAssertEqual(Set(table.map(\.0)), Set(S.allCases), "every state is in the table")
    }

    func testEveryStateSaysWhatToDoInSimpleWords() {
        for state in S.allCases {
            let row = RemoteSetup.row(state)
            XCTAssertTrue(row.busy || row.button != nil, "\(state): nothing to tap and nothing going on")
            XCTAssertFalse(row.busy && row.button != nil, "\(state): busy and a big button")
            let all = [row.text, row.say, row.hint, row.button?.rawValue, row.step?.title].compactMap { $0 }.joined(separator: " ") + row.examples.joined() + row.small.map(\.rawValue).joined()
            for bad in ["\u{2014}", "\u{2013}", "HID", "ESP32", "elemetry", "BLE", "GATT", "firmware", "TensorFold", "board"] {
                // "keyboard" is the iPhone's own word.
                XCTAssertFalse(all.replacingOccurrences(of: "eyboard", with: "").contains(bad), "\(state): \(bad)")
            }
            XCTAssertLessThanOrEqual(row.text.count, 150, "\(state)")
            // The button that opens Settings opens this app's page there: where the way begins elsewhere, the page says so.
            if row.button == .openAppSettings, row.text.contains("Settings app") { XCTAssertTrue(row.hint?.contains("first page") == true, "\(state)") }
        }
    }

    func testAPendantThatGoesAwayIsSaidAtOnceUnlessTheGuideAskedForIt() {
        // The cable slipped out in the middle of a stroke, which the pendant then did not take.
        XCTAssertEqual(RemoteSetup.state(before(.pair) { $0.radio = .searching; $0.wasNear = true; $0.sinceNear = 1; $0.looking = 1 }), .gone)
        var f = before(nil) { $0.radio = .searching; $0.wasNear = true; $0.sinceNear = 5; $0.looking = 5 }
        XCTAssertEqual(RemoteSetup.state(f), .finished, "a short gap")
        f.sinceNear = 6; f.looking = 6
        XCTAssertEqual(RemoteSetup.state(f), .gone)
    }

    /// Whoever did all of it once only has to listen again; what can be checked without them is checked all the same.
    func testTheSecondTimeIsShort() {
        var f = before(.pointer) { $0.quick = true }
        XCTAssertEqual(RemoteSetup.steps(f).count, 4)
        XCTAssertEqual(RemoteSetup.state(f), .pointerWaiting)
        f.pointer = .missing(opened: false)
        XCTAssertEqual(RemoteSetup.state(f), .pointerOff)
        f.pointer = .arrived
        XCTAssertEqual(RemoteSetup.state(f), .startListening)
        f.voice = .on
        XCTAssertEqual(RemoteSetup.state(f), .ready)
        f.quick = false         // "Practice again"
        XCTAssertEqual(RemoteSetup.state(f), .sayScroll)
    }

    func testTheSameFailureAgainGetsOtherAdvice() {
        XCTAssertEqual((1...6).map(RemoteSetup.advice), [nil, .replug, .toggle, .stuck, .stuck, .stuck])
    }

    func testWhyItStoppedListening() {
        XCTAssertEqual(RemoteSetup.ended("Off: speech recognition does not answer."), .noAnswer)
        XCTAssertEqual(RemoteSetup.ended("Off: another app took the microphone."), .taken)
        XCTAssertEqual(RemoteSetup.ended("Off: the microphone was lost."), .taken)
        XCTAssertEqual(RemoteSetup.ended("Off: 10 minutes without a command."), .idle)
        XCTAssertEqual(RemoteSetup.ended("Off: you said stop."), .notStarted)
        XCTAssertEqual(RemoteSetup.ended(nil), .notStarted)
    }

    func testUnpluggingThePendantWhenAskedIsNoStepBack() {
        var f = before(.pair) { $0.radio = .searching; $0.sinceNear = 20; $0.looking = 20; $0.askedToPair = 25; $0.wasNear = true }
        XCTAssertEqual(RemoteSetup.state(f), .pairFailed)
        f.sinceNear = 30
        XCTAssertEqual(RemoteSetup.state(f), .notFound)
        f.radio = .off; f.sinceNear = 1
        XCTAssertEqual(RemoteSetup.state(f), .bluetoothOff, "Bluetooth switched off is said at once")
    }

    func testALostPartGoesBackToItsStepAndOnlyThat() {
        var f = before(nil)
        f.voice = .notStarted   // 10 minutes without a command
        XCTAssertEqual(RemoteSetup.state(f), .startListening)
        f.voice = .on           // what was proven before stays proven
        XCTAssertEqual(RemoteSetup.state(f), .finished)
        f.paired = false; f.pairAnswer = .silent
        XCTAssertEqual(RemoteSetup.state(f), .pairReplug)
    }

    func testOneSentenceServesListeningAndThePage() {
        var f = before(.listen) { $0.voice = .on; $0.waitingForWords = 1 }
        f.heard = true; f.moving = true
        XCTAssertEqual(RemoteSetup.state(f), .pageMoving)
        f.moving = false; f.pageMoved = true
        XCTAssertEqual(RemoteSetup.state(f), .sayHome)
    }

    func testTwoClicks() {
        typealias P = RemoteSetup.PointerCheck
        func t(_ x: Double, _ y: Double, _ at: Double) -> P.Touch { P.Touch(x: x, y: y, at: at) }
        let clicks = [P.Click(sent: 1, answered: 1.2), P.Click(sent: 2.5, answered: 2.7)]
        XCTAssertEqual(P.verdict([t(60, 200, 1.1), t(150, 201, 2.6)], clicks), .arrived)
        XCTAssertEqual(P.verdict([t(60, 200, 1.9), t(150, 201, 3.5)], clicks), .arrived, "up to 0.8 s after the answer")
        XCTAssertEqual(P.verdict([], clicks), .nothing)
        XCTAssertEqual(P.verdict([t(60, 200, 1.1)], clicks), .nothing, "one click went into AssistiveTouch's own button")
        XCTAssertEqual(P.verdict([t(60, 200, 0.5), t(150, 200, 2.6)], clicks), .touched, "before the click was sent")
        XCTAssertEqual(P.verdict([t(60, 200, 1.1), t(150, 200, 2.6), t(300, 400, 2.2)], clicks), .touched, "a finger in between")
        XCTAssertEqual(P.verdict([t(60, 200, 1.1), t(62, 200, 2.6)], clicks), .touched, "the same place twice: a finger")
        XCTAssertEqual(P.verdict([t(150, 200, 1.1), t(60, 200, 2.6)], clicks), .touched, "to the left")
        XCTAssertEqual(P.verdict([t(60, 200, 1.1), t(150, 300, 2.6)], clicks), .touched, "not level")
        XCTAssertEqual(P.verdict([t(60, 200, 1.1), t(150, 200, 2.6)], [clicks[0]]), .nothing, "stopped before the second")
        XCTAssertEqual(P.tries.count, 2)
        XCTAssertNotEqual(P.tries[0], P.tries[1])
    }

    /// A pretend pendant whose pointer moves `k` points a step: the clicks land inside the smallest iPhone screen and
    /// pass the rule. The size of a real step is unknown, about 0.9 points by the home stroke's comment.
    func testTheClicksLandOnTheScreen() {
        typealias P = RemoteSetup.PointerCheck
        for k in [0.4, 0.9, 1.5] {
            for one in P.tries {
                var x = 200.0, y = 300.0, touches: [P.Touch] = [], clicks: [P.Click] = [], now = 0.0
                for part in [one.first, one.second] {
                    for wire in part {
                        let w = wire.split(separator: " ")
                        if w[0] == "home" { x = 0; y = 0 } else { x += Double(w[1])! * k; y += Double(w[2])! * k }
                    }
                    clicks.append(P.Click(sent: now, answered: now + 0.1))
                    touches.append(P.Touch(x: x, y: y, at: now + 0.05))
                    now += 2
                    XCTAssertTrue(x < 375 && y < 667, "\(k): \(x), \(y)")
                }
                XCTAssertEqual(P.verdict(touches, clicks), .arrived)
            }
        }
    }

    func testPageAndHome() {
        XCTAssertFalse(RemoteSetup.pageMoved(from: 50, to: 149))
        XCTAssertTrue(RemoteSetup.pageMoved(from: 50, to: 150))
        XCTAssertFalse(RemoteSetup.pageMoved(from: 500, to: 0))
        XCTAssertTrue(RemoteSetup.wentHome(stroke: 10, left: 9.5), "the app is gone before the pendant's last answer")
        XCTAssertTrue(RemoteSetup.wentHome(stroke: 10, left: 11.4))
        XCTAssertFalse(RemoteSetup.wentHome(stroke: 10, left: 12), "a swipe by hand, when nothing had happened")
        XCTAssertFalse(RemoteSetup.wentHome(stroke: 10, left: 8))
        XCTAssertFalse(RemoteSetup.wentHome(stroke: 10, left: nil))
        XCTAssertFalse(RemoteSetup.wentHome(stroke: nil, left: 10))
    }

    func testAFingerOnThePracticePageProvesNothing() {
        let stroke = RemoteSetup.PointerCheck.Click(sent: 10, answered: 10.4)
        func v(_ moved: Bool, _ touches: [Double]) -> RemoteSetup.PageVerdict { RemoteSetup.pageVerdict(moved: moved, touches: touches, stroke: stroke) }
        XCTAssertEqual(v(true, [10.2]), .moved)
        XCTAssertEqual(v(true, []), .moved, "a finger is always a touch")
        XCTAssertEqual(v(false, [10.2]), .still)
        XCTAssertEqual(v(false, []), .still)
        XCTAssertEqual(v(true, [9.8]), .touched, "before the stroke")
        XCTAssertEqual(v(true, [12]), .touched, "nothing moved, so the thumb pushes")
        XCTAssertEqual(v(true, [10.2, 10.6]), .touched, "both")
        XCTAssertEqual(v(false, [12]), .touched)
    }

    func testAProofGetsOld() {
        func fresh(_ now: Double, left: Double? = nil, stroke: Double? = nil) -> Bool { RemoteSetup.isFresh(proof: 100, now: now, left: left, homeStroke: stroke) }
        XCTAssertFalse(RemoteSetup.isFresh(proof: nil, now: 5, left: nil, homeStroke: nil))
        XCTAssertTrue(fresh(219, left: 50))
        XCTAssertFalse(fresh(220))
        XCTAssertFalse(fresh(130, left: 110), "in Settings since then: AssistiveTouch may be off")
        XCTAssertTrue(fresh(130, left: 100.8, stroke: 100), "the pendant's own way home")
        XCTAssertFalse(fresh(130, left: 120, stroke: 100))
    }

    func testHardwareRow() {
        typealias B = RemoteSetup.Badge
        var g = RemoteSetup.Glance()
        g.pointerFresh = true; g.pendantHere = true; g.listening = true
        XCTAssertEqual(RemoteSetup.badge(g).text, "Set up", "nothing is missing before the guide was finished once")
        g.everFinished = true
        XCTAssertEqual(RemoteSetup.badge(g), B(text: "Works", works: true))
        g.pointerFresh = false
        XCTAssertEqual(RemoteSetup.badge(g), B(text: "Listening"), "an old proof is not green")
        g.pointerFresh = true
        g.listening = false
        XCTAssertEqual(RemoteSetup.badge(g), B(text: "Off", line: "Remote is not listening.", starts: true))
        g.voiceBuild = false
        XCTAssertTrue(RemoteSetup.badge(g).works)
        g.pointerFresh = false
        XCTAssertEqual(RemoteSetup.badge(g), B(text: "Tap to check"))
        g.pointerLost = true
        XCTAssertEqual(RemoteSetup.badge(g).text, "No pointer")
        g.unpaired = true
        XCTAssertEqual(RemoteSetup.badge(g).text, "Not paired")
        g.pendantHere = false
        XCTAssertEqual(RemoteSetup.badge(g).line, "The pendant is off or too far away.")
    }
}
