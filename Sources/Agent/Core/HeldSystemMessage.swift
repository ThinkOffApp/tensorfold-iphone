import Foundation

/// The system message the model really holds. An engine that reads it only when the model opens has that one again after
/// every reset. The app wrote a new one at each reset and took it for read: for a minute it thought the model knew the
/// time (an app open since yesterday, New chat, "dentist tomorrow": the wrong day), and it left out the page rule
/// although Canvas had been switched on after the model was opened.
public struct HeldSystemMessage {
    /// The engine's reset reads the message anew.
    public let readAgainAtReset: Bool
    public private(set) var canvasRule = false

    public init(readAgainAtReset: Bool) { self.readAgainAtReset = readAgainAtReset }

    /// The model opened with a message that has the Canvas rule, or has not.
    public mutating func opened(canvasRule: Bool) { self.canvasRule = canvasRule }

    /// Whether the model has the Canvas rule after a reset. `write` writes a new message (which also notes its time, see
    /// AgentToolsCore.systemBlock) and says whether the rule is in it; it runs only when the engine will read it.
    public mutating func afterReset(write: () -> Bool) -> Bool {
        if readAgainAtReset { canvasRule = write() }
        return canvasRule
    }
}
