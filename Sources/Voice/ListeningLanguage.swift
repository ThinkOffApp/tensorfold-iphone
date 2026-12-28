import Combine
import Foundation
import Speech

/// The language the user speaks to the app: the iPhone's own (nothing chosen) or one picked under Settings, Voice.
/// Most languages use the recognizer the app always had. The ones it cannot do on the iPhone, such as Finnish, use Apple's
/// dictation models, which iOS downloads once.
@MainActor
final class ListeningLanguage: ObservableObject {
    static let shared = ListeningLanguage()
    nonisolated static let key = "tf.voice.listening"

    enum State: Equatable { case ready, downloading(Double), failed(String) }

    @Published private(set) var chosen: String? = UserDefaults.standard.string(forKey: ListeningLanguage.key)
    @Published private(set) var choices: [ListeningChoices.Choice] = []
    @Published private(set) var state = State.ready
    private var download: Task<Void, Never>?
    private var watch: AnyCancellable?

    /// The languages iOS can write down on the device; read once.
    func load() async {
        guard choices.isEmpty else { return }
        let supported = await DictationTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
        choices = ListeningChoices.list(supported: supported, preferred: Locale.preferredLanguages + [Locale.current.identifier(.bcp47)])
    }

    func choose(_ id: String?) {
        chosen = id
        UserDefaults.standard.set(id, forKey: Self.key)
        EventLog.add("voice: listening language \(id ?? "automatic")")
        download?.cancel()
        download = nil
        watch = nil
        state = .ready
        fetch()
    }

    /// "Suomi", for texts on the screen.
    var name: String {
        guard let id = chosen else { return "Automatic" }
        return choices.first { $0.id == id }?.name ?? Locale.current.localizedString(forLanguageCode: ListeningChoices.base(id)) ?? id
    }

    /// Whether the app could listen in this language if it were chosen.
    func offers(_ code: String) -> Bool { choices.contains { ListeningChoices.base($0.id) == ListeningChoices.base(code) } }

    /// The chosen language when only the dictation models can do it here; nil: the usual recognizer does.
    var dictation: Locale? {
        guard let id = chosen else { return nil }
        let locale = Locale(identifier: id)
        if let r = SFSpeechRecognizer(locale: locale), r.supportsOnDeviceRecognition { return nil }
        return locale
    }

    func installed(_ locale: Locale) async -> Bool {
        await AssetInventory.status(forModules: [DictationCapture.transcriber(locale)]) == .installed
    }

    /// Asks iOS for the chosen language's files when they are missing.
    func fetch() {
        guard download == nil, let locale = dictation, let id = chosen else { return }
        download = Task { [weak self] in
            await self?.get(locale, id)
        }
    }

    private func get(_ locale: Locale, _ id: String) async {
        // Only choose() cancels, and it puts the handles in order itself.
        defer { if !Task.isCancelled { download = nil; watch = nil } }
        if await installed(locale) {
            if chosen == id, !Task.isCancelled { state = .ready }
            return
        }
        guard chosen == id, !Task.isCancelled else { return }
        state = .downloading(0)
        do {
            // Only a few languages may be held at once: the ones chosen before are given back first.
            for old in await AssetInventory.reservedLocales where ListeningChoices.base(old.identifier) != ListeningChoices.base(id) {
                await AssetInventory.release(reservedLocale: old)
            }
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [DictationCapture.transcriber(locale)]) {
                guard chosen == id, !Task.isCancelled else { return }
                watch = request.progress.publisher(for: \.fractionCompleted).receive(on: DispatchQueue.main).sink { [weak self] f in
                    guard let self, self.chosen == id, case .downloading = self.state else { return }
                    self.state = .downloading(f)
                }
                try await request.downloadAndInstall()
            }
            guard chosen == id, !Task.isCancelled else { return }
            state = .ready
            EventLog.add("voice: listening language \(id) installed")
        } catch {
            guard chosen == id, !Task.isCancelled else { return }
            state = .failed("The download did not finish. Check the internet connection and tap to try again.")
            EventLog.add("voice: listening language \(id) failed: \((error as NSError).domain) \((error as NSError).code)")
        }
    }
}
