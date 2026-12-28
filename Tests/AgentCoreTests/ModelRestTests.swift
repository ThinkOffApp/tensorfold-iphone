import XCTest
@testable import AgentCore

final class ModelRestTests: XCTestCase {
    private func facts(_ change: (inout ModelRest.Facts) -> Void = { _ in }) -> ModelRest.Facts {
        var f = ModelRest.Facts()
        f.remoteOn = true; f.behind = true; f.loaded = true; f.secondsBehind = 10
        change(&f)
        return f
    }

    func testTheModelIsLetGoBehindOtherApps() {
        XCTAssertEqual(ModelRest.decide(facts()), .free)
        XCTAssertEqual(ModelRest.decide(facts { $0.secondsBehind = 4 }), .free)
        XCTAssertEqual(ModelRest.decide(facts { $0.secondsBehind = 3.9 }), .wait("just left"))
        XCTAssertTrue((3.0...5.0).contains(ModelRest.delay))
    }

    func testNothingChangesWithoutTheRemoteOrInFront() {
        XCTAssertEqual(ModelRest.decide(ModelRest.Facts()), .done)
        XCTAssertEqual(ModelRest.decide(facts { $0.remoteOn = false }), .done)
        XCTAssertEqual(ModelRest.decide(facts { $0.behind = false }), .done)
        XCTAssertEqual(ModelRest.decide(facts { $0.loaded = false }), .done)
    }

    func testWhatNeedsTheModelKeepsIt() {
        XCTAssertEqual(ModelRest.decide(facts { $0.busy = true }), .wait("busy"))
        XCTAssertEqual(ModelRest.decide(facts { $0.busy = true; $0.loaded = false }), .wait("busy"))   // it loads just now
        XCTAssertEqual(ModelRest.decide(facts { $0.localAPI = true }), .wait("Local API"))
        XCTAssertEqual(ModelRest.decide(facts { $0.groupMode = true }), .wait("Group mode"))
        XCTAssertEqual(ModelRest.decide(facts { $0.phoneCall = true }), .wait("phone call"))
        XCTAssertEqual(ModelRest.decide(facts { $0.voiceLoading = true }), .wait("voice loads"))
    }

    func testBackAfterTheModelIsGone() {
        var t = ModelRest.Turnstile()
        XCTAssertFalse(t.back())                                   // nothing was let go: nothing to load
        t.letGo()
        XCTAssertFalse(t.gone(inFront: false))
        XCTAssertFalse(t.mayLoad(inFront: false, remoteOn: true))  // never behind another app
        XCTAssertTrue(t.back())
        XCTAssertTrue(t.mayLoad(inFront: true, remoteOn: true))
        XCTAssertFalse(t.resting)
        XCTAssertFalse(t.back())                                   // one load only
    }

    func testBackWhileTheModelIsBeingLetGo() {
        var t = ModelRest.Turnstile()
        t.letGo()
        XCTAssertFalse(t.back())                                   // its memory is still taken
        XCTAssertFalse(t.mayLoad(inFront: true, remoteOn: true))   // nor by another way to load
        XCTAssertTrue(t.gone(inFront: true))
        XCTAssertTrue(t.mayLoad(inFront: true, remoteOn: true))
    }

    func testBackAndAwayAgainWhileItIsBeingLetGo() {
        var t = ModelRest.Turnstile()
        t.letGo()
        XCTAssertFalse(t.back())
        XCTAssertFalse(t.gone(inFront: false))
        XCTAssertTrue(t.back())
        XCTAssertTrue(t.mayLoad(inFront: true, remoteOn: false))   // the remote was switched off meanwhile
    }

    func testALoadWantedBehindAnotherAppWaits() {
        var t = ModelRest.Turnstile()
        XCTAssertFalse(t.mayLoad(inFront: false, remoteOn: true))  // the board was lost: the chat reloads for it
        XCTAssertTrue(t.back())
        XCTAssertTrue(t.mayLoad(inFront: true, remoteOn: true))
        // Without the remote nothing is held back.
        var plain = ModelRest.Turnstile()
        XCTAssertTrue(plain.mayLoad(inFront: false, remoteOn: false))
        XCTAssertTrue(plain.mayLoad(inFront: true, remoteOn: false))
        XCTAssertFalse(plain.back())
    }

    /// Work queued for an engine that closes next must not hold up the closing until the app is back.
    func testTheClosingOfAnEngineIsNotHeldUpByItsQueuedWork() {
        final class Engine {}
        let closing = ModelRest.Closing(), old = Engine(), new = Engine(), queue = DispatchQueue(label: "engine")
        let closed = expectation(description: "closed")
        queue.async { while !closing.contains(old) { usleep(1000) } }   // as ChatSession waits behind another app
        closing.begin(old)
        queue.async { closing.end(old); closed.fulfill() }
        wait(for: [closed], timeout: 5)
        XCTAssertFalse(closing.contains(old))
        closing.begin(old)
        XCTAssertFalse(closing.contains(new))
    }

    func testTheVoiceLoadsInFrontOnly() {
        var v = ModelRest.VoiceLoad()
        XCTAssertFalse(v.mayStart(inFront: false))              // the chat model got ready behind another app
        XCTAssertFalse(v.mayStartAgain(inFront: false, modelReady: true))
        XCTAssertFalse(v.mayStartAgain(inFront: true, modelReady: false))   // the chat model loads first
        XCTAssertTrue(v.mayStartAgain(inFront: true, modelReady: true))
        XCTAssertTrue(v.mayStart(inFront: true))
        XCTAssertFalse(v.waiting)
        XCTAssertFalse(v.ended(ok: true, appWasLeft: false))
        XCTAssertFalse(v.mayStartAgain(inFront: true, modelReady: true))
    }

    func testAVoiceLoadStoppedByLeavingIsTriedAgain() {
        var v = ModelRest.VoiceLoad()
        XCTAssertTrue(v.mayStart(inFront: true))
        XCTAssertFalse(v.ended(ok: false, appWasLeft: true))
        XCTAssertTrue(v.stopped)
        XCTAssertTrue(v.mayStartAgain(inFront: true, modelReady: true))
        XCTAssertTrue(v.mayStart(inFront: true))
        XCTAssertTrue(v.ended(ok: false, appWasLeft: false))    // now it failed by itself: not again
        XCTAssertFalse(v.mayStartAgain(inFront: true, modelReady: true))
        // Left near the end, and it was ready all the same.
        XCTAssertFalse(v.ended(ok: true, appWasLeft: true))
        XCTAssertFalse(v.waiting)
    }
}
