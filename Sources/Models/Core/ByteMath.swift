import Foundation

/// A run of bytes of one file.
public struct ByteRange: Hashable, Sendable, Comparable {
    public var offset: Int64
    public var length: Int64

    public init(offset: Int64, length: Int64) {
        self.offset = offset
        self.length = length
    }

    public var end: Int64 { offset + length }

    /// The value of an HTTP Range header asking for exactly this run.
    public var httpRange: String { "bytes=\(offset)-\(end - 1)" }

    public static func < (a: ByteRange, b: ByteRange) -> Bool {
        a.offset != b.offset ? a.offset < b.offset : a.length < b.length
    }
}

/// Resume arithmetic. A file is fetched in pieces; what is on disk decides what is still asked for.
public enum SegmentPlanner {
    /// The runs still to request for one file.
    /// - `partSize`: bytes already joined at the start of the file.
    /// - `held`: pieces that are on disk but not joined yet, or being fetched right now.
    /// - `segmentBytes`: the largest piece to ask for in one request.
    public static func missing(fileSize: Int64, partSize: Int64, held: [ByteRange], segmentBytes: Int64) -> [ByteRange] {
        guard fileSize > 0, partSize < fileSize else { return [] }
        let step = max(1, segmentBytes)
        var out: [ByteRange] = []
        var at = max(0, partSize)
        func fill(upTo limit: Int64) {
            while at < limit {
                let n = min(step, limit - at)
                out.append(ByteRange(offset: at, length: n))
                at += n
            }
        }
        for piece in held.sorted() where piece.length > 0 && piece.end > at {
            fill(upTo: min(piece.offset, fileSize))
            at = max(at, min(piece.end, fileSize))
        }
        fill(upTo: fileSize)
        return out
    }
}

/// A parsed `Content-Range: bytes 100-199/1234` header.
public struct ContentRange: Equatable, Sendable {
    public var first: Int64
    public var last: Int64
    public var total: Int64?

    public static func parse(_ header: String?) -> ContentRange? {
        guard let header else { return nil }
        let text = header.trimmingCharacters(in: .whitespaces)
        guard text.lowercased().hasPrefix("bytes") else { return nil }
        let rest = text.dropFirst(5).trimmingCharacters(in: .whitespaces)
        let halves = rest.split(separator: "/", omittingEmptySubsequences: false)
        guard halves.count == 2 else { return nil }
        let ends = halves[0].split(separator: "-", omittingEmptySubsequences: false)
        guard ends.count == 2, let first = Int64(ends[0]), let last = Int64(ends[1]), first >= 0, last >= first else {
            return nil
        }
        let totalText = halves[1].trimmingCharacters(in: .whitespaces)
        if totalText == "*" { return ContentRange(first: first, last: last, total: nil) }
        guard let total = Int64(totalText), total > last else { return nil }
        return ContentRange(first: first, last: last, total: total)
    }
}

/// What one finished request means for the file it belongs to.
public enum SegmentOutcome: Equatable, Sendable {
    /// The body is this run of the file.
    case segment(ByteRange)
    /// The server sent the whole file (it ignored the Range header, or the run asked for was the whole file).
    case wholeFile
    /// Not usable; ask again.
    case retry(String)
    /// Asking again will not help.
    case fatal(String)

    public static func decide(status: Int, contentRange: String?, bodyBytes: Int64, requested: ByteRange, fileSize: Int64) -> SegmentOutcome {
        switch status {
        case 206:
            guard let range = ContentRange.parse(contentRange) else { return .retry("the server sent an unclear answer") }
            if let total = range.total, total != fileSize {
                return .fatal("the file on the server has a different size than expected")
            }
            guard range.first == requested.offset, range.last < fileSize else {
                return .retry("the server sent a different part than asked for")
            }
            let length = range.last - range.first + 1
            guard bodyBytes == length, length <= requested.length else { return .retry("a part arrived incomplete") }
            return .segment(ByteRange(offset: range.first, length: length))
        case 200:
            if bodyBytes == fileSize { return .wholeFile }
            return .retry("a file arrived incomplete")
        case 401, 403:
            return .fatal("the server refused the download")
        case 404, 410:
            return .fatal("the file was not found on the server")
        case 408, 416, 425, 429, 500...599:
            return .retry("the server answered with error \(status)")
        default:
            return .fatal("the server answered with error \(status)")
        }
    }
}

/// The free-space decision made before a download starts.
public enum SpaceDecision: Equatable, Sendable {
    case fits(needed: Int64, free: Int64)
    case tooSmall(needed: Int64, free: Int64)
    /// The system did not say how much is free; the download is allowed and may stop later if the disk fills.
    case unknown(needed: Int64)

    /// 2 GiB on top of the model: room for the pieces in flight, the copies, and for the phone itself.
    public static let defaultMargin: Int64 = 2 << 30

    public static func decide(bytesOnDisk total: Int64, alreadyThere: Int64, margin: Int64, free: Int64?) -> SpaceDecision {
        let needed = max(0, total - max(0, alreadyThere)) + max(0, margin)
        guard let free else { return .unknown(needed: needed) }
        return free >= needed ? .fits(needed: needed, free: free) : .tooSmall(needed: needed, free: free)
    }

    public var allowsStart: Bool {
        if case .tooSmall = self { return false }
        return true
    }
}

/// Download speed from the last half minute, for the time-left line.
public struct RateEstimator: Sendable {
    private var samples: [(time: Double, bytes: Int64)] = []
    public var window: Double = 30
    public var minimumSpan: Double = 3

    public init() {}

    public mutating func reset() { samples.removeAll() }

    public mutating func add(bytes: Int64, at time: Double) {
        if let last = samples.last, bytes < last.bytes { samples.removeAll() }
        samples.append((time, bytes))
        while let first = samples.first, time - first.time > window, samples.count > 2 { samples.removeFirst() }
    }

    public var bytesPerSecond: Double? {
        guard let first = samples.first, let last = samples.last, last.time - first.time >= minimumSpan else { return nil }
        return Double(last.bytes - first.bytes) / (last.time - first.time)
    }

    public func secondsLeft(remaining: Int64) -> Double? {
        guard let rate = bytesPerSecond, rate > 1 else { return nil }
        return Double(max(0, remaining)) / rate
    }
}

/// Sizes and durations in plain words.
public enum PlainFormat {
    public static func bytes(_ n: Int64) -> String {
        let value = Double(max(0, n))
        if value >= 999_500_000 { return String(format: "%.1f GB", value / 1e9) }
        if value >= 999_500 { return String(format: "%.0f MB", value / 1e6) }
        if value >= 1000 { return String(format: "%.0f KB", value / 1e3) }
        return "\(max(0, n)) bytes"
    }

    public static func timeLeft(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite else { return "Working out the time left" }
        if seconds < 60 { return "Less than a minute left" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "About \(minutes) min left" }
        let hours = minutes / 60, rest = (minutes % 60) / 5 * 5
        if hours >= 24 { return "More than a day left" }
        return rest == 0 ? "About \(hours) h left" : "About \(hours) h \(rest) min left"
    }
}
