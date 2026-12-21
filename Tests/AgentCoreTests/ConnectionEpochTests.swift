import XCTest
@testable import AgentCore

final class ConnectionEpochTests: XCTestCase {
    func testDeferredRefreshCannotRestoreDisconnectedCredentials() {
        let gate = ConnectionEpoch()
        var token: String? = "old"
        let epoch = gate.current
        let requested = DispatchSemaphore(value: 0), reply = DispatchSemaphore(value: 0)
        let finished = expectation(description: "refresh reply handled")
        DispatchQueue.global().async {
            requested.signal()
            reply.wait()
            XCTAssertFalse(gate.save(ifCurrent: epoch) { token = "late refresh" })
            finished.fulfill()
        }
        XCTAssertEqual(requested.wait(timeout: .now() + 2), .success)
        gate.end { token = nil }
        reply.signal()
        wait(for: [finished], timeout: 2)
        XCTAssertNil(token)
        XCTAssertTrue(gate.save(ifCurrent: gate.current) { token = "new connection" })
        XCTAssertEqual(token, "new connection")
    }

    func testDisconnectCannotInterleaveWithCredentialWrite() {
        let gate = ConnectionEpoch()
        var token: String? = nil
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let saved = expectation(description: "save"), ended = expectation(description: "disconnect")
        let epoch = gate.current
        DispatchQueue.global().async {
            XCTAssertTrue(gate.save(ifCurrent: epoch) {
                entered.signal(); release.wait(); token = "response"
            })
            saved.fulfill()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
        DispatchQueue.global().async { gate.end { token = nil }; ended.fulfill() }
        release.signal()
        wait(for: [saved, ended], timeout: 2)
        XCTAssertNil(token)
    }
}
