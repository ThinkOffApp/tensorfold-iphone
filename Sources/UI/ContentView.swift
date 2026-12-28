import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// An answer that flows in evenly while it is written (TextPacer says why). Anything else is plain text.
private struct PacedText: View {
    let text: String
    let streaming: Bool
    @State private var flow = Flow()
    /// Whether this text was seen being written; it stays paced until the last character is out.
    @State private var flowing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private final class Flow {
        var pacer = TextPacer()
        var last: Date?

        func cut(_ text: String, at now: Date, done: Bool) -> String {
            let dt = last.map { now.timeIntervalSince($0) } ?? 0
            last = now
            let length = text.count
            let n = pacer.step(target: length, dt: dt, done: done)
            return n >= length ? text : String(text.prefix(n))
        }
        func caughtUp(_ text: String) -> Bool { pacer.shown >= Double(text.count) }
    }

    var body: some View {
        if reduceMotion || !(streaming || flowing) {
            Text(styled(text, writing: false))
        } else {
            TimelineView(.periodic(from: .now, by: TextPacer.interval(length: text.utf8.count))) { context in
                Text(styled(flow.cut(text, at: context.date, done: !streaming), writing: true))
                    .onChange(of: context.date) { _, _ in
                        if !streaming, flow.caughtUp(text) { flowing = false }
                    }
            }
            .onAppear { flowing = true }
        }
    }

    /// The model's **bold**, `code`, headings and points drawn as such (ReplyText).
    private func styled(_ text: String, writing: Bool) -> AttributedString {
        var out = AttributedString()
        for piece in ReplyText.pieces(text, writing: writing) {
            var a = AttributedString(piece.text)
            switch piece.kind {
            case .plain: break
            case .bold: a.inlinePresentationIntent = .stronglyEmphasized; a.foregroundColor = .white
            case .italic: a.inlinePresentationIntent = .emphasized
            case .code: a.inlinePresentationIntent = .code; a.foregroundColor = TFTheme.lavender
            case .block: a.font = .callout.monospaced()
            case .label: a.font = .caption.monospaced(); a.foregroundColor = TFTheme.textMuted
            }
            out += a
        }
        return out
    }
}

struct Bubble: View {
    let message: ChatMessage
    let modelName: String
    let isStreaming: Bool
    var canRetry = false
    var onRetry: () -> Void = {}
    var onOpenCanvas: ((String) -> Void)? = nil
    /// Opens a reply's 3D scene in Canvas.
    var onOpenScene: ((HologramScene) -> Void)? = nil
    /// Sends a remix ("Make it a game", ...) as the next message; nil hides the chips (while an answer is written).
    var onRemix: ((String) -> Void)? = nil
    /// The user's selfie from the first-run sheet, beside their own messages.
    var avatar: UIImage? = nil

    var body: some View {
        switch message.role {
        case .note:
            VStack(spacing: 6) {
                Text(message.text)
                    .font(.caption)
                    .foregroundStyle(TFTheme.textMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(TFTheme.surfaceRaised.opacity(0.85), in: Capsule())
                    .overlay(Capsule().stroke(TFTheme.border, lineWidth: 1))
                if message.retryPrompt != nil {
                    Button("Try again", action: onRetry)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .tint(TFTheme.lavender)
                        .disabled(!canRetry)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        case .user:
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 8) {
                    if let img = message.image {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: 220, maxHeight: 165)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    Text(message.text)
                        .font(.body)
                        .foregroundStyle(.white)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(TFTheme.userBubbleGradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.75))
                .shadow(color: TFTheme.deepMagenta.opacity(0.28), radius: 8, y: 3)
                if let avatar { PersonalAvatar(image: avatar) }
            }
        case .assistant:
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        TensorFoldLogoIcon(size: 15)
                        Text(modelName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(TFTheme.lavender.opacity(0.9))
                        if isStreaming {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(TFTheme.hotpink)
                        }
                    }
                    if message.text.isEmpty {
                        Text("Thinking...")
                            .font(.body)
                            .foregroundStyle(TFTheme.textMuted)
                            .italic()
                    } else {
                        let page = onOpenCanvas == nil ? nil : CanvasCore.html(in: message.text)
                        let scene = page != nil || onOpenScene == nil ? nil : HologramCore.scene(in: message.text)
                        // While it is written a page is told by how far it is, never by its code.
                        let told = page != nil || (isStreaming && onOpenCanvas != nil && scene == nil)
                            ? CanvasCore.shownText(message.text, writing: isStreaming)
                            : (scene != nil ? HologramCore.shownText(message.text) : isStreaming ? message.text : CanvasCore.unfenced(message.text))
                        PacedText(text: told.isEmpty ? "…" : told, streaming: isStreaming)
                            .font(.body)
                            .lineSpacing(3)
                            .foregroundStyle(TFTheme.textSoft)
                            .textSelection(.enabled)
                        if !isStreaming, HologramCore.offered, let open = onOpenScene, let scene {
                            Button { open(scene) } label: {
                                Label("Open in 3D", systemImage: "cube")
                            }
                            .font(.callout.weight(.semibold))
                            .buttonStyle(.borderedProminent)
                            .tint(TFTheme.deepMagenta)
                        }
                        if !isStreaming, let open = onOpenCanvas, let page {
                            Button { open(page) } label: {
                                Label("Open Canvas", systemImage: "play.rectangle")
                            }
                            .font(.callout.weight(.semibold))
                            .buttonStyle(.borderedProminent)
                            .tint(TFTheme.deepMagenta)
                            if let remix = onRemix {
                                FlowRow(spacing: 6) {
                                    ForEach(CanvasCore.remixes, id: \.label) { r in
                                        Button { remix(r.label) } label: {
                                            Label(r.label, systemImage: r.icon)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 10).padding(.vertical, 5)
                                                .background(TFTheme.surfaceRaised, in: Capsule())
                                                .overlay(Capsule().stroke(TFTheme.hotpink.opacity(0.4), lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.top, 2)
                            }
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
                .contextMenu {
                    if !message.text.isEmpty {
                        Button { UIPasteboard.general.string = message.text } label: {
                            Label("Copy reply", systemImage: "doc.on.doc")
                        }
                    }
                }
                Spacer(minLength: 28)
            }
        }
    }
}

/// Lays its children out left to right and starts a new line when the next one does not fit (the remix chips).
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map { $0.height }.reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let needed = row.items.isEmpty ? size.width : row.width + spacing + size.width
            if !row.items.isEmpty && needed > width {
                rows.append(row)
                row = Row()
            }
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append(i)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}

/// Keeps the end of the chat in view while a reply grows. A chat that still fits on the screen is left alone, and a
/// reader who has scrolled up to read stays where they are.
///
/// The list must not reach under the navigation bar (see the padding at its use): with a top inset,
/// `ScrollViewProxy.scrollTo(_:anchor: .bottom)` places content that is shorter than the screen, or longer by less
/// than the inset, one inset too low, and the list springs back at the next layout. With a scroll on every token
/// that showed as the whole chat bouncing by the height of the bar while text streamed (iOS 27, 9 Dec 2026).
private struct FollowEnd: ViewModifier {
    let proxy: ScrollViewProxy
    let lastText: String?
    let count: Int
    let asked: PassthroughSubject<ChatScroll, Never>

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.modifier(FollowEndByGeometry(proxy: proxy, count: count, asked: asked))
        } else {
            content
                .onChange(of: lastText) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: count) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
        }
    }
}

@available(iOS 18.0, *)
private struct FollowEndByGeometry: ViewModifier {
    let proxy: ScrollViewProxy
    let count: Int
    let asked: PassthroughSubject<ChatScroll, Never>
    @State private var position = ScrollPosition()
    /// Where the list is, for ChatScroll. In a class, so that scrolling does not redraw the chat.
    private final class Place { var y = 0.0, screen = 0.0, end = 0.0 }
    @State private var place = Place()
    @State private var overflows = false
    /// Whether the chat follows the end as it grows. Only the reader's own scrolling turns it off (they dragged away
    /// from the end) or back on (they scrolled back to it). Judging it from the geometry on every change stopped the
    /// following halfway through long replies: a growth step that landed between two scrolls looked like "not at the
    /// end" (iPhone 18 Pro Max Simulator, 14 Dec 2026: a six-part reply stayed at part 3).
    @State private var following = true
    @State private var atEnd = true
    @State private var dragging = false

    private struct Extent: Equatable {
        var height: CGFloat
        /// What is left of the screen for the chat: less with the keyboard up.
        var room: CGFloat
        var overflows: Bool
        var atEnd: Bool
    }

    func body(content: Content) -> some View {
        content.onScrollGeometryChange(for: Extent.self) { g in
            let end = g.contentSize.height + g.contentInsets.bottom
            return Extent(
                height: g.contentSize.height,
                room: g.containerSize.height - g.contentInsets.top - g.contentInsets.bottom,
                overflows: end + g.contentInsets.top > g.containerSize.height,
                atEnd: g.contentOffset.y + g.containerSize.height >= end - 40
            )
        } action: { before, now in
            overflows = now.overflows
            atEnd = now.atEnd
            // While the reader drags, their position decides; when they let go, follow again only at the end.
            if dragging { following = now.atEnd || !now.overflows; return }
            // The keyboard coming up hides the end just as a longer reply does (Try again was behind it, 24 Dec 2026).
            if following, now.overflows, now.height > before.height || now.room < before.room {
                proxy.scrollTo("end", anchor: .bottom)
            }
        }
        .onScrollPhaseChange { _, phase in
            dragging = phase == .interacting || phase == .decelerating
            if !dragging { following = atEnd || !overflows }
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: [Double].self) { g in
            let seen = g.containerSize.height - g.contentInsets.top - g.contentInsets.bottom
            return [g.contentOffset.y + g.contentInsets.top, seen, g.contentSize.height - seen]
        } action: { _, now in
            (place.y, place.screen, place.end) = (now[0], now[1], now[2])
        }
        .onReceive(asked) { way in
            following = way == .bottom   // where the scroll ends decides it after that (onScrollPhaseChange)
            withAnimation(.easeInOut(duration: 0.3)) {
                position.scrollTo(y: way.target(from: place.y, screen: place.screen, end: place.end))
            }
        }
        // A new message, the reader's own or the start of a reply, brings the end back into view wherever they were.
        .onChange(of: count) { _, _ in
            following = true
            if overflows { proxy.scrollTo("end", anchor: .bottom) }
        }
    }
}

/// The chat may be drawn past its list on every side (the bars float), but `above` says how far past its top.
private struct ChatClip: Shape {
    var above: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - 100, y: rect.minY - above, width: rect.width + 200, height: rect.height + above + 400))
    }
}

struct ContentView: View {
    #if SENSORS_ENABLED
    @MainActor private static func downloadTest(_ family: ModelFamily) async {
        let center = ModelDownloadCenter.shared
        if center.canDelete(family) {
            do { try await center.deleteModel(family); print("TF download: old copy deleted") } catch { print("TF download: delete failed \(error)"); return }
        }
        let began = Date()
        print("TF download: \(family.rawValue) start -> \(await center.start(family, allowCellular: false))")
        while true {
            try? await Task.sleep(for: .seconds(10))
            guard let s = center.snapshots[family] else { continue }
            print(String(format: "TF download: %@ %.2f of %.2f GB after %.0f s", "\(s.phase)", Double(s.doneBytes) / 1e9,
                         Double(s.totalBytes) / 1e9, Date().timeIntervalSince(began)))
            if s.phase == .installed { return }
            if case .failed = s.phase { return }
        }
    }
    #endif

    /// "LocalFrontier 0.4.4 (2612131537)", with "· TestFlight" for a TestFlight install.
    static let versionLine: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        let testFlight = Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
        return "LocalFrontier \(version) (\(build))" + (testFlight ? " · TestFlight" : "")
    }()

    @StateObject var chat = ChatSession()
    @StateObject var voice = VoiceChat()
    #if SENSORS_ENABLED
    @StateObject var sensors = PhoneSensors()
    @State private var showExperiments = false
    @State private var showPlaces = false
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @State var input = ""
    @State var showCheck = false
    @State private var showChats = false
    @ObservedObject var downloads = ModelDownloadCenter.shared
    @State var downloadFamily: ModelFamily?
    @State var showModels = false
    /// The question after a finished download: the text while it is up, and the model that is ready.
    @State var oldModels: String?
    @State var readyModel: ModelFamily?
    @State var showPicker = false
    @State var showSettings = false
    @State var showAcknowledgements = false
    @State var showCamera = false
    @State var showPhotoLibrary = false
    @State var showFileImporter = false
    #if targetEnvironment(simulator)
    @State private var simGame = ProcessInfo.processInfo.environment["TF_SIM_GAME"] == "1"
    #endif
    #if DEBUG
    @State private var pendantCamDemo = PendantCamera.demo
    #endif
    @State var readingDocument = false
    @StateObject var tipJar = TipJar()
    @ObservedObject var premium = Premium.shared
    @State var showPremium = false
    @StateObject var localAPI = LocalAPIServer()
    #if SENSORS_ENABLED
    @StateObject var room = RoomTalk()
    @StateObject var faceToFace = FaceToFace()
    @State private var openRooms: RoomsStart?
    @State private var roomCode: RoomCode?
    @State private var showFaceToFace = false
    #endif
    @State private var showRoomTalk = false
    @StateObject private var offline = OfflineWatch()
    @ObservedObject private var updates = AppUpdateCenter.shared
    /// The phone's thermal state (ProcessInfo), for the heat dot after a reply.
    @State private var thermal = ProcessInfo.processInfo.thermalState
    /// Whether the stats line shows the technical numbers under the plain-words line; a tap on the line toggles it.
    @AppStorage("tf.stats.technical") private var showTechnicalStats = true
    /// What the update bar says instead of its offer, after Update was tapped.
    @State private var updateNotice: String?
    @State private var showPersonalStart = false
    @State private var whatsNew: WhatsNewNotes?
    @State private var avatar = PersonalStore.loadAvatar()
    @Environment(\.horizontalSizeClass) private var widthClass
    /// On a phone's width the five buttons leave no room for the model's name: its logo opens the same menu, and with
    /// Canvas' full-screen button there the menu is in Settings > Models only.
    /// No place for the model's name between the buttons: the small logo opens the model list.
    private var tightBar: Bool { narrowBar || crowdedBar }
    /// Rooms takes a place in the top bar of a phone's width: with all buttons, Settings went into a "…" menu.
    private var crowdedBar: Bool {
        #if SENSORS_ENABLED
        widthClass == .compact
        #else
        false
        #endif
    }
    private var narrowBar: Bool {
        #if SENSORS_ENABLED
        return FaceToFace.offered && widthClass == .compact
        #else
        return false
        #endif
    }
    /// The Talk button on the face, while face to face is on.
    private var onTalk: (() -> Void)? {
        #if SENSORS_ENABLED
        return faceToFace.running && (!faceToFace.textOnly || faceToFace.someoneIsBusy) ? { faceToFace.letPersonSpeak() } : nil
        #else
        return nil
        #endif
    }
    /// HAL or the lobster; while the phones share a job, the co-work stage over it (Group mode builds only).
    private var stage: AnyView {
        let face = StageView(chat: chat, voice: voice, faceToFaceSpeaking: faceToFaceSpeaking, name: stageName,
                             onTalk: onTalk, listeningToPerson: listeningToPerson, busy: phonesBusy)
        #if SENSORS_ENABLED
        return AnyView(face.overlay { CoWorkOverlay(controller: faceToFace.coWorkStage) })
        #else
        return AnyView(face)
        #endif
    }

    private var phonesBusy: Bool {
        #if SENSORS_ENABLED
        return faceToFace.someoneIsBusy
        #else
        return false
        #endif
    }

    private var listeningToPerson: Bool {
        #if SENSORS_ENABLED
        return faceToFace.personHasFloor
        #else
        return false
        #endif
    }
    #if SENSORS_ENABLED
    /// Before a sheet that something outside the app asks for: SwiftUI shows one at a time.
    private func closeSheets() {
        showPhotoLibrary = false; showExperiments = false; showPlaces = false; showSettings = false; showCheck = false
        showPicker = false; showModels = false; showAcknowledgements = false; showTipJar = false; showPremium = false
        showChats = false; showLocalAPI = false; showWebSearch = false; showSlack = false; showPendant = false
        showOutlook = false; showModelList = false; showRoomTalk = false; openRooms = nil; showFaceToFace = false
        showPersonalStart = false; showCamera = false
        downloadFamily = nil; showGoogle = nil; whatsNew = nil; roomCode = nil
    }
    #endif
    /// Group mode on Text only: what is typed goes to both phones, also while they write.
    private var writingToGroup: Bool {
        #if SENSORS_ENABLED
        return faceToFace.writing
        #else
        return false
        #endif
    }
    private func stopGroup() {
        #if SENSORS_ENABLED
        faceToFace.letPersonSpeak()
        #endif
    }
    /// Face to face is speaking now, for the chat animation (StageView).
    private var faceToFaceSpeaking: Bool {
        #if SENSORS_ENABLED
        return faceToFace.speaking && !faceToFace.textOnly
        #else
        return false
        #endif
    }
    @State var showLocalAPI = false
    @State var showWebSearch = false
    @State var showSlack = false
    @State var showPendant = false
    /// The Google service sheet open now (Gmail, Google Calendar or Google Drive), if any.
    @State var showGoogle: GoogleService?
    @State var showOutlook = false
    @State var showModelList = false
    @State var showTipJar = false
    @FocusState var focused: Bool

    /// First-screen starters: each shows something a cloud chatbot can't (a live page made on the phone, a private file
    /// read on the phone) and opens the mode it needs.
    private enum StarterAction { case canvas, document, text }
    private struct Starter: Identifiable {
        let id: String   // label
        let icon: String
        let prompt: String
        let action: StarterAction
        /// Added to the prompt when it is sent, not shown on the card.
        var extra = ""
        var sentText: String { extra.isEmpty ? prompt : prompt + " " + extra }
    }
    /// The three fixed starters and the day's own one (DailyStarter, picked by the day of the year).
    private var starters: [Starter] {
        let today = DailyStarter.pick(for: Date())
        return fixedStarters + [Starter(id: "Today", icon: "sun.max", prompt: today.prompt,
                                        action: today.canvas ? .canvas : .text)]
    }
    private let fixedStarters = [
        Starter(id: "Build", icon: "hammer",
                prompt: "Build Tetris with touch controls, levels and a high score.", action: .canvas),
        // An ant farm, for the team's history (the first rooms were called Ant Farm).
        Starter(id: "Simulate", icon: "ant",
                prompt: "Simulate an ant farm: ants dig tunnels, follow pheromone trails and carry food home.", action: .canvas,
                extra: "Show this caption under the farm: \"A bit of history: LocalFrontier Rooms used to be called Ant Farm when first made.\""),
        Starter(id: "Ask privately", icon: "lock.doc",
                prompt: "Find the risky clauses in this contract and quote each one.", action: .document)
    ]

    private func runStarter(_ s: Starter) {
        switch s.action {
        case .canvas:
            // A document question left in the composer by a cancelled "Ask privately" goes away.
            if starters.contains(where: { $0.prompt == input }) { input = "" }
            chat.send(s.sentText, canvas: true)   // this answer only; the Canvas setting stays
        case .text:
            // A private question in plain words: Canvas goes off so the answer comes as text.
            if starters.contains(where: { $0.prompt == input }) { input = "" }
            chat.send(s.sentText, canvas: false)
        case .document:
            // The question waits in the composer; the reader picks a PDF or text file, then taps send.
            input = s.prompt   // a document question is always answered in words
            showFileImporter = true
        }
    }

    @State private var stageFull = false
    @AppStorage(Christmas.key) private var christmas = true

    /// The name this phone goes by on the stage: the room's, in builds that have rooms.
    private var stageName: String {
        #if SENSORS_ENABLED
        room.name
        #else
        ""
        #endif
    }

    var body: some View {
        NavigationStack {
            ZStack {
                backgroundBackdrop
                CanvasSplit(page: chat.canvasPage,
                            stage: chat.canvasMode ? stage : nil,
                            stageFull: $stageFull,
                            onClose: { chat.canvasPage = nil }, onStageClose: { chat.setCanvasMode(false) },
                            onOpen3D: crowdedBar && HologramCore.offered ? { chat.canvasPage = $0 } : nil, onFix: { _ = chat.send($0, canvas: true) }) {
                VStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            if chat.messages.isEmpty {
                                placeholder
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 20)
                                    .padding(.top, 24)
                                    .padding(.bottom, 16)
                            } else {
                                LazyVStack(spacing: 12) {
                                    ForEach(chat.messages) { msg in
                                        let streaming = chat.phase == .generating && !chat.servingLocalAPI && msg.id == chat.messages.last?.id
                                        Bubble(message: msg, modelName: chat.selectedModel.displayName, isStreaming: streaming,
                                               canRetry: chat.phase == .ready, onRetry: { chat.retry(msg) },
                                               onOpenCanvas: { html in
                                                   let i = chat.messages.firstIndex { $0.id == msg.id } ?? 0
                                                   chat.canvasPage = CanvasPage(html: html, prompt: chat.pagePrompt(before: i))
                                               },
                                               onOpenScene: { scene in
                                                   let i = chat.messages.firstIndex { $0.id == msg.id } ?? 0
                                                   chat.canvasPage = CanvasPage(html: "", prompt: chat.pagePrompt(before: i), threeD: .scene(scene))
                                               },
                                               onRemix: chat.phase == .ready ? { remix($0) } : nil,
                                               avatar: avatar)
                                            .id(msg.id)
                                    }
                                    Color.clear.frame(height: 6).id("end")
                                }
                                .padding(.horizontal, 14)
                                .padding(.top, 12)
                            }
                        }
                        .scrollDismissesKeyboard(.interactively)
                        // The bars float: the chat is drawn past the list's own frame, so it shows around them while
                        // scrolling. The frame itself stays below the navigation bar (FollowEnd says why it must).
                        .scrollClipDisabled()
                        // Not over the page, the face or a 3D object above it: a longer chat covered them.
                        .clipShape(ChatClip(above: chat.canvasMode || chat.canvasPage != nil ? 0 : 400))
                        // Keeps the list below the navigation bar instead of under it: FollowEnd says why.
                        .padding(.top, 0.5)
                        .modifier(FollowEnd(proxy: proxy, lastText: chat.messages.last?.text, count: chat.messages.count,
                                            asked: chat.scrollAsked))
                    }

                    if case .failed(let why) = chat.phase, !chat.messages.isEmpty {
                        loadFailedBar(why)
                    }
                    updateBar
                    draftHeadBar
                    #if SENSORS_ENABLED
                    RoomStrip(room: room) { openRooms = RoomsStart(room: .init(slug: room.slug, name: room.slug)) }
                    if FaceToFace.offered { FaceToFacePill(faceToFace: faceToFace) { showFaceToFace = true } }
                    #endif
                    telemetryBar
                    attachedPhotoStrip
                    attachedDocumentChip
                    CallTalkBar()
                    composerBar
                }
                // On an iPad or a wide window the chat keeps a readable width, centred (iPhone: the full width).
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
                }
                // The chat scrolls on under the floating bars; a fade behind the status bar keeps the clock readable.
                VStack(spacing: 0) {
                    LinearGradient(colors: [TFTheme.bg.opacity(0.95), TFTheme.bg.opacity(0)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 62)
                    Spacer(minLength: 0)
                }
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Button {
                        showPicker = true
                    } label: {
                        VStack(spacing: 1) {
                            HStack(spacing: 4) {
                                if tightBar {
                                    TensorFoldLogoIcon(size: 18)
                                } else {
                                    Text(chat.selectedModel.displayName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                }
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(TFTheme.lavender.opacity(0.8))
                            }
                            if !tightBar {
                                HStack(spacing: 4) {
                                    TensorFoldLogoIcon(size: 13)
                                    Text(widthClass == .compact ? "Powered by TensorFold" : "Powered by TensorFold · \(ThisDevice.name)")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(TFTheme.textMuted)
                                    ThinkOffHeartIcon(size: 11)
                                }
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 5)
                        .background(TFTheme.surface.opacity(0.9), in: Capsule())
                        .overlay(Capsule().stroke(TFTheme.border, lineWidth: 0.5))
                    }
                    .accessibilityLabel("Model: \(chat.selectedModel.displayName)")
                    .opacity(tightBar && chat.canvasMode ? 0 : 1)
                    .allowsHitTesting(!(tightBar && chat.canvasMode))
                    .disabled(chat.phase == .generating || chat.phase == .loading)
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        chat.newChat()
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .tint(TFTheme.lavender)
                    .disabled(chat.phase != .ready || chat.messages.isEmpty)
                    .accessibilityLabel("New chat")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showChats = true
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .tint(TFTheme.lavender)
                    .disabled(chat.phase == .generating)
                    .accessibilityLabel("Chats")
                }
                #if SENSORS_ENABLED
                ToolbarItem(placement: .topBarLeading) {
                    Button { openRooms = RoomsStart() } label: {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 14, weight: .medium))
                    }
                    .tint(TFTheme.lavender)
                    .accessibilityLabel("Rooms")
                }
                #endif
                ToolbarItem(placement: .topBarTrailing) {
                    // Canvas, in the top row too (16 Dec 2026): pages and the chat animation.
                    Button {
                        chat.setCanvasMode(!chat.canvasMode)
                    } label: {
                        Image(systemName: chat.canvasMode ? "play.rectangle.fill" : "play.rectangle")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(chat.canvasMode ? TFTheme.hotpink : TFTheme.lavender)
                    }
                    .accessibilityLabel(chat.canvasMode ? "Canvas on" : "Canvas off")
                }
                #if SENSORS_ENABLED
                if FaceToFace.offered {
                ToolbarItem(placement: .topBarTrailing) {
                    // Beside Canvas (16 Dec 2026).
                    Button {
                        faceToFace.setOn(!faceToFace.isOn)
                    } label: {
                        Text("\u{1F465}")
                            .font(.system(size: 15))
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(faceToFace.isOn ? AnyShapeStyle(TFTheme.userBubbleGradient) : AnyShapeStyle(Color.clear), in: Capsule())
                            .opacity(faceToFace.isOn ? 1 : 0.5)
                    }
                    .accessibilityLabel(faceToFace.isOn ? "Group mode on" : "Group mode off")
                }
                }
                #endif
                if chat.canvasMode {
                    // 3D samples and opening a 3D file, shown in Canvas (in the fold when half folded). With Rooms in the
                    // bar, a phone's width has room for one of the two: 3D is on the face, and here while a page is open.
                    if HologramCore.offered, !crowdedBar || chat.canvasPage != nil {
                        ToolbarItem(placement: .topBarTrailing) { Hologram3DMenu(onOpen: { chat.canvasPage = $0 }) }
                    }
                    if !HologramCore.offered || !crowdedBar || chat.canvasPage == nil {
                        ToolbarItem(placement: .topBarTrailing) {
                            // Beside Canvas, as on Android: the one on the face was not found (16 Dec 2026).
                            Button {
                                stageFull = true
                            } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(TFTheme.lavender)
                            }
                            .accessibilityLabel("Full screen")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 15.5, weight: .medium))
                            .foregroundStyle(TFTheme.lavender)
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .modifier(AgentToolSheets(runner: chat.agentRunner))
            .fullScreenCover(isPresented: $showCamera) {
                CameraCaptureSheet { img in
                    showCamera = false
                    if let img { chat.attachedImage = img }
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showPhotoLibrary) {
                PhotoLibrarySheet { img in
                    showPhotoLibrary = false
                    if let img { chat.attachedImage = img }
                }
                .ignoresSafeArea()
            }
            #if SENSORS_ENABLED
            .sheet(isPresented: $showExperiments) { ExperimentsView(sensors: sensors) }
            .sheet(isPresented: $showPlaces) { PlaceMemoryView(sensors: sensors) }
            #endif
            .sheet(isPresented: $showSettings) {
                SettingsView(
                    chat: chat,
                    voice: voice,
                    updates: updates,
                    localAPI: localAPI,
                    premium: premium,
                    tipJar: tipJar,
                    versionLine: Self.versionLine,
                    onOpenModels: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showModels = true } },
                    onOpenModelList: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showModelList = true } },
                    onOpenWebSearch: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showWebSearch = true } },
                    onOpenSlack: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showSlack = true } },
                    onOpenPendant: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showPendant = true } },
                    onOpenGoogle: { service in DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showGoogle = service } },
                    onOpenOutlook: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showOutlook = true } },
                    onOpenLocalAPI: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showLocalAPI = true } },
                    onOpenPersonalStart: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showPersonalStart = true } },
                    onOpenCheck: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showCheck = true } },
                    onRunEngineCheck: {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            showCheck = true
                            chat.greedyCheck()
                        }
                    },
                    onOpenAcknowledgements: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showAcknowledgements = true } },
                    onOpenPremium: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showPremium = true } },
                    onOpenTipJar: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showTipJar = true } },
                    onOpenRooms: {
                        #if SENSORS_ENABLED
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { openRooms = RoomsStart() }
                        #endif
                    },
                    onOpenRoomTalk: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showRoomTalk = true } },
                    onScanRoomCode: {
                        #if SENSORS_ENABLED
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { roomCode = RoomCode(text: nil) }
                        #endif
                    },
                    onOpenFaceToFace: {
                        #if SENSORS_ENABLED
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showFaceToFace = true }
                        #endif
                    },
                    onOpenExperiments: {
                        #if SENSORS_ENABLED
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showExperiments = true }
                        #endif
                    }
                )
                #if SENSORS_ENABLED
                .environmentObject(room)
                .environmentObject(faceToFace)
                #endif
            }
            .sheet(isPresented: $showCheck) {
                NavigationStack {
                    ZStack {
                        TFTheme.bg.ignoresSafeArea()
                        ScrollView {
                            let bodyText = chat.checkLines.joined(separator: "\n")
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 8) {
                                    TensorFoldLogoIcon(size: 18)
                                    Text(chat.checking ? "Checking against the expected answer..." : (chat.checkMatched ? "Exact: matches the expected answer" : "Different from the expected answer"))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(chat.checking ? TFTheme.lavender : (chat.checkMatched ? Color.green : TFTheme.hotpink))
                                }
                                Text(bodyText)
                                    .font(.system(.footnote, design: .monospaced))
                                    .foregroundStyle(TFTheme.textSoft)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(16)
                            .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
                            .padding()
                        }
                    }
                    .navigationTitle("Engine check")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbarColorScheme(.dark, for: .navigationBar)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            if !chat.checkLines.isEmpty {
                                Button("Copy") { UIPasteboard.general.string = chat.checkLines.joined(separator: "\n") }
                                    .tint(TFTheme.lavender)
                            }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { showCheck = false }
                                .tint(TFTheme.hotpink)
                        }
                    }
                }
                .preferredColorScheme(.dark)
            }
            .sheet(isPresented: $showPicker) {
                ModelPickerView(chat: chat, downloads: downloads, choose: { family in
                    chat.switchModel(to: family)
                    if offersDownload(family) {
                        // After the selector has gone: two sheets can't be up at once.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { downloadFamily = family }
                    }
                }, manage: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showModels = true } })
            }
            .sheet(item: $downloadFamily) { family in
                ModelDownloadSheet(family: family, chat: chat, downloads: downloads) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showSettings = true }
                }
            }
            .sheet(isPresented: $showModels) { ModelsSheet(chat: chat, downloads: downloads) }
            .sheet(isPresented: $showAcknowledgements) { AcknowledgementsView(downloads: downloads) }
            .sheet(isPresented: $showTipJar) { TipJarView(tipJar: tipJar) }
            .sheet(isPresented: $showPremium) { PremiumView(premium: premium) }
            .sheet(isPresented: $showChats) { ChatsSheet(chat: chat) }
            .sheet(isPresented: $showLocalAPI) { LocalAPIView(api: localAPI) }
            .sheet(isPresented: $showWebSearch) { WebSearchView(chat: chat) }
            .sheet(isPresented: $showSlack) { SlackView(chat: chat) }
            .sheet(isPresented: $showPendant) { HardwareView(chat: chat, api: localAPI) }
            .sheet(item: $showGoogle) { GoogleServiceView(chat: chat, service: $0) }
            .sheet(isPresented: $showOutlook) { OutlookView(chat: chat) }
            .sheet(isPresented: $showModelList) { ModelListView(chat: chat, downloads: downloads) }
            #if SENSORS_ENABLED
            .sheet(isPresented: $showRoomTalk) { RoomTalkSettingsView(room: room) }
            .sheet(item: $roomCode) { RoomConnectView(room: room, scanned: $0.text) }
            // The chat's own keyboard came back over a room, and what was typed there went to the private chat.
            .onChange(of: openRooms?.id) { _, id in if id != nil { focused = false; chat.dropMessageQuestion() } }
            .fullScreenCover(item: $openRooms) { RoomsView(room: room, modelName: chat.selectedModel.displayName, start: $0) }
            .sheet(isPresented: $showFaceToFace) { FaceToFaceSettingsView(faceToFace: faceToFace, room: room) }
            #endif
            .sheet(isPresented: $showPersonalStart, onDismiss: {
                // Swiped away counts as skipped: it is not shown again by itself.
                UserDefaults.standard.set(true, forKey: PersonalStore.shownKey)
            }) {
                PersonalStartSheet { showPersonalStart = false }
            }
            // Release notes on the first three opens of a new version (16 Dec 2026).
            .sheet(item: $whatsNew) { notes in
                WhatsNewSheet(notes: notes) { WhatsNewGate.stop(appVersion: notes.version, defaults: .standard) }
            }
            #if targetEnvironment(simulator)
            // Simulator only: TF_SIM_GAME=1 opens the download game at launch, to try it without a download.
            .fullScreenCover(isPresented: $simGame) {
                DownloadGameView(family: chat.selectedModel, downloads: downloads) { simGame = false }
            }
            #endif
            #if DEBUG
            // TF_PENDANT_CAM_DEMO=1 opens the pendant's live view at launch with drawn pictures.
            .fullScreenCover(isPresented: $pendantCamDemo) { PendantCameraView(api: localAPI) }
            #endif
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.pdf, .plainText], allowsMultipleSelection: false) { result in
                attachDocument(result)
            }
            .onChange(of: downloads.changes) { _, _ in modelsChanged() }
            .onChange(of: downloads.justReady) { _, ready in
                useIfNoneLoads(ready)
                askAboutOldModels(ready)
            }
            .alert("\(readyModel?.displayName ?? "The model") is ready", isPresented: Binding(
                get: { oldModels != nil }, set: { if !$0 { oldModels = nil } })) {
                Button("Keep all", role: .cancel) {}
                Button("Choose what to delete") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showModels = true }
                }
            } message: { Text(oldModels ?? "") }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            voice.attach(chat)
            #if SENSORS_ENABLED
            sensors.isModelReady = { chat.phase == .ready && voice.mode == .idle }
            chat.onPlaceTool = { [sensors] call in await sensors.runTool(call) }
            chat.prepareEnvironment = { [sensors] in await EnvironmentReader.prepare(sensors: sensors) }
            chat.environmentReading = { [sensors, chat] in
                if EnvironmentReader.willAskPermission {
                    // Said before iOS asks (16 Dec 2026), and left on screen a moment before the dialog.
                    chat.messages.append(ChatMessage(role: .note, text: EnvironmentReader.permissionNote))
                    try? await Task.sleep(for: .seconds(2.5))
                }
                return await EnvironmentReader.read(sensors: sensors, online: chat.webSearchOn)
            }
            chat.phoneStatusReading = { [faceToFace] in
                faceToFace.phoneStatusSummary()
            }
            sensors.onModelEvent = { event in
                showExperiments = false
                chat.send(event)
            }
            #endif
            chat.load()
            localAPI.chat = chat
            localAPI.ownerBusy = { [voice] in voice.inConversation || voice.aboutToListen }
            #if VOICE_REMOTE
            #if SENSORS_ENABLED
            chat.othersNeedModel = { [localAPI, faceToFace] in (localAPI.enabled, faceToFace.isOn || faceToFace.running) }
            #else
            chat.othersNeedModel = { [localAPI] in (localAPI.enabled, false) }
            #endif
            #endif
            #if SENSORS_ENABLED
            room.sceneActive(scenePhase == .active)
            room.attach(chat: chat, voice: voice)
            faceToFace.sceneActive(scenePhase == .active)
            faceToFace.attach(chat: chat, voice: voice, room: room)
            let sonarWillStart = sensors.sonar.willStart
            sensors.sonar.willStart = { [faceToFace] in sonarWillStart?(); faceToFace.setOn(false) }
            #endif
            // The first-run sheet, once; never in a headless run.
            let env = ProcessInfo.processInfo.environment
            if RemoteSetupGuide.wasInterrupted() {
                // Remote's guide was open when iOS closed the app for a changed permission: it goes on, before other sheets.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { showPendant = true }
            } else if !UserDefaults.standard.bool(forKey: PersonalStore.shownKey), env["TF_AUTOCHAT"] == nil,
               env["TF_QWEN4_AUTOCHAT"] == nil, env["TF_SIM_GAME"] == nil, env["TF_SIM_SETTINGS"] == nil {
                showPersonalStart = true
            } else if env["TF_AUTOCHAT"] == nil, env["TF_QWEN4_AUTOCHAT"] == nil, env["TF_SIM_GAME"] == nil,
                      env["TF_SIM_SETTINGS"] == nil, let notes = WhatsNewNotes.bundled,
                      WhatsNewGate.shouldShow(appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
                                              notesVersion: notes.version, defaults: .standard) {
                // Not on an open that shows the first-run sheet: one sheet at a time.
                whatsNew = notes
            }
            #if targetEnvironment(simulator)
            if env["TF_SIM_SETTINGS"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showSettings = true }
            }
            if env["TF_SIM_SETTINGS"] == "hardware" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showPendant = true }
            }
            #endif
            localAPI.sceneActive(scenePhase == .active)
            #if SENSORS_ENABLED
            // Test builds only: TF_AUTODOWNLOAD=<model> does what Delete and then Download do on the model screen.
            if let name = env["TF_AUTODOWNLOAD"], let family = ModelFamily(rawValue: name) {
                Task { await Self.downloadTest(family) }
            }
            #endif
        }
        // The personal sheet saved, here or on the download screen: its selfie shows and the model gets the answers.
        .onReceive(NotificationCenter.default.publisher(for: PersonalStore.changed)) { _ in
            avatar = PersonalStore.loadAvatar()
            chat.personalChanged()
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: DispatchQueue.main)) { _ in thermal = ProcessInfo.processInfo.thermalState }
        // Room listening keeps its words out of the composer (they go to the room).
        .onChange(of: voice.transcript) { _, heard in if !voice.listeningForRoom { input = heard } }
        .onChange(of: input) { _, _ in localAPI.noteOwnerTyping(hasDraft) }
        #if SENSORS_ENABLED
        .onChange(of: voice.mode) { _, mode in if mode != .idle { sensors.stopSounds(); sensors.sonar.stop() } }
        // The iPhone's own camera read a Rooms code: other sheets close first, one sheet at a time.
        .onOpenURL { url in
            guard url.scheme?.lowercased() == RoomPhoneLink.scheme else { return }
            closeSheets()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { roomCode = RoomCode(text: url.absoluteString) }
        }
        // Face to face and the sensors' own microphone users never run together.
        .onChange(of: faceToFace.running) { _, on in if on { sensors.stopSounds(); sensors.sonar.stop() } }
        #endif
        .onChange(of: scenePhase) { _, phase in
            #if SENSORS_ENABLED
            sensors.sceneActive(phase == .active)
            #endif
            localAPI.sceneActive(phase == .active)
            #if SENSORS_ENABLED
            room.sceneActive(phase == .active)
            faceToFace.sceneActive(phase == .active)
            #endif
            if phase == .active { Task { await tipJar.load(); await premium.load(); await premium.refresh(); bridgeDay() } }
        }
        .task { await tipJar.load(); await premium.load(); await premium.refresh(); bridgeDay() }
        // A bridge was asked for after the free day, or the day has just ended.
        .onChange(of: premium.asking) { _, on in if on { premium.asking = false; showPremium = true } }
    }

    private func bridgeDay() {
        premium.bridgeDay(connected: chat.slackOn || (chat.outlookOn && OutlookKeychain.builtInClientId)
                          || (GmailKeychain.builtInClientId && GoogleService.allCases.contains(where: chat.googleOn)))
    }

    private func attachDocument(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure(let error) = result {
                chat.messages.append(ChatMessage(role: .note, text: "⚠️ \(error.localizedDescription)"))
            }
            return
        }
        readingDocument = true
        Task {
            let loaded = await Task.detached(priority: .userInitiated) { Result { try AttachedDocument.load(from: url) } }.value
            readingDocument = false
            switch loaded {
            case .success(let doc): chat.attachedDocument = doc
            case .failure(let error): chat.messages.append(ChatMessage(role: .note, text: "⚠️ \(error.localizedDescription)"))
            }
        }
    }

    private var backgroundBackdrop: some View {
        ZStack {
            TFTheme.bg
            RadialGradient(
                colors: [TFTheme.magenta.opacity(0.13), Color.clear],
                center: UnitPoint(x: 0.5, y: 0.02),
                startRadius: 10,
                endRadius: 340
            )
            RadialGradient(
                colors: [TFTheme.deepMagenta.opacity(0.09), Color.clear],
                center: UnitPoint(x: 0.88, y: 0.92),
                startRadius: 10,
                endRadius: 280
            )
        }
        .ignoresSafeArea()
    }

    private var statusDotColor: Color {
        switch chat.phase {
        case .ready: return Color(red: 0.30, green: 0.85, blue: 0.52)
        case .generating: return TFTheme.magenta
        case .loading, .idle: return TFTheme.hotpink
        case .failed: return Color.red
        }
    }

    private func heatColor(_ heat: FriendlyStats.Heat) -> Color {
        switch heat {
        case .cool: return Color(red: 0.30, green: 0.85, blue: 0.52)
        case .warm: return Color(red: 1.0, green: 0.72, blue: 0.20)
        case .hot: return Color.red
        }
    }

    /// "about 7 words a second  ● cool": from the last reply's measured decode speed and the thermal state now.
    private func friendlyLine(_ words: String) -> some View {
        let heat = FriendlyStats.heat(thermalState: thermal.rawValue)
        return HStack(spacing: 8) {
            Text(words)
                .font(.caption.weight(.semibold))
                .foregroundStyle(TFTheme.textSoft)
            HStack(spacing: 4) {
                Circle().fill(heatColor(heat)).frame(width: 7, height: 7)
                Text(heat.label)
                    .font(.caption2)
                    .foregroundStyle(TFTheme.textMuted)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Phone is \(heat.label)")
        }
        .lineLimit(1)
    }

    /// "LocalFrontier X is out", once per version and only while Check for updates is on.
    @ViewBuilder private var updateBar: some View {
        if let version = updates.offered {
            HStack(spacing: 10) {
                Text("LocalFrontier \(version) is out")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TFTheme.lavender)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Not now") { updates.notNow() }
                    .font(.system(size: 13))
                    .foregroundStyle(TFTheme.textMuted)
                Button("Update") { updates.update() }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TFTheme.hotpink)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 0.5))
            .padding(.horizontal, 12).padding(.top, 6)
            .accessibilityElement(children: .contain)
        }
    }

    /// The model works but lacks the current MTP draft head: an optional download that makes replies faster.
    @ViewBuilder private var draftHeadBar: some View {
        let family = chat.selectedModel
        let snap = downloads.snapshot(family)
        if let bytes = chat.draftHeadUpdateBytes {
            HStack(spacing: 10) {
                Text(snap.isBusy
                     ? "Updating: \(PlainFormat.bytes(max(0, snap.doneBytes - (snap.totalBytes - bytes)))) of \(PlainFormat.bytes(bytes))"
                     : updateNotice ?? "Update available: \(PlainFormat.bytes(bytes)) download, makes replies faster")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TFTheme.lavender)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !snap.isBusy, updateNotice != Self.checkingModel {
                    Button("Not now") { chat.dismissDraftHeadUpdate() }
                        .font(.system(size: 13))
                        .foregroundStyle(TFTheme.textMuted)
                    Button("Update") { startUpdate(family, allowCellular: snap.allowCellular) }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TFTheme.hotpink)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 0.5))
            .padding(.horizontal, 12).padding(.top, 6)
            .accessibilityElement(children: .contain)
        }
    }

    private static let checkingModel = "Checking the model files..."

    /// The files are hashed first (seconds); then the update runs, or the bar says why it does not.
    private func startUpdate(_ family: ModelFamily, allowCellular: Bool) {
        updateNotice = Self.checkingModel
        Task { @MainActor in
            switch await downloads.start(family, allowCellular: allowCellular) {
            case .started, .alreadyRunning, .alreadyInstalled: updateNotice = nil
            case .notPinned: updateNotice = "This update can not be downloaded yet."
            case .notEnoughSpace(let needed, let free):
                updateNotice = "Not enough free space for the update. Free up about \(PlainFormat.bytes(needed - free)) and try again."
            case .failed(let why): updateNotice = why
            }
        }
    }

    @ViewBuilder private var telemetryBar: some View {
        if !chat.status.isEmpty {
            let words = chat.phase == .ready ? chat.lastDecodeTokPerSec.flatMap { FriendlyStats.wordsLine(decodeTokPerSec: $0) } : nil
            HStack(spacing: 7) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 6, height: 6)
                    .shadow(color: statusDotColor.opacity(0.7), radius: 3)
                VStack(alignment: .leading, spacing: 2) {
                    if let words { friendlyLine(words) }
                    if words == nil || showTechnicalStats {
                        Text(localAPI.ownerIsNext ? "your message goes next, after this answer for your other device"
                             : voice.listensNext ? "the microphone opens next, after this answer for your other device" : chat.status)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(TFTheme.textMuted)
                            .lineLimit(3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { if words != nil { showTechnicalStats.toggle() } }
                if offline.isOffline {
                    Text("✈️ No internet needed")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(TFTheme.lavender)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(TFTheme.surfaceRaised, in: Capsule())
                        .accessibilityLabel("Offline: no internet needed")
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
            .padding(.horizontal, 12).padding(.top, 6)
        }
    }

    @ViewBuilder private var attachedPhotoStrip: some View {
        if let photo = chat.attachedImage {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    ZStack(alignment: .topTrailing) {
                        Image(uiImage: photo)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 52, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TFTheme.hotpink.opacity(0.45), lineWidth: 1))
                        Button {
                            chat.attachedImage = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(.white, Color.black.opacity(0.75))
                        }
                        .offset(x: 6, y: -6)
                        .accessibilityLabel("Remove photo")
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Point & Act — tap an action, speak, or type")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(TFTheme.lavender)
                        HStack(spacing: 6) {
                            ForEach(VisionResolutionPreset.allCases) { preset in
                                let selected = chat.visionPreset == preset
                                Button {
                                    chat.visionPreset = preset
                                } label: {
                                    Text(preset.label)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(selected ? .white : TFTheme.textMuted)
                                        .padding(.horizontal, 8).padding(.vertical, 3)
                                        .background(selected ? TFTheme.deepMagenta : TFTheme.surfaceRaised, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Spacer()
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(QuickPhotoAction.defaults) { action in
                            Button {
                                focused = false
                                input = ""
                                chat.send(action.prompt)
                            } label: {
                                Label(action.title, systemImage: action.icon)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 11).padding(.vertical, 6)
                                    .background(TFTheme.surfaceRaised, in: Capsule())
                                    .overlay(Capsule().stroke(TFTheme.hotpink.opacity(0.4), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(chat.phase != .ready)
                        }
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(TFTheme.surface.opacity(0.95))
            .overlay(alignment: .top) { Rectangle().fill(TFTheme.border).frame(height: 0.5) }
        }
    }

    @ViewBuilder private var attachedDocumentChip: some View {
        if let doc = chat.attachedDocument, let fit = chat.attachedDocumentFit {
            HStack(spacing: 10) {
                Image(systemName: "doc.text.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(TFTheme.hotpink)
                    .frame(width: 34, height: 40)
                    .background(TFTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(doc.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(documentDetail(doc, fit))
                        .font(.caption2)
                        .foregroundStyle(fit.truncated ? TFTheme.hotpink : TFTheme.textMuted)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Button {
                    chat.attachedDocument = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(TFTheme.textMuted, TFTheme.surfaceRaised)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove document")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.hotpink.opacity(0.4), lineWidth: 1))
            .padding(.horizontal, 12)
            .padding(.top, 8)
        } else if readingDocument {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(TFTheme.hotpink)
                Text("Reading document...")
                    .font(.caption)
                    .foregroundStyle(TFTheme.textMuted)
                Spacer()
            }
            .padding(.horizontal, 24).padding(.top, 8)
            .background(TFTheme.bg.opacity(0.95))
        }
    }

    /// "12 pages · about 2.9K tokens", or what part is read when the document is longer than the chat has room for.
    private func documentDetail(_ doc: AttachedDocument, _ fit: AttachedDocument.Fit) -> String {
        let tokens = "about " + Self.compactCount(fit.approxTokens) + " tokens"
        if fit.text.isEmpty { return "No room left in this chat: start a new chat" }
        let pages = doc.pageCount == 1 ? "1 page" : "\(doc.pageCount) pages"
        if !fit.truncated { return doc.isPDF ? "\(pages) · \(tokens)" : tokens }
        if !doc.isPDF { return "first part only · \(tokens)" }
        if fit.pages == 0 { return "part of page 1 of \(doc.pageCount) only · \(tokens)" }
        return "first \(fit.pages) of \(pages) only (context \(chat.activeContextTokens) tokens) · \(tokens)"
    }

    private static func compactCount(_ n: Int) -> String {
        n < 1000 ? "\(n)" : String(format: "%.1fK", Double(n) / 1000)
    }

    /// The load error and Retry over the composer, for a chat that already has messages (the empty chat shows them
    /// in its placeholder).
    private func loadFailedBar(_ why: String) -> some View {
        HStack(spacing: 10) {
            Text(why)
                .font(.footnote)
                .foregroundStyle(TFTheme.textSoft)
                .lineLimit(3)
            Spacer(minLength: 4)
            Button {
                chat.load()
            } label: {
                Text("Retry")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 7)
                    .background(TFTheme.userBubbleGradient, in: Capsule())
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.red.opacity(0.35), lineWidth: 1))
        .padding(.horizontal, 12).padding(.bottom, 6)
    }

    private var composerBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            // The small models read text only.
            if !chat.selectedModel.isPlain {
            Menu {
                Button {
                    showCamera = true
                } label: {
                    Label("Take Photo", systemImage: "camera")
                }
                Button {
                    showPhotoLibrary = true
                } label: {
                    Label("Choose Photo", systemImage: "photo.on.rectangle")
                }
            } label: {
                Image(systemName: chat.attachedImage != nil ? "camera.fill" : "camera")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(chat.attachedImage != nil ? TFTheme.hotpink : TFTheme.lavender)
                    .frame(width: 34, height: 34)
                    .background(TFTheme.surfaceRaised, in: Circle())
            }
            .disabled(chat.phase != .ready)
            .padding(.leading, 6)
            .padding(.vertical, 4)
            .accessibilityLabel("Add photo")
            }

            Menu {
                Button { showFileImporter = true } label: { Label("Attach PDF or text file", systemImage: "doc") }
                #if SENSORS_ENABLED
                Button { showPlaces = true } label: { Label("Place memory", systemImage: "mappin.and.ellipse") }
                #endif
            } label: {
                Image(systemName: "paperclip")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(chat.attachedDocument != nil ? TFTheme.hotpink : TFTheme.lavender)
                    .frame(width: 30, height: 34)
            }
            .disabled(chat.phase == .generating || readingDocument)
            .padding(.vertical, 4)
            .accessibilityLabel("Attach")

            TextField(composerPlaceholder, text: $input, axis: .vertical)
                .lineLimit(1...5)
                .font(.body)
                .foregroundStyle(.white)
                .tint(TFTheme.hotpink)
                .focused($focused)
                // Also while another device is answered: the owner's message goes before the ones that wait.
                .disabled(chat.phase != .ready && !((writingToGroup || chat.servingLocalAPI) && chat.phase == .generating))
                .onSubmit(send)
                .padding(.vertical, 8)
                .padding(.leading, 4)

            VoiceMicButton(voice: voice, canListen: chat.phase == .ready || chat.servingLocalAPI && !localAPI.ownerIsNext)
                .padding(.vertical, -1)
                .padding(.trailing, -6)

            let typedToGroup = writingToGroup && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            // Typed while another device is answered: Send, which waits for that answer, and then Stop again.
            let typedToGoNext = !writingToGroup && hasDraft && !localAPI.ownerIsNext && chat.servingLocalAPI && chat.phase == .generating
            if writingToGroup ? phonesBusy && !typedToGroup : chat.phase == .generating && !typedToGoNext {
                Button { if writingToGroup { stopGroup() } else if chat.stop() { voice.stopSpeaking() } } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(TFTheme.deepMagenta, in: Circle())
                        .shadow(color: TFTheme.magenta.opacity(0.4), radius: 6)
                }
                .padding(4)
                .accessibilityLabel("Stop generating")
            } else {
                let canSend = typedToGroup && chat.phase == .generating || typedToGoNext || chat.phase == .ready && hasDraft
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(canSend ? .white : TFTheme.textDim)
                        .frame(width: 34, height: 34)
                        .background {
                            if canSend {
                                Circle().fill(TFTheme.userBubbleGradient)
                            } else {
                                Circle().fill(TFTheme.surfaceRaised)
                            }
                        }
                }
                .disabled(!canSend)
                .padding(4)
                .accessibilityLabel("Send message")
                .accessibilityInputLabels(["Send message", "Send"])   // Voice Remote's "tap Send" wants a full name
            }
        }
        .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(focused ? TFTheme.hotpink.opacity(0.55) : TFTheme.border, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.4), radius: 10, y: 3)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .onChange(of: chat.attachedImage != nil || chat.attachedDocument != nil) { _, _ in localAPI.noteOwnerTyping(hasDraft) }
        .onChange(of: chat.phase) { _, phase in
            guard localAPI.ownerIsNext, phase != .generating else { return }
            if phase == .ready { send() }
            localAPI.ownerSent()   // not taken: it stays in the field, and the other devices go on
        }
    }

    private var hasDraft: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || chat.attachedImage != nil || chat.attachedDocument != nil
    }

    /// Opens the model selector from an empty chat.
    private var chooseModelButton: some View {
        Button { showPicker = true } label: {
            Text("Choose another model")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(TFTheme.lavender)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(TFTheme.surface, in: Capsule())
                .overlay(Capsule().stroke(TFTheme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("choose-model")
    }

    private var composerPlaceholder: String {
        if writingToGroup { return "Write to the group..." }
        if chat.attachedDocument != nil { return "Ask about it, or send to summarize..." }
        if chat.attachedImage != nil { return "Ask about this photo..." }
        return "Message \(chat.selectedModel.shortName)..."
    }

    @ViewBuilder var placeholder: some View {
        VStack(spacing: 16) {
            if christmas, !chat.canvasMode, Christmas.season() { ChristmasLobster() } else { ZStack {
                Circle()
                    .fill(TFTheme.magenta.opacity(0.14))
                    .frame(width: 78, height: 78)
                    .blur(radius: 10)
                Circle()
                    .fill(TFTheme.surface)
                    .frame(width: 64, height: 64)
                    .overlay(Circle().stroke(TFTheme.hotpink.opacity(0.35), lineWidth: 1))
                TensorFoldLogoIcon(size: 46)
            } }

            VStack(spacing: 6) {
                Text(chat.selectedModel.displayName)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)

                HStack(spacing: 6) {
                    TensorFoldLogoIcon(size: 15)
                    Text("Powered by TensorFold, \(ThisDevice.name) edition")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(TFTheme.lavender)
                    ThinkOffHeartIcon(size: 12)
                }
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(TFTheme.surfaceRaised, in: Capsule())
                .overlay(Capsule().stroke(TFTheme.hotpink.opacity(0.32), lineWidth: 1))

                Text(chat.selectedModel.isSmall ? chat.selectedModel.specSubtitle
                     : "\(chat.selectedModel.specSubtitle) · Cache \(EngineMemory.formatMB(chat.cacheMB))")
                    .font(.caption)
                    .foregroundStyle(TFTheme.textMuted)
                    .padding(.top, 2)

                if chat.selectedModel.isQwen4 {
                    Text(chat.fastMode
                         ? "Fast mode is on: faster, a little less exact. Exact mode is in Settings."
                         : "Exact mode is on. Fast mode (faster, a little less exact) is in Settings.")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(chat.fastMode ? TFTheme.hotpink : TFTheme.lavender)
                        .multilineTextAlignment(.center)
                        .padding(.top, 2)
                }
            }

            chooseModelButton

            switch chat.phase {
            case .idle, .loading:
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(TFTheme.hotpink)
                    Text("Loading \(chat.selectedModel.shortName) weights...")
                        .font(.subheadline)
                        .foregroundStyle(TFTheme.textSoft)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 1))

            case .failed(let why):
                VStack(spacing: 12) {
                    // Without the model, Download is the button to press; Retry is for a folder copied with a cable.
                    let missing = offersDownload(chat.selectedModel)
                    let coming = missing && downloads.snapshot(chat.selectedModel).phase != .idle
                    Text(coming ? "Tap for the download's details, and for what to set up meanwhile." : why)
                        .font(.footnote)
                        .foregroundStyle(TFTheme.textSoft)
                        .multilineTextAlignment(.center)
                    if missing {
                        Button {
                            downloadFamily = chat.selectedModel
                        } label: {
                            Text(downloads.snapshot(chat.selectedModel).phase == .idle
                                 ? "Download \(chat.selectedModel.shortName)"
                                 : "\(chat.selectedModel.shortName): \(downloads.pickerNote(chat.selectedModel))")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 22).padding(.vertical, 9)
                                .background(TFTheme.userBubbleGradient, in: Capsule())
                        }
                    }
                    if !coming {
                        Button {
                            chat.load()
                        } label: {
                            if missing {
                                Text("I copied it here myself: look again")
                                    .font(.footnote)
                                    .foregroundStyle(TFTheme.lavender)
                            } else {
                                Text("Retry")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 22).padding(.vertical, 9)
                                    .background(TFTheme.userBubbleGradient, in: Capsule())
                            }
                        }
                    }
                }
                .padding(16)
                .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.red.opacity(0.35), lineWidth: 1))

            case .ready, .generating where chat.servingLocalAPI:
                VStack(spacing: 8) {
                    ForEach(starters) { starter in
                        Button {
                            runStarter(starter)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: starter.icon)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(TFTheme.hotpink)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(starter.id)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Text(starter.prompt)
                                        .font(.footnote)
                                        .foregroundStyle(TFTheme.textSoft)
                                        .multilineTextAlignment(.leading)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: starter.action == .document ? "doc.badge.plus" : "arrow.up.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(TFTheme.hotpink.opacity(0.85))
                            }
                            .padding(.horizontal, 14).padding(.vertical, 11)
                            .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 2)
                .disabled(chat.servingLocalAPI)

            case .generating:
                EmptyView()
            }
        }
    }

    /// A remix chip under a page: sent as the next message in this chat, as if typed, with Canvas on.
    private func remix(_ text: String) {
        guard chat.phase == .ready else { return }
        focused = false
        chat.send(text, canvas: true)
    }

    func send() {
        #if SENSORS_ENABLED
        if faceToFace.writing {
            if chat.phase == .ready || chat.phase == .generating, faceToFace.typed(input) { input = "" }
            return
        }
        #endif
        if chat.phase == .generating, chat.servingLocalAPI, hasDraft {
            voice.dropListensNext()
            localAPI.ownerSendsNext()
            return
        }
        guard chat.phase == .ready else { return }
        // Sending while the mic is still listening is a spoken question: let the voice layer send it,
        // so the microphone is released and the answer is read aloud like any other voice turn.
        if voice.mode == .listening && !voice.listeningForRoom {
            voice.micTapped()
            return
        }
        if chat.send(input, byUser: true) { input = "" }
    }
}

/// The saved chats, newest first: tap one to open it, swipe to delete it.
struct ChatsSheet: View {
    @ObservedObject var chat: ChatSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if chat.savedChats.isEmpty {
                    Text("No saved chats yet. Every chat is kept here, also after you start a new one.")
                        .font(.footnote)
                        .foregroundStyle(TFTheme.textMuted)
                        .multilineTextAlignment(.center)
                        .padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(chat.savedChats) { c in
                            Button {
                                chat.openChat(c.id)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(c.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(TFTheme.textSoft)
                                        .lineLimit(2)
                                    Text(c.updated.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption)
                                        .foregroundStyle(TFTheme.textMuted)
                                }
                            }
                            .disabled(chat.phase == .generating)
                            .listRowBackground(TFTheme.surface)
                        }
                        .onDelete { rows in
                            for i in rows { chat.deleteChat(chat.savedChats[i].id) }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(TFTheme.bg)
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

extension WhatsNewNotes: Identifiable {
    public var id: String { version }
}
