import Foundation

/// Lets an answer flow onto the screen at an even pace. The engine finishes several tokens in one step and they arrive
/// together; shown as they arrive, the text jumps. The pace follows how much is waiting, so the screen stays about
/// `lag` behind a steady writer and never falls further back; once the answer is complete the rest follows at once.
/// The same numbers are in the Android app's TextPacer.java.
public struct TextPacer {
    public static let lag = 0.3, smoothing = 0.1, endLag = 0.08
    /// More than this waiting is not writing but a text that was already there: shown as it is.
    public static let jump = 600.0

    public private(set) var shown = 0.0
    private var speed = 0.0

    public init() {}

    /// How many characters to show, `dt` seconds after the last call, when `target` have arrived.
    public mutating func step(target: Int, dt: Double, done: Bool) -> Int {
        let goal = Double(target)
        let waiting = goal - shown
        if waiting <= 0 || waiting > Self.jump {
            shown = goal
            if waiting < 0 { speed = 0 }
            return target
        }
        // After a pause of the app itself one step is still one step.
        let t = min(max(dt, 0), 0.1)
        if done {
            speed = max(speed, waiting / Self.endLag)
        } else {
            speed += (waiting / Self.lag - speed) * min(1, t / Self.smoothing)
        }
        // The first character at once: the wait for an answer must not look longer than it is.
        shown = min(goal, max(shown + speed * t, 1))
        if done && goal - shown < 1 { shown = goal }
        return Int(shown)
    }

    /// Seconds between two steps: a long answer takes longer to lay out, so it moves in fewer, larger steps.
    public static func interval(length: Int) -> Double {
        length < 1500 ? 1.0 / 30 : length < 4000 ? 1.0 / 20 : 1.0 / 10
    }
}
