import XCTest
@testable import LocalAPICore

final class LocalAPIQueueTests: XCTestCase {
    private final class MockItem {
        let id: String
        var cancelled = false
        init(_ id: String) { self.id = id }
    }

    func testFIFOOrdering() {
        var queue = LocalAPICore.RequestQueue<MockItem>(maxDepth: 4)
        let a = MockItem("a"), b = MockItem("b"), c = MockItem("c")
        XCTAssertTrue(queue.enqueue(a, now: 0, isCancelled: { $0.cancelled }))
        XCTAssertTrue(queue.enqueue(b, now: 1, isCancelled: { $0.cancelled }))
        XCTAssertTrue(queue.enqueue(c, now: 2, isCancelled: { $0.cancelled }))
        XCTAssertEqual(queue.count, 3)

        var expired: [String] = []
        XCTAssertEqual(queue.popNext(now: 3, maxWait: 60, isCancelled: { $0.cancelled }, onExpired: { expired.append($0.id) })?.id, "a")
        XCTAssertEqual(queue.popNext(now: 3, maxWait: 60, isCancelled: { $0.cancelled }, onExpired: { expired.append($0.id) })?.id, "b")
        XCTAssertEqual(queue.popNext(now: 3, maxWait: 60, isCancelled: { $0.cancelled }, onExpired: { expired.append($0.id) })?.id, "c")
        XCTAssertNil(queue.popNext(now: 3, maxWait: 60, isCancelled: { $0.cancelled }, onExpired: { expired.append($0.id) }))
        XCTAssertTrue(expired.isEmpty)
        XCTAssertEqual(queue.count, 0)
    }

    func testCancelledEntriesAreSkippedAndPrunedBeforeCapacityCheck() {
        var queue = LocalAPICore.RequestQueue<MockItem>(maxDepth: 2)
        let a = MockItem("a"), b = MockItem("b"), c = MockItem("c")
        XCTAssertTrue(queue.enqueue(a, now: 0, isCancelled: { $0.cancelled }))
        XCTAssertTrue(queue.enqueue(b, now: 1, isCancelled: { $0.cancelled }))
        // Capacity full with two live entries.
        XCTAssertFalse(queue.enqueue(c, now: 2, isCancelled: { $0.cancelled }))

        // Once 'a' disconnects, enqueue prunes it and admits 'c'.
        a.cancelled = true
        XCTAssertTrue(queue.enqueue(c, now: 3, isCancelled: { $0.cancelled }))
        XCTAssertEqual(queue.count, 2)

        // Cancel 'b' before popping: popNext silently skips 'b' and returns 'c'.
        b.cancelled = true
        var expired: [String] = []
        XCTAssertEqual(queue.popNext(now: 4, maxWait: 60, isCancelled: { $0.cancelled }, onExpired: { expired.append($0.id) })?.id, "c")
        XCTAssertTrue(expired.isEmpty)
        XCTAssertEqual(queue.count, 0)
    }

    func testBoundedCapacityRejectsThirdLiveItemUntilPopped() {
        var queue = LocalAPICore.RequestQueue<MockItem>(maxDepth: 2)
        let a = MockItem("a"), b = MockItem("b"), c = MockItem("c")
        XCTAssertTrue(queue.enqueue(a, now: 0, isCancelled: { $0.cancelled }))
        XCTAssertTrue(queue.enqueue(b, now: 0, isCancelled: { $0.cancelled }))
        XCTAssertFalse(queue.enqueue(c, now: 0, isCancelled: { $0.cancelled }))

        var expired: [String] = []
        XCTAssertEqual(queue.popNext(now: 1, maxWait: 60, isCancelled: { $0.cancelled }, onExpired: { expired.append($0.id) })?.id, "a")
        XCTAssertTrue(queue.enqueue(c, now: 1, isCancelled: { $0.cancelled }))
        XCTAssertEqual(queue.count, 2)
        XCTAssertTrue(expired.isEmpty)
    }

    func testWaitTimeoutExpiresStaleItems() {
        var queue = LocalAPICore.RequestQueue<MockItem>(maxDepth: 4)
        let a = MockItem("a"), b = MockItem("b"), c = MockItem("c"), d = MockItem("d")
        XCTAssertTrue(queue.enqueue(a, now: 10, isCancelled: { $0.cancelled }))
        XCTAssertTrue(queue.enqueue(b, now: 20, isCancelled: { $0.cancelled }))
        XCTAssertTrue(queue.enqueue(c, now: 50, isCancelled: { $0.cancelled }))
        XCTAssertTrue(queue.enqueue(d, now: 60, isCancelled: { $0.cancelled }))

        // Cancel 'b' before timeout: expireStale drops it silently without calling onExpired.
        b.cancelled = true
        var expired: [String] = []
        queue.expireStale(now: 70, maxWait: 60, isCancelled: { $0.cancelled }, onExpired: { expired.append($0.id) })
        XCTAssertEqual(expired, ["a"])
        XCTAssertEqual(queue.count, 2)

        // Advance time so 'c' expires during popNext; 'd' is returned.
        let next = queue.popNext(now: 110, maxWait: 60, isCancelled: { $0.cancelled }, onExpired: { expired.append($0.id) })
        XCTAssertEqual(next?.id, "d")
        XCTAssertEqual(expired, ["a", "c"])
        XCTAssertEqual(queue.count, 0)
    }

    func testOnCancelledAndLiveCount() {
        var queue = LocalAPICore.RequestQueue<MockItem>(maxDepth: 2)
        let a = MockItem("a"), b = MockItem("b"), c = MockItem("c")
        var cancelled: [String] = []
        XCTAssertTrue(queue.enqueue(a, now: 0, isCancelled: { $0.cancelled }, onCancelled: { cancelled.append($0.id) }))
        XCTAssertTrue(queue.enqueue(b, now: 0, isCancelled: { $0.cancelled }, onCancelled: { cancelled.append($0.id) }))
        a.cancelled = true
        XCTAssertEqual(queue.liveCount(isCancelled: { $0.cancelled }), 1)
        XCTAssertEqual(queue.count, 2) // read-only
        XCTAssertTrue(queue.enqueue(c, now: 1, isCancelled: { $0.cancelled }, onCancelled: { cancelled.append($0.id) }))
        XCTAssertEqual(cancelled, ["a"])

        b.cancelled = true
        let popped = queue.popNext(
            now: 2,
            maxWait: 60,
            isCancelled: { $0.cancelled },
            onExpired: { _ in XCTFail("Should not expire") },
            onCancelled: { cancelled.append($0.id) }
        )
        XCTAssertEqual(popped?.id, "c")
        XCTAssertEqual(cancelled, ["a", "b"])
    }
}
