import AppIntents
import SwiftUI
import UIKit

/// The first step of the "LF Remote" shortcut: what was just said to the remote, or "nothing".
struct RemoteSwitchIntent: AppIntent {
    static let title: LocalizedStringResource = "What was said to Remote"
    static let description = IntentDescription("For the LF Remote shortcut: the flashlight, Wi-Fi or brightness command that was just spoken, or \"nothing\".")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: RemoteSwitcher.take())
    }
}

/// Starts the shortcut and knows whether it came to ask.
@MainActor
enum RemoteSwitcher {
    static let addedKey = "remoteShortcutWorks"
    private static var waiting = RemoteSwitch.Waiting()

    static var works: Bool { UserDefaults.standard.bool(forKey: addedKey) }

    static func take() -> String {
        let word = waiting.take()
        if waiting.taken { UserDefaults.standard.set(true, forKey: addedKey) }
        return word
    }

    /// The shortcut's file for this app: it names the app it asks, so each bundle id has its own. nil in a build of somebody else's.
    static func file() -> URL? {
        guard let id = Bundle.main.bundleIdentifier, let made = Bundle.main.url(forResource: id, withExtension: "shortcut") else { return nil }
        let named = FileManager.default.temporaryDirectory.appendingPathComponent("\(RemoteSwitch.shortcut).shortcut")
        if !FileManager.default.fileExists(atPath: named.path) { try? FileManager.default.copyItem(at: made, to: named) }
        return FileManager.default.fileExists(atPath: named.path) ? named : nil
    }

    /// nil: the shortcut is not there yet. "🖱" at the start means that it worked.
    static func run(_ what: RemoteSwitch) async -> String? {
        let here = UIApplication.shared.applicationState == .active
        guard here || works else { return nil }
        let level = Double(UIScreen.main.brightness)
        if !here {
            // iOS lets an app start a shortcut only from the front, and Spotlight did not find the shortcut by its name (iOS 27.0,
            // simulator: it offered LG remotes). An app it finds, so the board opens this one first.
            let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "LocalFrontier"
            let shown = await PendantHIDBridge.shared.openViaSpotlight(name)
            guard shown.hasPrefix("🖱") else { return shown }
            for _ in 0..<50 where UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .milliseconds(100)) }
            guard UIApplication.shared.applicationState == .active else { return "\(name) did not open." }
        }
        let time = works ? RemoteSwitch.Waiting.time : RemoteSwitch.Waiting.first
        waiting.put(what.word(now: level), for: time)
        guard let url = URL(string: "shortcuts://run-shortcut?name=LF%20Remote"), await UIApplication.shared.open(url) else { waiting.drop(); return nil }
        let end = Date() + time
        while !waiting.taken, Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
        let taken = waiting.taken
        waiting.drop()
        return taken ? "🖱 \(what.done)" : nil
    }
}

#if VOICE_REMOTE
/// Adds the shortcut and tries it, for the Hardware page, under Remote.
struct RemoteShortcutRows: View {
    @AppStorage(RemoteSwitcher.addedKey) private var works = false
    @State private var problem: String?

    var body: some View {
        if let file = RemoteSwitcher.file() {
            Text(works ? "Flashlight, Wi-Fi and brightness: ready. To add the shortcut again, first delete the old one in Shortcuts." : "For flashlight, Wi-Fi and brightness, add Apple’s shortcut for it once: tap Add, choose Shortcuts, then Add Shortcut. Come back and tap Try it, then Allow: the flashlight goes on.")
                .font(.footnote).foregroundStyle(.secondary)
            ShareLink(item: file) { Text(works ? "Add the shortcut again" : "Add the shortcut") }
            Button("Try it") {
                Task {
                    let shown = await RemoteSwitcher.run(.flashlight(true))
                    problem = shown == nil ? "The shortcut did not answer. In Apple’s Shortcuts app there has to be exactly one with the name \(RemoteSwitch.shortcut)." : nil
                }
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.orange) }
        }
    }
}
#endif
