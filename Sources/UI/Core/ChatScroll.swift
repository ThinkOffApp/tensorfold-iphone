import Foundation

/// "scroll up" said or typed in the chat itself: the chat scrolls, with no model turn and no new line in it. Sent
/// through the pendant it scrolled up and was pulled straight back to the end by the app's own "🖱 Scroll up" line
/// (a tester, Duo, 22 Dec 2026); without a pendant it became a question to the model.
public enum ChatScroll: Equatable {
    case up, down, top, bottom

    public static func command(_ raw: String) -> ChatScroll? {
        var words = raw.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        while let w = words.first, ["please", "hey", "ok", "okay", "now", "can", "could", "you"].contains(w) { words.removeFirst() }
        while let w = words.last, ["please", "now", "thanks", "again"].contains(w) { words.removeLast() }
        switch words.joined(separator: " ") {
        case "scroll up", "scroll up a bit", "scroll up a little", "scroll up more", "scroll back up": return .up
        case "scroll", "scroll down", "scroll down a bit", "scroll down a little", "scroll down more", "scroll back down": return .down
        case "scroll to top", "scroll to the top", "scroll up to the top", "scroll all the way up": return .top
        case "scroll to bottom", "scroll to the bottom", "scroll down to the bottom", "scroll to the end",
             "scroll all the way down": return .bottom
        default: return nil
        }
    }

    /// Where the list goes: most of a screen, so the last lines read stay in view, and never past either end.
    public func target(from now: Double, screen: Double, end: Double) -> Double {
        let step = max(screen * 0.8, 1)
        let last = max(end, 0)
        switch self {
        case .up: return min(max(now - step, 0), last)
        case .down: return min(max(now + step, 0), last)
        case .top: return 0
        case .bottom: return last
        }
    }
}
