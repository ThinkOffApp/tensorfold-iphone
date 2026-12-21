import Foundation

/// Serializes a connection-ending clear against late credential writes.
final class ConnectionEpoch: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = 0
    var current: Int { lock.lock(); defer { lock.unlock() }; return generation }
    func save(ifCurrent expected: Int, _ write: () -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard generation == expected else { return false }
        write()
        return true
    }
    func end(_ clear: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        generation += 1
        clear()
    }
}
