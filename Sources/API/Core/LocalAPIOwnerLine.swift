import Foundation

extension LocalAPICore {
    /// The owner of the phone goes before the line of waiting requests: while words are being typed, for a moment after
    /// each answer when a message is started but not sent, after Stop, and at once when Send was tapped during another
    /// device's answer.
    public struct OwnerLine: Sendable {
        /// Between two waiting requests when the owner does nothing.
        public static let turnYield: TimeInterval = 0.15
        /// After the last typed letter, and after an answer when a message is started: the time to tap Send.
        public static let typingHold: TimeInterval = 5
        public static let stopHold: TimeInterval = 2

        /// Send was tapped while another device was being answered: that message is next.
        public private(set) var isNext = false
        private var hasDraft = false
        private var stopped = false
        private var typingUntil = -TimeInterval.infinity
        private var stopUntil = -TimeInterval.infinity

        public init() {}

        /// The text field changed. A message that waited to be sent is being changed: it waits for Send again.
        public mutating func typed(hasText: Bool, now: TimeInterval) {
            isNext = false
            hasDraft = hasText
            typingUntil = hasText ? now + Self.typingHold : -.infinity
        }

        public mutating func sendNext() { isNext = true }
        public mutating func sentOrDropped() { isNext = false }

        /// Stop was tapped. Returns when the line may be looked at again.
        public mutating func stopTapped(now: TimeInterval) -> TimeInterval {
            stopped = true
            stopUntil = now + Self.stopHold
            return Self.stopHold
        }

        /// A turn is over and the model is free. Returns when the line may go on.
        public mutating func turnEnded(now: TimeInterval) -> TimeInterval {
            defer { stopped = false }
            if stopped { stopUntil = now + Self.stopHold }
            if hasDraft { typingUntil = now + Self.typingHold }
            return hasDraft ? Self.typingHold : stopped ? Self.stopHold : Self.turnYield
        }

        /// `talking`: a spoken conversation is going on, or the microphone was tapped.
        public func holds(now: TimeInterval, talking: Bool) -> Bool { talking || isNext || now < typingUntil || now < stopUntil }
    }

    /// What happens to the waiting requests now.
    public enum LineStep: Equatable, Sendable {
        /// Nobody is answered: the model is not there, or the phone is too hot.
        case refuse(String)
        /// Looked at again after so many seconds.
        case wait(TimeInterval)
        case answerNext
    }

    public static let notReadyMessage = "The model is not ready yet (loading or stopped)."

    /// `failed`: no model. `ready`: loaded and not answering. `tooHot`: what to say when the phone is, else nil.
    public static func lineStep(failed: Bool, ready: Bool, tooHot: String?, ownerHolds: Bool) -> LineStep {
        if failed { return .refuse(notReadyMessage) }
        // Looked at again: not every end of a turn (Group mode, calls, messages, sensor questions) says that it is over.
        guard ready else { return .wait(1) }
        if let tooHot { return .refuse(tooHot) }
        return ownerHolds ? .wait(0.5) : .answerNext
    }
}
