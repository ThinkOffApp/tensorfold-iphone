import SwiftUI

/// Clean, grouped Settings sheet matching LocalFrontier's dark TFTheme palette.
struct SettingsView: View {
    @ObservedObject var chat: ChatSession
    @ObservedObject var caramelDownloads = CaramelDownloadCenter.shared
    @ObservedObject var voice: VoiceChat
    @ObservedObject private var listening = ListeningLanguage.shared
    @ObservedObject var updates: AppUpdateCenter
    @ObservedObject var localAPI: LocalAPIServer
    @ObservedObject var premium: Premium
    @ObservedObject var tipJar: TipJar
    #if SENSORS_ENABLED
    @EnvironmentObject var room: RoomTalk
    @EnvironmentObject var faceToFace: FaceToFace
    @State private var roomProblem: String?
    #endif
    let versionLine: String

    let onOpenModels: () -> Void
    var onOpenModelList: () -> Void = {}
    let onOpenWebSearch: () -> Void
    let onOpenSlack: () -> Void
    var onOpenPendant: () -> Void = {}
    /// Opens a Google service's sheet (Gmail, Google Calendar, Google Drive; all read-only, one Google connection).
    let onOpenGoogle: (GoogleService) -> Void
    let onOpenOutlook: () -> Void
    let onOpenLocalAPI: () -> Void
    let onOpenPersonalStart: () -> Void
    let onOpenCheck: () -> Void
    let onRunEngineCheck: () -> Void
    let onOpenAcknowledgements: () -> Void
    let onOpenPremium: () -> Void
    let onOpenTipJar: () -> Void
    let onOpenRooms: () -> Void
    let onOpenRoomTalk: () -> Void
    let onScanRoomCode: () -> Void
    var onOpenFaceToFace: () -> Void = {}
    var onOpenExperiments: () -> Void = {}

    @Environment(\.dismiss) private var dismiss

    private var busy: Bool {
        chat.phase == .generating || chat.phase == .loading
    }

    @AppStorage(Christmas.key) private var christmas = true
    @AppStorage(CaramelVoice.Quality.key) private var caramelQuality = CaramelVoice.Quality.best.rawValue

    private var selectedVoiceLabel: String {
        if let c = CaramelVoice.choices.first(where: { $0.id == voice.voiceIdentifier }) { return c.title }
        guard let id = voice.voiceIdentifier,
              let match = voice.voiceChoices.first(where: { $0.identifier == id }) else {
            // What Automatic speaks with right now, so the row never says one thing while another voice is heard.
            if voice.caramel.ready { return "Automatic (Caramel)" }
            return CaramelVoice.installed ? "Automatic (system voice, Caramel not loaded)" : "Automatic (system voice)"
        }
        return match.name
    }

    /// Settings is a short list of groups; each opens its own page (27 Dec 2026: "the menu is blowing up").
    enum Page: String, Hashable, CaseIterable {
        case model = "Model", tools = "Phone tools", accounts = "Accounts and web", rooms = "Rooms", personal = "Personal", help = "Help and about"
    }

    var body: some View {
        NavigationStack {
            sheet("Settings") {
                if premium.isAvailable || premium.isPremium, !PremiumView.row.isEmpty { premiumCard }
                card {
                    pageRow(.model, icon: "cpu", subtitle: chat.selectedModel.isQwen4 ? "Which model answers, Fast mode, memory" : "Which model answers, memory", badge: chat.selectedModel.displayName)
                    rowDivider
                    #if SENSORS_ENABLED
                    pageRow(.tools, icon: "wrench.and.screwdriver", subtitle: "Timers, calendar, notes, Canvas and experiments", badge: chat.agentToolsEnabled ? "On" : "Off", good: chat.agentToolsEnabled)
                    #else
                    pageRow(.tools, icon: "wrench.and.screwdriver", subtitle: "Timers, calendar, notes and Canvas", badge: chat.agentToolsEnabled ? "On" : "Off", good: chat.agentToolsEnabled)
                    #endif
                    rowDivider
                    pageRow(.accounts, icon: "envelope", subtitle: "Gmail, Calendar, Drive, Outlook, Slack, web search", badge: accountsOn == 0 ? nil : "\(accountsOn) on", good: true)
                    rowDivider
                    actionRow(
                        icon: "cable.connector",
                        title: "Hardware",
                        subtitle: "Remote: control this \(ThisDevice.name) by voice. Pendant, projector or TV, computers and other phones",
                        badge: chat.pendantOn || localAPI.enabled ? "On" : "Off",
                        badgeColor: chat.pendantOn || localAPI.enabled ? Color.green : TFTheme.textMuted
                    ) {
                        dismiss()
                        onOpenPendant()
                    }
                    #if SENSORS_ENABLED
                    rowDivider
                    pageRow(.rooms, icon: "bubble.left.and.bubble.right", subtitle: "Chat with your people, phones and agents", badge: room.keySaved ? "Connected" : "Not connected", good: room.keySaved)
                    #endif
                    rowDivider
                    pageRow(.personal, icon: "person.crop.circle", subtitle: "About you, voice and language")
                    rowDivider
                    pageRow(.help, icon: "questionmark.circle", subtitle: "Updates, engine check, report a problem")
                }
                version
            }
            .navigationDestination(for: Page.self) { page in sheet(page.rawValue) { content(page) } }
        }
        .preferredColorScheme(.dark)
    }

    private var accountsOn: Int {
        GoogleService.allCases.filter { chat.googleOn($0) }.count + (chat.outlookOn ? 1 : 0) + (chat.slackOn ? 1 : 0) + (chat.webSearchOn ? 1 : 0)
    }

    @ViewBuilder private func content(_ page: Page) -> some View {
        switch page {
        case .model: modelPage
        case .tools: toolsPage
        case .accounts: accountsPage
        case .rooms:
            #if SENSORS_ENABLED
            roomsPage
            #else
            EmptyView()
            #endif
        case .personal: personalPage
        case .help: helpPage
        }
    }

    /// The same dark page, title and Done button for the list and for every group.
    private func sheet<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        ZStack {
            TFTheme.bg.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) { content() }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { dismiss() }
                    .fontWeight(.semibold)
                    .foregroundStyle(TFTheme.lavender)
            }
        }
    }

    private var version: some View {
        Text(versionLine)
            .font(.caption)
            .foregroundStyle(TFTheme.textDim)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 4)
    }

    private func pageRow(_ page: Page, icon: String, subtitle: String, badge: String? = nil, good: Bool = false) -> some View {
        NavigationLink(value: page) { rowBody(icon: icon, title: page.rawValue, subtitle: subtitle, badge: badge, badgeColor: good ? Color.green : TFTheme.textMuted, iconColor: TFTheme.lavender) }
            .buttonStyle(.plain)
    }

    // MARK: - Pages

    private var premiumCard: some View {
        card {
            if premium.isAvailable || premium.isPremium, !PremiumView.row.isEmpty {
                actionRow(
                    icon: "star.circle",
                    title: "Premium",
                    subtitle: PremiumView.row,
                    badge: premium.isPremium ? "Active" : nil,
                    badgeColor: Color.green
                ) {
                    dismiss()
                    onOpenPremium()
                }
            }
        }
    }

    private var modelPage: some View {
        card {
            actionRow(
                icon: "cpu",
                title: "Models",
                subtitle: "Switch, download, or verify installed models",
                badge: chat.selectedModel.displayName
            ) {
                dismiss()
                onOpenModels()
            }

            rowDivider
            actionRow(
                icon: "link",
                title: "Model list address",
                subtitle: "Add a model from someone else's list",
                badge: ListedModel.address == nil ? "None" : "Added",
                badgeColor: ListedModel.address == nil ? TFTheme.textMuted : Color.green
            ) {
                dismiss()
                onOpenModelList()
            }
            .disabled(busy)
            .opacity(busy ? 0.5 : 1)

            if chat.selectedModel.isQwen4 {
                rowDivider
                toggleRow(
                    icon: "hare",
                    title: "Fast mode",
                    subtitle: "4-bit weights, 2-bit experts · faster, less exact",
                    isOn: Binding(
                        get: { chat.fastMode },
                        set: { chat.setFastMode($0) }
                    )
                )
                .disabled(busy)
                .opacity(busy ? 0.5 : 1)

                if ExtendedContext.supportedOnThisDevice {
                    rowDivider
                    toggleRow(
                        icon: "text.alignleft",
                        title: "Extended context (16K)",
                        subtitle: "Longer chats and documents · ~330 MB more RAM · much faster in Fast mode",
                        isOn: Binding(
                            get: { chat.extendedContext },
                            set: { chat.setExtendedContext($0) }
                        )
                    )
                    .disabled(busy)
                    .opacity(busy ? 0.5 : 1)

                    if chat.extendedContext && chat.activeContextTokens < 16_384 && chat.phase == .ready {
                        Text("Using 4K right now (free memory below 5.6 GB).")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.leading, 56)
                            .padding(.trailing, 16)
                            .padding(.bottom, 10)
                    }
                }
            }

            if !chat.selectedModel.isSmall {
            rowDivider
            HStack(spacing: 12) {
                rowIcon("memorychip")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Expert cache")
                        .font(.body)
                        .foregroundStyle(.white)
                    Text("Memory reserved for active model experts")
                        .font(.caption)
                        .foregroundStyle(TFTheme.textMuted)
                }
                Spacer(minLength: 8)
                Menu {
                    ForEach(chat.selectedModel.cacheChoicesMB, id: \.self) { mb in
                        Button {
                            chat.updateCacheMB(mb)
                        } label: {
                            if mb == chat.cacheMB {
                                Label(EngineMemory.formatMB(mb), systemImage: "checkmark")
                            } else {
                                Text(EngineMemory.formatMB(mb))
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(EngineMemory.formatMB(chat.cacheMB))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(TFTheme.lavender)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(TFTheme.textMuted)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(TFTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
                }
                .disabled(busy)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .opacity(busy ? 0.5 : 1)
            }

            rowDivider
            toggleRow(
                icon: "sparkles",
                title: "Sampling (T 0.7)",
                subtitle: "Creative answers; off for deterministic greedy output",
                isOn: $chat.sampling
            )
        }
    }

    private var toolsPage: some View {
        Group {
            card {
                toggleRow(
                    icon: "wrench.and.screwdriver",
                    title: "Phone tools",
                    subtitle: "Timers, calendar, notes, and shortcuts",
                    isOn: Binding(
                        get: { chat.agentToolsEnabled },
                        set: { chat.setAgentToolsEnabled($0) }
                    )
                )
                .disabled(busy)
                .opacity(busy ? 0.5 : 1)
                rowDivider
                toggleRow(
                    icon: "play.rectangle",
                    title: "Canvas",
                    subtitle: "Render answers as runnable interactive HTML pages",
                    isOn: Binding(
                        get: { chat.canvasMode },
                        set: { chat.setCanvasMode($0) }
                    )
                )
                if chat.canvasMode { StageSettingsRow().padding(.horizontal, 16).padding(.vertical, 8) }
            }
            #if SENSORS_ENABLED
            card {
                actionRow(
                    icon: "flask",
                    title: "Experiments",
                    subtitle: "Sounds around you and hand sonar"
                ) {
                    dismiss()
                    onOpenExperiments()
                }
            }
            #endif
        }
    }

    private var accountsPage: some View {
        card {
            actionRow(
                icon: "globe",
                title: "Web search",
                subtitle: BuiltInSearchStore.offered ? "Built in, or with your own Brave or Tavily key" : "Search the web with your own Brave or Tavily key",
                badge: !chat.canSearch ? "Off" : chat.webSearchOn || premium.bridgesOpen ? "On" : "Premium",
                badgeColor: chat.webSearchOn || (chat.canSearch && premium.bridgesOpen) ? Color.green : TFTheme.textMuted
            ) {
                dismiss()
                onOpenWebSearch()
            }
            .disabled(busy)
            .opacity(busy ? 0.5 : 1)
            rowDivider
            actionRow(
                icon: "number",
                title: "Slack",
                subtitle: "Find messages; send after your tap",
                badge: chat.slackOn && premium.bridgesOpen ? "On" : premium.bridgesOpen ? "Off" : "Premium",
                badgeColor: chat.slackOn && premium.bridgesOpen ? Color.green : TFTheme.textMuted
            ) {
                dismiss()
                onOpenSlack()
            }
            .disabled(busy)
            .opacity(busy ? 0.5 : 1)
            ForEach(GoogleService.allCases) { service in
                let on = chat.googleOn(service), open = premium.open(builtIn: GmailKeychain.builtInClientId)
                rowDivider
                actionRow(
                    icon: Self.googleIcon(service),
                    title: "\(service.title) (read-only)",
                    subtitle: on ? (chat.googleEmail ?? "Connected") : Self.googleSubtitle(service),
                    badge: on && open ? "On" : open || on ? "Off" : "Premium",
                    badgeColor: on && open ? Color.green : TFTheme.textMuted
                ) {
                    dismiss()
                    onOpenGoogle(service)
                }
                .disabled(busy)
                .opacity(busy ? 0.5 : 1)
            }

            let outlookOpen = premium.open(builtIn: OutlookKeychain.builtInClientId)
            rowDivider
            actionRow(
                icon: "envelope.badge",
                title: "Outlook (read-only)",
                subtitle: chat.outlookOn ? (chat.outlookEmail ?? "Connected") : "Search Outlook mail and read upcoming calendar events",
                badge: chat.outlookOn && outlookOpen ? "On" : outlookOpen || chat.outlookOn ? "Off" : "Premium",
                badgeColor: chat.outlookOn && outlookOpen ? Color.green : TFTheme.textMuted
            ) {
                dismiss()
                onOpenOutlook()
            }
            .disabled(busy)
            .opacity(busy ? 0.5 : 1)
        }
    }

    #if SENSORS_ENABLED
    private var roomsPage: some View {
        card {
            // First and by this name: nobody found it as the last row, "Connect this phone".
            actionRow(
                icon: "qrcode.viewfinder",
                title: "Scan QR code",
                subtitle: "Connects this \(ThisDevice.name) to your rooms. The code is on your computer, under Add a phone"
            ) {
                dismiss()
                onScanRoomCode()
            }

            rowDivider
            actionRow(
                icon: "bubble.left.and.bubble.right",
                title: "Rooms",
                subtitle: "Read and write in your rooms"
            ) {
                dismiss()
                onOpenRooms()
            }

            rowDivider
            toggleRow(
                icon: "person.3.sequence",
                title: "Talk in room",
                subtitle: roomProblem ?? (room.talkOn ? "\(room.name) takes part in \(room.slug)" : "\(room.name) reads the room aloud and answers there"),
                isOn: Binding(
                    get: { room.talkOn },
                    set: { roomProblem = room.setTalk($0) }
                )
            )

            rowDivider
            toggleRow(
                icon: "ear",
                title: "Listen for people",
                subtitle: "Post what people near this phone say",
                isOn: $room.listenForPeople
            )

            rowDivider
            actionRow(
                icon: "gearshape",
                title: "Room settings",
                subtitle: "Server, room, names and key",
                badge: room.keySaved ? room.slug : "Not set",
                badgeColor: room.keySaved ? TFTheme.lavender : TFTheme.textMuted
            ) {
                dismiss()
                onOpenRoomTalk()
            }

            if FaceToFace.offered {
            rowDivider
            toggleRow(
                icon: "person.2.wave.2",
                title: "Group mode",
                subtitle: faceToFace.problem ?? (faceToFace.isOn
                    ? "On, chirp id \(faceToFace.chirpId), words over your Wi-Fi"
                    : "Phones on one table talk by voice and chirps"),
                isOn: Binding(get: { faceToFace.isOn }, set: { faceToFace.setOn($0) })
            )

            rowDivider
            actionRow(
                icon: "waveform",
                title: "Chirp id and phones",
                subtitle: "This phone's chirp id and the other phones' names",
                badge: "id \(faceToFace.chirpId)"
            ) {
                dismiss()
                onOpenFaceToFace()
            }
            }
        }
    }
    #endif

    private var personalPage: some View {
        Group {
            card {
                actionRow(
                    icon: "person.crop.circle",
                    title: "About you",
                    subtitle: "Your name, work, how to answer and selfie (kept on this \(ThisDevice.name))"
                ) {
                    dismiss()
                    onOpenPersonalStart()
                }
                if Christmas.season() {
                    rowDivider
                    toggleRow(
                        icon: "snowflake",
                        title: "Christmas edition",
                        subtitle: "The lobster wears an elf hat, with snow, until 30 December",
                        isOn: $christmas
                    )
                }
            }
            sectionHeader("Voice")
            card {
                toggleRow(
                    icon: "speaker.wave.2",
                    title: "Speak answers aloud",
                    subtitle: "Read replies automatically using on-device speech",
                    isOn: $voice.speakAnswers
                )

                rowDivider
                listeningRow

                CaramelDownloadSection()
                if EngineMemory.voiceStaysOut(chat.selectedModel) {
                    Text("Caramel is not used with Qwen4 in Fast Mode on this \(ThisDevice.name): there is not enough memory for both. The system voice speaks instead.")
                        .font(.footnote)
                        .foregroundStyle(TFTheme.textMuted)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)
                }

                rowDivider
                HStack(spacing: 12) {
                    rowIcon("waveform")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Voice")
                            .font(.body)
                            .foregroundStyle(.white)
                        Text("Spoken voice for answers")
                            .font(.caption)
                            .foregroundStyle(TFTheme.textMuted)
                    }
                    Spacer(minLength: 8)
                    Menu {
                        Button {
                            voice.voiceIdentifier = nil
                        } label: {
                            Label("Automatic", systemImage: selectedVoiceLabel.hasPrefix("Automatic") ? "checkmark" : "")
                        }
                        if CaramelVoice.installed {
                            ForEach(CaramelVoice.choices, id: \.id) { c in
                                Button {
                                    voice.voiceIdentifier = c.id
                                } label: {
                                    Label(c.title, systemImage: voice.voiceIdentifier == c.id ? "checkmark" : "")
                                }
                            }
                        }
                        ForEach(voice.voiceChoices, id: \.identifier) { v in
                            Button {
                                voice.voiceIdentifier = v.identifier
                            } label: {
                                Label(
                                    "\(v.name) (\(v.language), \(SpokenLanguage.qualityName(v)))",
                                    systemImage: voice.voiceIdentifier == v.identifier ? "checkmark" : ""
                                )
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(selectedVoiceLabel)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(TFTheme.lavender)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(TFTheme.textMuted)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(TFTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                if CaramelVoice.installed, (voice.voiceIdentifier ?? CaramelVoice.prefix).hasPrefix(CaramelVoice.prefix) {
                    rowDivider
                    HStack(spacing: 12) {
                        rowIcon("theatermasks")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Mood").font(.body).foregroundStyle(.white)
                            Text("How Caramel speaks").font(.caption).foregroundStyle(TFTheme.textMuted)
                        }
                        Spacer(minLength: 8)
                        Picker("Mood", selection: $voice.mood) {
                            Text("Automatic").tag(VoiceMood?.none)
                            ForEach(VoiceMood.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                        }
                        .labelsHidden()
                        .tint(TFTheme.lavender)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    rowDivider
                    HStack(spacing: 12) {
                        rowIcon("waveform")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sound quality").font(.body).foregroundStyle(.white)
                            Text("Best uses more battery").font(.caption).foregroundStyle(TFTheme.textMuted)
                        }
                        Spacer(minLength: 8)
                        Picker("Sound quality", selection: $caramelQuality) {
                            ForEach(CaramelVoice.Quality.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                        }
                        .labelsHidden()
                        .tint(TFTheme.lavender)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private var helpPage: some View {
        Group {
            card {
                actionRow(
                    icon: "checkmark.shield",
                    title: "Check the engine",
                    subtitle: "Run exact deterministic answer verification"
                ) {
                    dismiss()
                    onRunEngineCheck()
                }
                .disabled(busy)
                .opacity(busy ? 0.5 : 1)

                if !chat.checkLines.isEmpty {
                    rowDivider
                    actionRow(
                        icon: "doc.text.magnifyingglass",
                        title: "Last engine check",
                        subtitle: "View the previous verification output"
                    ) {
                        dismiss()
                        onOpenCheck()
                    }
                }
                rowDivider
                toggleRow(
                    icon: "arrow.triangle.2.circlepath",
                    title: "Check for updates",
                    subtitle: "Quiet notice when a newer LocalFrontier is available",
                    isOn: $updates.enabled
                )
            }
            card {
                if tipJar.isAvailable {
                    actionRow(
                        icon: "heart",
                        title: "Support LocalFrontier",
                        subtitle: "Leave a tip to help fund test devices",
                        iconColor: TFTheme.hotpink
                    ) {
                        dismiss()
                        onOpenTipJar()
                    }
                    rowDivider
                }

                actionRow(
                    icon: "doc.plaintext",
                    title: "Acknowledgements",
                    subtitle: "Open-source licenses and model credits"
                ) {
                    dismiss()
                    onOpenAcknowledgements()
                }
                rowDivider
                Link(destination: URL(string: "https://github.com/ThinkOffApp/tensorfold-iphone/issues")!) {
                    HStack(spacing: 12) {
                        rowIcon("ladybug")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Report a problem")
                                .font(.body)
                                .foregroundStyle(.white)
                            Text("Open GitHub Issues (zero telemetry)")
                                .font(.caption)
                                .foregroundStyle(TFTheme.textMuted)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.up.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(TFTheme.textDim)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
            }
            version
        }
    }

    // MARK: - Components

    private func sectionHeader(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.caption2.weight(.bold))
            .tracking(0.8)
            .foregroundStyle(TFTheme.textMuted)
            .padding(.leading, 6)
            .padding(.bottom, -10)
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
    }

    /// The language the user speaks: automatic, or one that iOS downloads once when it is not on the iPhone yet.
    private var listeningRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                rowIcon("mic")
                VStack(alignment: .leading, spacing: 2) {
                    Text("I speak").font(.body).foregroundStyle(.white)
                    Text("The language the microphone listens for").font(.caption).foregroundStyle(TFTheme.textMuted)
                }
                Spacer(minLength: 8)
                Menu {
                    Picker("I speak", selection: Binding(get: { listening.chosen }, set: { listening.choose($0) })) {
                        Text("Automatic").tag(String?.none)
                        ForEach(listening.choices) { Text($0.name).tag(Optional($0.id)) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(listening.name).font(.subheadline.weight(.medium)).foregroundStyle(TFTheme.lavender).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(TFTheme.textMuted)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(TFTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
                }
                .accessibilityLabel("I speak, \(listening.name)")
            }
            switch listening.state {
            case .ready:
                EmptyView()
            case .downloading(let done):
                ProgressView(value: done).tint(TFTheme.hotpink)
                Text("Downloading \(listening.name) from Apple. After that it works offline.").font(.caption).foregroundStyle(TFTheme.textSoft)
            case .failed(let why):
                Button { listening.fetch() } label: { Text(why).font(.caption).foregroundStyle(TFTheme.textSoft).multilineTextAlignment(.leading) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .task { await listening.load(); listening.fetch() }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(TFTheme.border)
            .frame(height: 1)
            .padding(.leading, 50)
    }

    private func rowIcon(_ name: String, color: Color = TFTheme.lavender) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(color)
            .frame(width: 24, height: 24)
    }

    private func toggleRow(icon: String, title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            rowIcon(icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(TFTheme.textMuted)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)   // the name for VoiceOver and for "tap Fast mode"
                .labelsHidden()
                .tint(TFTheme.deepMagenta)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    static func googleIcon(_ service: GoogleService) -> String {
        switch service {
        case .gmail: return "envelope"
        case .calendar: return "calendar"
        case .drive: return "doc.text"
        }
    }

    static func googleSubtitle(_ service: GoogleService) -> String {
        switch service {
        case .gmail: return "Search and read your Gmail inbox on demand"
        case .calendar: return "Look up your Google Calendar events on demand"
        case .drive: return "Find and read your Google Drive documents on demand"
        }
    }

    private func actionRow(
        icon: String,
        title: String,
        subtitle: String,
        badge: String? = nil,
        badgeColor: Color = TFTheme.lavender,
        iconColor: Color = TFTheme.lavender,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { rowBody(icon: icon, title: title, subtitle: subtitle, badge: badge, badgeColor: badgeColor, iconColor: iconColor) }
            .buttonStyle(.plain)
    }

    private func rowBody(icon: String, title: String, subtitle: String, badge: String?, badgeColor: Color, iconColor: Color) -> some View {
        HStack(spacing: 12) {
            rowIcon(icon, color: iconColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(TFTheme.textMuted)
            }
            Spacer(minLength: 8)
            if let badge {
                Text(badge)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(badgeColor)
                    .lineLimit(1)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(TFTheme.textDim)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}
