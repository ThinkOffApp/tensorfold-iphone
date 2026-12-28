import Foundation

/// A small model that thinks although thinking is off. LFM3-1.7B wrote an answer, then "</think>", then the answer
/// again, and all of it was shown (Android tester, 23 Dec 2026). Liquid AI's model card says that switching the
/// thinking off "can be inconsistent". Used for the plain models only: a Qwen4 answer that explains the tag stays
/// whole. The same rules are in the Android app's Thoughts.java.
public enum Thoughts {
    private static let open = "<think>", close = "</think>"

    /// What the screen shows: only what comes after the thinking. All of it, without the tags, when nothing does.
    public static func answer(_ reply: String, finished: Bool) -> String {
        let t = whole(reply, finished: finished)
        if let end = t.range(of: close, options: .backwards) {
            let rest = t[end.upperBound...].replacingOccurrences(of: open, with: "")
            if let first = rest.firstIndex(where: { !$0.isWhitespace }) { return String(rest[first...]) }
        } else if !finished, t.drop(while: \.isWhitespace).hasPrefix(open) {
            return ""   // still thinking
        }
        return flow(t, finished: true).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the voice reads: every word, never a tag. It only grows while the reply comes in, because the voice cannot
    /// take back what it has said.
    public static func flow(_ reply: String, finished: Bool) -> String {
        whole(reply, finished: finished).replacingOccurrences(of: open, with: "").replacingOccurrences(of: close, with: "\n")
    }

    /// The reply without a tag that is only half written at its end.
    private static func whole(_ reply: String, finished: Bool) -> String {
        guard !finished, let at = reply.lastIndex(of: "<") else { return reply }
        let tail = String(reply[at...])
        let half = tail != open && tail != close && (open.hasPrefix(tail) || close.hasPrefix(tail))
        return half ? String(reply[..<at]) : reply
    }

    /// `answer` for a reader that cannot take back what it was sent (a Local API caller): each piece gives the text to
    /// send now. When the thinking turns out to have been sent as the answer, the real answer starts on a new line.
    public struct Growth {
        private var reply = "", sent: [UInt8] = []

        public init() {}

        public mutating func add(_ piece: String) -> String {
            reply += piece
            return grow(finished: false)
        }

        /// What is left to send when the reply is over.
        public mutating func end() -> String { grow(finished: true) }

        private mutating func grow(finished: Bool) -> String {
            // The thinking has just ended: wait for the words after it, which show whether it was thinking.
            if !finished, let end = reply.range(of: close, options: .backwards), reply[end.upperBound...].allSatisfy(\.isWhitespace) { return "" }
            let now = Array(answer(reply, finished: finished).utf8)
            if sent.starts(with: now) { return "" }
            let more = now.starts(with: sent) ? String(decoding: now[sent.count...], as: UTF8.self)
                : "\n" + String(decoding: now, as: UTF8.self)
            sent = now
            return more
        }
    }
}
