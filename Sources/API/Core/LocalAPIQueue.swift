import Foundation

extension LocalAPICore {
    /// Bounded FIFO queue for Local API requests waiting on the single-stream inference engine.
    /// Automatically skips cancelled callers and expires entries past `maxWait`.
    public struct RequestQueue<Item> {
        private struct Entry {
            let item: Item
            let enqueuedAt: TimeInterval
        }

        public let maxDepth: Int
        private var entries: [Entry] = []

        public init(maxDepth: Int) {
            self.maxDepth = max(0, maxDepth)
        }

        public var count: Int { entries.count }
        public var isEmpty: Bool { entries.isEmpty }

        /// Counts entries that are not cancelled without mutating the queue.
        public func liveCount(isCancelled: (Item) -> Bool) -> Int {
            entries.reduce(0) { $0 + (isCancelled($1.item) ? 0 : 1) }
        }

        /// Prunes cancelled entries, then appends `item` if capacity allows.
        @discardableResult
        public mutating func enqueue(
            _ item: Item,
            now: TimeInterval,
            isCancelled: (Item) -> Bool,
            onCancelled: ((Item) -> Void)? = nil
        ) -> Bool {
            var kept: [Entry] = []
            kept.reserveCapacity(entries.count)
            for entry in entries {
                if isCancelled(entry.item) {
                    onCancelled?(entry.item)
                } else {
                    kept.append(entry)
                }
            }
            entries = kept
            guard entries.count < maxDepth else { return false }
            entries.append(Entry(item: item, enqueuedAt: now))
            return true
        }

        /// Returns the oldest live, non-expired item, skipping cancelled entries and reporting expired ones.
        public mutating func popNext(
            now: TimeInterval,
            maxWait: TimeInterval,
            isCancelled: (Item) -> Bool,
            onExpired: (Item) -> Void,
            onCancelled: ((Item) -> Void)? = nil
        ) -> Item? {
            while !entries.isEmpty {
                let entry = entries.removeFirst()
                if isCancelled(entry.item) {
                    onCancelled?(entry.item)
                    continue
                }
                if now - entry.enqueuedAt >= maxWait {
                    onExpired(entry.item)
                    continue
                }
                return entry.item
            }
            return nil
        }

        /// Drops all cancelled entries and removes/reports any entries older than `maxWait`.
        public mutating func expireStale(
            now: TimeInterval,
            maxWait: TimeInterval,
            isCancelled: (Item) -> Bool,
            onExpired: (Item) -> Void,
            onCancelled: ((Item) -> Void)? = nil
        ) {
            var kept: [Entry] = []
            kept.reserveCapacity(entries.count)
            for entry in entries {
                if isCancelled(entry.item) {
                    onCancelled?(entry.item)
                    continue
                }
                if now - entry.enqueuedAt >= maxWait {
                    onExpired(entry.item)
                } else {
                    kept.append(entry)
                }
            }
            entries = kept
        }

        /// Removes and returns all remaining entries (for server shutdown).
        public mutating func drainAll() -> [Item] {
            let items = entries.map(\.item)
            entries.removeAll()
            return items
        }
    }
}
