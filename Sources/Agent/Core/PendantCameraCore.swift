import Foundation

/// The pendant's live pictures: chunks put together into JPEGs, what the board's answers mean, and the page's one line of
/// state. Pictures stay in memory; nothing here keeps, sends or logs one.
public enum PendantCameraCore {
    public static let videoUUID = "6E400001-A9E8-4B1B-9C39-6D6F8A3C0004"
    /// The board stops the pictures 8 s after the last `cam ka`.
    public static let keepAliveSeconds = 2.0
    /// How long the board may be away while it restarts into its camera mode (2 to 6 s as a rule).
    public static let reconnectSeconds = 20.0
    /// No picture for this long while the pendant is connected: it stopped.
    public static let stalledSeconds = 8.0

    /// What the board said to `cam on`.
    public enum Answer: Equatable, Sendable {
        case on, restarting, noCamera, oldSoftware, unclear
    }

    public static func answer(_ reply: PendantHIDCore.Reply) -> Answer {
        let detail = reply.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard reply.ok else { return detail.lowercased().hasPrefix("no camera") ? .noCamera : .oldSoftware }
        if detail.lowercased().hasPrefix("restart") { return .restarting }
        let json = (try? JSONSerialization.jsonObject(with: Data(detail.utf8))) as? [String: Any]
        switch json?["cam"] as? String {
        case "on": return .on
        case "none": return .noCamera
        default: return .unclear
        }
    }

    public enum Phase: Equatable, Sendable {
        case idle, looking, switching, live, oldSoftware, noCamera, stopped
        /// Bluetooth is off or not allowed, in the words of the pendant page.
        case bluetooth(String)

        public var running: Bool { self == .looking || self == .switching || self == .live }

        public var line: String {
            switch self {
            case .idle: return ""
            case .looking: return "Looking for the pendant…"
            case .switching: return "The pendant is switching to its camera (a few seconds)…"
            case .live: return "Live"
            case .oldSoftware: return "The pendant's camera needs new software on the pendant"
            case .noCamera: return "No camera found on this pendant"
            case .stopped: return "The picture stopped. Tap Start to try again."
            case .bluetooth(let text): return text
            }
        }
    }

    /// Chunks (`[seq u16 LE][flags u8][payload]`) into whole pictures. A picture with a hole in it is dropped, never shown.
    public struct Assembler: Sendable {
        public struct Picture: Equatable, Sendable {
            /// The board's clock, milliseconds.
            public let boardMs: UInt32
            public let jpeg: Data
        }

        public static let maxBytes = 200_000
        private static let start: UInt8 = 1, end: UInt8 = 2, known: UInt8 = 7

        /// Whole pictures, pictures begun and dropped, and chunks that never came.
        public private(set) var pictures = 0
        public private(set) var dropped = 0
        public private(set) var missedChunks = 0

        private var lastSeq: UInt16?
        private var boardMs: UInt32 = 0
        /// The picture so far; nil while waiting for the next START.
        private var jpeg: Data?

        public init() {}

        public mutating func add(_ chunk: Data) -> Picture? {
            guard chunk.count >= 3 else { return nil }
            let at = chunk.startIndex
            let flags = chunk[at + 2]
            // The microphone and test filler share this characteristic; sound counts its own seq.
            guard flags & ~Self.known == 0 else { return nil }
            let seq = UInt16(chunk[at]) | UInt16(chunk[at + 1]) << 8
            if let last = lastSeq, seq != last &+ 1 {
                missedChunks += Int(seq &- last &- 1)
                drop()
            }
            lastSeq = seq

            var payload = chunk[(at + 3)...]
            if flags & Self.start != 0 {
                drop()
                guard payload.count >= 4 else { dropped += 1; return nil }
                boardMs = payload.prefix(4).reversed().reduce(0) { $0 << 8 | UInt32($1) }
                payload = payload.dropFirst(4)
                jpeg = Data()
            }
            guard jpeg != nil else { return nil }
            jpeg?.append(payload)
            guard let whole = jpeg, whole.count <= Self.maxBytes else { drop(); return nil }
            guard flags & Self.end != 0 else { return nil }
            guard whole.count >= 4, whole.starts(with: [0xFF, 0xD8]), whole.suffix(2).elementsEqual([0xFF, 0xD9]) else {
                drop()
                return nil
            }
            jpeg = nil
            pictures += 1
            return Picture(boardMs: boardMs, jpeg: whole)
        }

        private mutating func drop() {
            if jpeg != nil { dropped += 1 }
            jpeg = nil
        }
    }

    /// Pictures a second over the last three seconds.
    public struct Rate: Sendable {
        private var times: [TimeInterval] = []
        private static let window = 3.0

        public init() {}

        public mutating func add(at now: TimeInterval) { times.append(now) }

        public mutating func perSecond(at now: TimeInterval) -> Double {
            times.removeAll { now - $0 > Self.window }
            guard let first = times.first, times.count > 1 else { return 0 }
            return Double(times.count - 1) / max(now - first, 0.001)
        }
    }

    #if DEBUG
    /// A JPEG as the board sends it, for the tests and the demo.
    static func chunks(_ jpeg: Data, seq: inout UInt16, boardMs: UInt32, size: Int = 238) -> [Data] {
        let body = Data([0, 8, 16, 24].map { UInt8(truncatingIfNeeded: boardMs >> $0) }) + jpeg
        return stride(from: 0, to: body.count, by: size).map { from in
            let to = min(from + size, body.count)
            let flags: UInt8 = 4 | (from == 0 ? 1 : 0) | (to == body.count ? 2 : 0)
            defer { seq &+= 1 }
            return Data([UInt8(seq & 0xFF), UInt8(seq >> 8), flags]) + body[from..<to]
        }
    }
    #endif
}
