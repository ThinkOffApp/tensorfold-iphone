import Foundation

/// What stays in the message box when a message was posted while the person already wrote on.
public enum RoomDraft {
    /// "Hello are you there" after "Hello" was posted: "are you there". Words that were changed stay whole.
    public static func rest(of draft: String, after posted: String) -> String {
        let now = draft.drop(while: \.isWhitespace)
        guard !posted.isEmpty, now.hasPrefix(posted) else { return draft }
        let rest = now.dropFirst(posted.count)
        guard rest.first?.isWhitespace ?? true else { return draft }
        return String(rest.drop(while: \.isWhitespace))
    }
}
