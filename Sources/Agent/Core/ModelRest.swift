import Foundation

/// Voice Remote works for minutes behind other apps, and the chat model it does not need takes about 7 GB meanwhile:
/// iOS may close the app when the other one wants that memory. So the model is let go a few seconds after the app was
/// left, and loads again when the app is back. The decisions are here, pure; ChatSession carries them out.
public enum ModelRest {
    /// A quick look at another app costs nothing.
    public static let delay = 4.0
    /// How often it is looked at again while something still needs the model.
    public static let again = 2.0

    public struct Facts: Equatable, Sendable {
        public var remoteOn = false, behind = false, loaded = false
        public var secondsBehind = 0.0
        /// The model loads, answers (also for the Local API) or waits for a tool.
        public var busy = false
        /// The Caramel voice is just loading: its engine cannot be let go in the middle.
        public var voiceLoading = false
        public var localAPI = false, groupMode = false, phoneCall = false
        public init() {}
    }

    public enum Decision: Equatable, Sendable {
        case free
        /// Look again in a moment. The word is for the log.
        case wait(String)
        /// Nothing to do any more, until the app is left the next time.
        case done
    }

    public static func decide(_ f: Facts) -> Decision {
        guard f.remoteOn, f.behind else { return .done }
        if f.busy { return .wait("busy") }
        guard f.loaded else { return .done }
        if f.localAPI { return .wait("Local API") }
        if f.groupMode { return .wait("Group mode") }
        if f.phoneCall { return .wait("phone call") }
        if f.voiceLoading { return .wait("voice loads") }
        if f.secondsBehind < delay { return .wait("just left") }
        return .free
    }

    /// The engines that are about to be closed. Work queued for such an engine is dropped: while the app is behind it would
    /// wait for the app to come back, and closing, which is queued after it, would wait with it. Any thread.
    public final class Closing: @unchecked Sendable {
        private let lock = NSLock()
        private var engines: Set<ObjectIdentifier> = []
        public init() {}

        public func begin(_ engine: AnyObject) { lock.lock(); engines.insert(ObjectIdentifier(engine)); lock.unlock() }
        /// Call it while the engine still exists.
        public func end(_ engine: AnyObject) { lock.lock(); engines.remove(ObjectIdentifier(engine)); lock.unlock() }
        public func contains(_ engine: AnyObject) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return engines.contains(ObjectIdentifier(engine))
        }
    }

    /// When the Caramel voice loads. It works on the graphics chip, which iOS refuses to an app behind another one, and
    /// the refusal ends the app: so it starts in front only, a load that runs when the app is left stops, and it starts
    /// again when the app is back. Main thread only.
    public struct VoiceLoad: Equatable, Sendable {
        /// It has to load as soon as the app is in front and the chat model is there.
        public private(set) var waiting = false
        /// The last load was stopped in the middle.
        public private(set) var stopped = false
        public init() {}

        public mutating func mayStart(inFront: Bool) -> Bool {
            waiting = !inFront
            return inFront
        }

        /// The load has ended. True: it failed by itself, and is not tried again.
        public mutating func ended(ok: Bool, appWasLeft: Bool) -> Bool {
            stopped = !ok && appWasLeft
            waiting = stopped
            return !ok && !appWasLeft
        }

        /// The chat model goes first: it fits its cache to the memory that is free.
        public func mayStartAgain(inFront: Bool, modelReady: Bool) -> Bool { waiting && inFront && modelReady }
    }

    /// The order of letting go and loading, also when the app comes back in the middle of it. Main thread only.
    public struct Turnstile: Equatable, Sendable {
        /// The model is away because of the remote, and loads when the app is in front.
        public private(set) var resting = false
        /// It is being let go: a load now would find its memory still taken and choose a tiny cache.
        public private(set) var leaving = false
        public init() {}

        public mutating func letGo() { resting = true; leaving = true }

        /// The memory is free. True: the app came back meanwhile, load now.
        public mutating func gone(inFront: Bool) -> Bool {
            leaving = false
            return resting && inFront
        }

        /// The app is in front again. True: load now.
        public func back() -> Bool { resting && !leaving }

        /// Asked by every load. A load that is wanted behind another app while the remote is on waits for the app to
        /// be in front (`gone` or `back` starts it then).
        public mutating func mayLoad(inFront: Bool, remoteOn: Bool) -> Bool {
            if remoteOn, !inFront { resting = true }
            guard resting else { return true }
            guard inFront, !leaving else { return false }
            resting = false
            return true
        }
    }
}
