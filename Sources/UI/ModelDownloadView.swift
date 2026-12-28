import SwiftUI

/// A titled box in the app's dark style.
struct TFCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(TFTheme.lavender)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
    }
}

private struct TFRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).foregroundStyle(TFTheme.textMuted)
            Spacer()
            Text(value).foregroundStyle(TFTheme.textSoft)
        }
        .font(.footnote)
    }
}

private struct TFBigButton: View {
    let title: String
    var filled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background {
                    if filled {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(TFTheme.userBubbleGradient)
                    } else {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(TFTheme.surfaceRaised)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

/// Licence and credits of one model, as its manifest states them.
struct ModelCreditsCard: View {
    let manifest: ModelManifest

    var body: some View {
        TFCard(title: "Licence and credits") {
            Text(manifest.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            Text("Licence: \(manifest.license.name)")
                .font(.footnote)
                .foregroundStyle(TFTheme.textSoft)
            if let url = URL(string: manifest.license.url) {
                Link(manifest.license.url, destination: url)
                    .font(.caption)
                    .tint(TFTheme.hotpink)
            }
            ForEach(manifest.attribution, id: \.self) { line in
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(TFTheme.textSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Everything about getting, watching and removing one model.
struct ModelDownloadView: View {
    let family: ModelFamily
    @ObservedObject var chat: ChatSession
    @ObservedObject var downloads: ModelDownloadCenter
    /// Closes this page and opens Settings; nil where the page cannot do that.
    var onOpenSettings: (() -> Void)? = nil
    @State private var allowCellular = false
    /// The other models on the phone, for "Also on this iPhone".
    @State private var others: [(family: ModelFamily, item: ModelStorage.Item)] = []
    @State private var showWebSearch = false
    @State private var showSlack = false
    @State private var space: SpaceDecision?
    /// Bytes already on the phone, in this model's folder or another one's.
    @State private var shared: Int64 = 0
    /// Bytes of an incomplete model in this model's folder.
    @State private var leftover: Int64 = 0
    @State private var notice: String?
    @State private var confirmCancel = false
    @State private var showGame = false
    @State private var showAbout = false
    /// The personal answers in one line, or nil while none are saved.
    @State private var aboutSummary = PersonalStore.summary
    @State private var confirmDelete = false
    /// Check installed model: the line shown while it runs or after it ended, and the flag Stop sets.
    @State private var checkText: String?
    @State private var checkRunning = false
    @State private var checkStop = StopFlag()

    var body: some View {
        ZStack {
            TFTheme.bg.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 14) {
                    content
                    if let notice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(TFTheme.hotpink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle(family.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .onAppear {
            space = downloads.space(family)
            shared = downloads.shared(family)
            leftover = downloads.leftoverBytes(family)
            allowCellular = downloads.snapshot(family).allowCellular
            aboutSummary = PersonalStore.summary
            others = downloads.onPhone(except: family)
        }
        .onChange(of: downloads.changes) { _, _ in
            others = downloads.onPhone(except: family)
            space = downloads.space(family)
            shared = downloads.shared(family)
            leftover = downloads.leftoverBytes(family)
        }
        .sheet(isPresented: $showWebSearch) { WebSearchView(chat: chat) }
        .sheet(isPresented: $showSlack) { SlackView(chat: chat) }
        .sheet(isPresented: $showAbout, onDismiss: {
            // Swiped away counts as skipped: it is not shown again by itself.
            UserDefaults.standard.set(true, forKey: PersonalStore.shownKey)
        }) {
            PersonalStartSheet { showAbout = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: PersonalStore.changed)) { _ in
            aboutSummary = PersonalStore.summary
        }
    }

    /// Something useful during the long wait: "Tell LocalFrontier about you" until answers are saved, then a one-line
    /// summary of them with Edit.
    @ViewBuilder private var aboutYou: some View {
        if let aboutSummary {
            TFCard(title: "About you") {
                HStack(spacing: 10) {
                    Text(aboutSummary)
                        .font(.footnote)
                        .foregroundStyle(TFTheme.textSoft)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    Button("Edit") { showAbout = true }
                        .font(.footnote.weight(.semibold))
                        .tint(TFTheme.hotpink)
                }
            }
        } else {
            TFBigButton(title: "Tell LocalFrontier about you", filled: false) { showAbout = true }
        }
    }

    /// Settings worth a minute of the wait (24 Dec 2026). Gmail is not among them: Google lets in only accounts
    /// approved one by one until it has verified the app, and everyone else gets "Access blocked".
    private var setUpWhileYouWait: some View {
        let busy = chat.phase == .generating || chat.phase == .loading
        return TFCard(title: "Set up while you wait") {
            Toggle("Canvas: answers as pages and games", isOn: Binding(get: { chat.canvasMode }, set: { chat.setCanvasMode($0) }))
                .tint(TFTheme.hotpink)
            setUpRow(BuiltInSearchStore.offered ? "Web search" : "Web search, with your own key", chat.canSearch ? "On" : "Set up") { showWebSearch = true }
                .disabled(busy)
            setUpRow("Slack: find and send messages", chat.slackOn ? "On" : "Connect") { showSlack = true }
                .disabled(busy)
            if let onOpenSettings {
                setUpRow("Voice, language and the rest", "Settings", action: onOpenSettings)
            }
        }
        .font(.footnote)
        .foregroundStyle(TFTheme.textSoft)
    }

    private func setUpRow(_ title: String, _ value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(TFTheme.textSoft)
                Spacer(minLength: 8)
                Text(value).fontWeight(.semibold).foregroundStyle(TFTheme.hotpink)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(TFTheme.textDim)
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The other models, each with its size and its own page, where it can be deleted.
    @ViewBuilder private var alsoHere: some View {
        if !others.isEmpty {
            TFCard(title: "Also on this \(ThisDevice.name)") {
                ForEach(others, id: \.family) { other in
                    NavigationLink {
                        ModelDownloadView(family: other.family, chat: chat, downloads: downloads)
                    } label: {
                        HStack {
                            Text(other.item.name).foregroundStyle(.white)
                            Spacer(minLength: 8)
                            Text(PlainFormat.bytes(other.item.bytes)).foregroundStyle(TFTheme.textSoft)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(TFTheme.textDim)
                        }
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Text("They stay until you delete them. Open one to remove it.")
                    .font(.caption)
                    .foregroundStyle(TFTheme.textMuted)
            }
            .font(.footnote)
        }
    }

    @ViewBuilder private var content: some View {
        let snapshot = downloads.snapshot(family)
        if chat.availableModels.contains(family) || snapshot.phase == .installed {
            // The model runs while its update downloads.
            if snapshot.phase != .idle, snapshot.phase != .installed, let manifest = downloads.manifest(family) {
                progress(manifest, snapshot)
            }
            installed
            alsoHere
            if let manifest = downloads.manifest(family) { ModelCreditsCard(manifest: manifest) }
        } else if let manifest = downloads.manifest(family) {
            switch snapshot.phase {
            case .idle, .installed:
                intro(manifest)
            case .downloading, .checking, .paused, .failed:
                progress(manifest, snapshot)
                ModelCreditsCard(manifest: manifest)
            }
        } else {
            TFCard(title: "Not on this \(ThisDevice.name)") {
                Text(family.missingModelHint).font(.footnote).foregroundStyle(TFTheme.textSoft)
            }
        }
    }

    // MARK: Before anything is fetched

    @ViewBuilder private func intro(_ manifest: ModelManifest) -> some View {
        TFCard(title: "What will be downloaded") {
            Text(manifest.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            TFRow(label: "Size", value: PlainFormat.bytes(manifest.totalBytes))
            TFRow(label: "Files", value: "\(manifest.files.count)")
            if shared > 0 {
                TFRow(label: "Already on this \(ThisDevice.name)", value: PlainFormat.bytes(shared))
            }
            TFRow(label: "From", value: "huggingface.co/\(manifest.repo)")
        }
        TFCard(title: "Space on this \(ThisDevice.name)") {
            switch space {
            case .fits(let needed, let free):
                TFRow(label: "Free now", value: PlainFormat.bytes(free))
                TFRow(label: "Needed", value: PlainFormat.bytes(needed))
            case .tooSmall(let needed, let free):
                TFRow(label: "Free now", value: PlainFormat.bytes(free))
                TFRow(label: "Needed", value: PlainFormat.bytes(needed))
                Text("Not enough free space. Free up about \(PlainFormat.bytes(needed - free)) and come back.")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            case .unknown(let needed):
                TFRow(label: "Needed", value: PlainFormat.bytes(needed))
            case nil:
                EmptyView()
            }
            Text("Needed is what is still to download, plus 2 GB of working room.")
                .font(.caption)
                .foregroundStyle(TFTheme.textMuted)
        }
        alsoHere
        ModelCreditsCard(manifest: manifest)
        TFCard(title: "Before you start") {
            Text("The download needs Wi-Fi and can take a long time, up to several hours on a slow line.")
            Text("It keeps going when you leave the app. If you swipe the app away, it waits until you open it again.")
            Text("Keep the \(ThisDevice.name) on its charger if you can.")
        }
        .font(.footnote)
        .foregroundStyle(TFTheme.textSoft)
        cellularSwitch
        if manifest.isPinned {
            TFBigButton(title: "Download \(PlainFormat.bytes(manifest.totalBytes - shared))") {
                begin { await downloads.start(family, allowCellular: allowCellular) }
            }
            .disabled(space?.allowsStart == false)
            .opacity(space?.allowsStart == false ? 0.45 : 1)
        } else {
            TFCard(title: "Not ready yet") {
                Text("This model can not be downloaded inside the app yet. You can still copy the \(manifest.folder) folder into the app's Documents with a cable.")
                    .font(.footnote)
                    .foregroundStyle(TFTheme.textSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        leftovers
    }

    /// A copy that stopped, or a cancelled download of missing files, leaves files that make no model.
    @ViewBuilder private var leftovers: some View {
        if leftover > 0 {
            TFBigButton(title: "Delete the files already here (\(PlainFormat.bytes(leftover)))", filled: false) { confirmDelete = true }
                .confirmationDialog("Delete the incomplete \(family.displayName) from this \(ThisDevice.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete the files", role: .destructive) {
                        Task { @MainActor in
                            do {
                                try await downloads.deleteLeftovers(family)
                                notice = nil
                            } catch {
                                notice = "The files could not be deleted: \(error.localizedDescription)"
                            }
                        }
                    }
                    Button("Keep them", role: .cancel) {}
                }
        }
    }

    private var cellularSwitch: some View {
        TFCard(title: "Mobile data") {
            Toggle("Allow mobile data", isOn: $allowCellular)
                .font(.footnote)
                .foregroundStyle(TFTheme.textSoft)
                .tint(TFTheme.hotpink)
                .onChange(of: allowCellular) { _, allowed in downloads.setAllowCellular(family, allowed) }
            Text(allowCellular ? "On: the download may use a lot of your data plan." : "Off: the download waits for Wi-Fi.")
                .font(.caption)
                .foregroundStyle(TFTheme.textMuted)
        }
    }

    private func begin(_ action: @escaping @MainActor () async -> ModelDownloader.StartResult) {
        Task { @MainActor in show(await action()) }
    }

    private func show(_ result: ModelDownloader.StartResult) {
        switch result {
        case .started, .alreadyRunning, .alreadyInstalled:
            notice = nil
        case .notPinned:
            notice = "This model can not be downloaded inside the app yet."
        case .notEnoughSpace(let needed, let free):
            space = .tooSmall(needed: needed, free: free)
            notice = "Not enough free space. Free up about \(PlainFormat.bytes(needed - free)) and try again."
        case .failed(let why):
            notice = why
        }
    }

    // MARK: While it runs

    @ViewBuilder private func progress(_ manifest: ModelManifest, _ s: ModelDownloader.Snapshot) -> some View {
        TFCard(title: progressTitle(s.phase)) {
            ProgressView(value: s.fraction)
                .tint(TFTheme.hotpink)
            HStack {
                Text("\(PlainFormat.bytes(s.doneBytes)) of \(PlainFormat.bytes(s.totalBytes))")
                Spacer()
                Text("\(Int(s.fraction * 100)) %")
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            Text(progressLine(s))
                .font(.footnote)
                .foregroundStyle(TFTheme.textSoft)
                .fixedSize(horizontal: false, vertical: true)
            if let name = s.currentFile {
                Text("File \(s.currentFileNumber) of \(s.fileCount): \(name)")
                    .font(.caption)
                    .foregroundStyle(TFTheme.textMuted)
                    .lineLimit(2)
                Text("\(PlainFormat.bytes(s.currentFileBytes)) of \(PlainFormat.bytes(s.currentFileSize))")
                    .font(.caption)
                    .foregroundStyle(TFTheme.textMuted)
            }
            if s.phase == .downloading, s.secondsWithoutData > 20 {
                Text(s.allowCellular ? "No data is arriving. Check your connection." : "No data is arriving. The download waits for Wi-Fi.")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(TFTheme.hotpink)
            }
        }
        switch s.phase {
        case .downloading, .checking:
            TFBigButton(title: "Play Cache Hit while you wait") { showGame = true }
                .fullScreenCover(isPresented: $showGame) {
                    DownloadGameView(family: family, downloads: downloads) { showGame = false }
                }
            TFBigButton(title: "Pause", filled: false) { downloads.pause(family) }
        case .paused:
            TFBigButton(title: "Resume") { begin { await downloads.resume(family) } }
        case .failed:
            TFBigButton(title: "Try again") { begin { await downloads.resume(family) } }
        case .idle, .installed:
            EmptyView()
        }
        aboutYou
        setUpWhileYouWait
        cellularSwitch
        TFBigButton(title: "Cancel download", filled: false) { confirmCancel = true }
            .confirmationDialog("Cancel the download and delete what was downloaded so far?", isPresented: $confirmCancel, titleVisibility: .visible) {
                Button("Delete the download", role: .destructive) {
                    Task { @MainActor in
                        await downloads.cancel(family)
                        space = downloads.space(family)
                        shared = downloads.shared(family)
                        leftover = downloads.leftoverBytes(family)
                    }
                }
                Button("Keep it", role: .cancel) {}
            }
        Text("You can leave the app, the download goes on. If you swipe the app away, it waits until you open it again.")
            .font(.caption)
            .foregroundStyle(TFTheme.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func progressTitle(_ phase: ModelDownloader.Phase) -> String {
        switch phase {
        case .downloading: return "Downloading"
        case .checking: return "Checking the downloaded files"
        case .paused: return "Paused"
        case .failed: return "Stopped"
        case .idle, .installed: return ""
        }
    }

    private func progressLine(_ s: ModelDownloader.Snapshot) -> String {
        switch s.phase {
        case .downloading: return PlainFormat.timeLeft(s.secondsLeft)
        case .checking: return "Every file is checked before the model is used. This can take a few minutes."
        case .paused: return "Nothing is downloaded while paused. What you have so far is kept."
        case .failed(let why): return why + " What you have so far is kept."
        case .idle, .installed: return ""
        }
    }

    // MARK: When it is there

    /// Sizes against this build's manifest at once, then every file's SHA-256 off the main thread (minutes). No
    /// network. The result stays on the card, selectable so it can be copied.
    private func runCheck(_ manifest: ModelManifest, _ dir: URL) {
        let stop = StopFlag()
        checkStop = stop
        checkRunning = true
        checkText = "Checking file sizes..."
        let started = Date()
        DispatchQueue.global(qos: .utility).async {
            var lastShown = Date.distantPast
            let text: String
            do {
                let r = try ModelCheck.run(dir: dir, manifest: manifest, shouldStop: { stop.isStopped }) { done, total, i, n, path in
                    let now = Date()
                    guard now.timeIntervalSince(lastShown) > 0.25 || done == total else { return }
                    lastShown = now
                    let secs = now.timeIntervalSince(started)
                    let mbs = secs > 0 ? Double(done) / 1e6 / secs : 0
                    let left = mbs > 1 && secs > 3 ? ", about \(max(1, Int((Double(total - done) / 1e6 / mbs / 60).rounded()))) min left" : ""
                    let line = "Verifying SHA-256: \(PlainFormat.bytes(done)) of \(PlainFormat.bytes(total)) (\(Int(mbs)) MB/s\(left))\nFile \(i) of \(n): \(path)"
                    DispatchQueue.main.async { if checkRunning { checkText = line } }
                }
                text = r.summary + (r.damaged.isEmpty && r.wrongSize.isEmpty && r.missing.isEmpty ? ""
                    : "\n\nDelete the model and download it again to replace these files.")
            } catch {
                text = "The check failed: \(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                checkRunning = false
                checkText = text
            }
        }
    }

    @ViewBuilder private var installed: some View {
        TFCard(title: "On this \(ThisDevice.name)") {
            Text("\(family.displayName) is ready to use.")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            if let dir = ModelDiscovery.directory(for: family) {
                TFRow(label: "Folder", value: dir.lastPathComponent)
            }
            if let manifest = downloads.manifest(family), downloads.snapshot(family).phase == .installed {
                TFRow(label: "Size", value: PlainFormat.bytes(manifest.bytesOnDisk))
            }
            if let checkText {
                Text(checkText)
                    .font(.footnote)
                    .foregroundStyle(TFTheme.textSoft)
                    .textSelection(.enabled)
            }
        }
        if let manifest = downloads.manifest(family), let dir = ModelDiscovery.directory(for: family) {
            let busy = chat.phase == .generating || chat.phase == .loading
            if checkRunning {
                TFBigButton(title: "Stop the check", filled: false) { checkStop.isStopped = true }
            } else {
                TFBigButton(title: "Check installed model", filled: false) { runCheck(manifest, dir) }
                    .disabled(busy)
                    .opacity(busy ? 0.45 : 1)
            }
        }
        if downloads.canDelete(family) {
            let busy = chat.phase == .generating || chat.phase == .loading
            TFBigButton(title: "Delete model", filled: false) { confirmDelete = true }
                .disabled(busy)
                .opacity(busy ? 0.45 : 1)
                .confirmationDialog("Delete \(family.displayName) from this \(ThisDevice.name)? You can download it again later.", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete model", role: .destructive) {
                        Task { @MainActor in
                            do {
                                try await downloads.deleteModel(family)
                                notice = nil
                                space = downloads.space(family)
                            } catch {
                                notice = "The model could not be deleted: \(error.localizedDescription)"
                            }
                        }
                    }
                    Button("Keep it", role: .cancel) {}
                }
        }
    }
}

/// The list of models, reached from the menu.
struct ModelsSheet: View {
    @ObservedObject var chat: ChatSession
    @ObservedObject var downloads: ModelDownloadCenter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                TFTheme.bg.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 12) {
                        Text(downloads.storageSummary())
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(TFTheme.lavender)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        let sizes = Dictionary(uniqueKeysWithValues: downloads.onPhone().map { ($0.family, $0.item.bytes) })
                        ForEach(ModelFamily.offered) { family in
                            NavigationLink {
                                ModelDownloadView(family: family, chat: chat, downloads: downloads)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(family.displayName)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                        Text(chat.availableModels.contains(family) ? "On this \(ThisDevice.name)" + (sizes[family].map { ", \(PlainFormat.bytes($0))" } ?? "") : "Not on this \(ThisDevice.name): \(downloads.pickerNote(family))")
                                            .font(.caption)
                                            .foregroundStyle(TFTheme.textMuted)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(TFTheme.textDim)
                                }
                                .padding(14)
                                .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                        Text("A model folder copied into the app's Documents with a cable is used as it is.")
                            .font(.caption)
                            .foregroundStyle(TFTheme.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.tint(TFTheme.hotpink)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// One model's download screen as its own sheet, opened from the model picker.
struct ModelDownloadSheet: View {
    let family: ModelFamily
    @ObservedObject var chat: ChatSession
    @ObservedObject var downloads: ModelDownloadCenter
    var onOpenSettings: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ModelDownloadView(family: family, chat: chat, downloads: downloads, onOpenSettings: onOpenSettings.map { open in
                { dismiss(); open() }
            })
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }.tint(TFTheme.hotpink)
                    }
                }
        }
        .preferredColorScheme(.dark)
    }
}

extension ContentView {
    /// Whether the picker should open the download screen for this model.
    func offersDownload(_ family: ModelFamily) -> Bool {
        !chat.availableModels.contains(family) && downloads.manifest(family) != nil
    }

    /// A download finished while other models are on the phone: ask once whether they are still needed. The model's own
    /// page lists them already, so nothing pops up over it.
    func askAboutOldModels(_ ready: ModelFamily?) {
        guard let ready else { return }
        downloads.justReady = nil
        guard downloadFamily == nil, !showModels, let text = ModelStorage.question(others: downloads.onPhone(except: ready).map(\.item)) else { return }
        // An alert does not come up over a sheet: wait until the person is back in the chat.
        let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
        if root?.presentedViewController != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { askAboutOldModels(ready) }
            return
        }
        readyModel = ready
        oldModels = text
    }

    /// A download finished while the chosen model is not on the phone, nor on its way: the chat uses the one that is here.
    func useIfNoneLoads(_ ready: ModelFamily?) {
        guard let ready, chat.phase.isFailure, !ModelDiscovery.availableFamilies().contains(chat.selectedModel),
              downloads.snapshot(chat.selectedModel).phase == .idle else { return }
        chat.switchModel(to: ready, keepChat: true)
    }

    /// A model folder appeared or went away: look again, and load or unload the selected model to match.
    func modelsChanged() {
        chat.availableModels = ModelDiscovery.availableFamilies()
        // The model from the user's list is gone with its list: back to the app's own.
        if !ModelFamily.offered.contains(chat.selectedModel) { chat.switchModel(to: .qwen4) }
        let present = chat.availableModels.contains(chat.selectedModel)
        if chat.phase.isFailure, present {
            chat.load()
        } else if chat.phase == .ready, !present {
            chat.reload()
        } else {
            chat.draftHeadMayHaveArrived()
        }
    }
}
