import SwiftUI
import WebKit

/// Chat animations (16 Dec 2026): with Canvas on, the Canvas pane shows a face, HAL's eye or ClawWatch's
/// orange lobster, that listens, thinks and speaks with the chat, and the code the model is writing.
/// Resources/stage.html draws it (the Android app shows the same page); this view only tells it what is happening.
///
/// CanvasSplit handles folding across the full window, before the stage is sized.
enum StageAvatar: String, CaseIterable, Identifiable {
    case hal, lobster
    var id: String { rawValue }
    var title: String { self == .hal ? "HAL eye" : "Orange lobster" }
    static let key = "tf.stage.avatar"
    static var saved: StageAvatar { StageAvatar(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .hal }
}

/// HAL's eye colors: red, and the ThinkOff colors (yellow, orange and the greens from the ThinkOff app's
/// thinkoff_yellow, thinkoff_orange, thinkoff_green_light and thinkoff_green).
enum StageEyeColor: String, CaseIterable, Identifiable {
    case red = "#ff1a1a", magenta = "#ff00ff", hotPink = "#ff69b4", lavender = "#e6b8ff"
    case yellow = "#ffdd00", orange = "#ff8800", lime = "#99dd00", royalGreen = "#55aa00"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .red: return "Red"
        case .magenta: return "Magenta"
        case .hotPink: return "Hot pink"
        case .lavender: return "Lavender"
        case .yellow: return "Yellow"
        case .orange: return "Orange"
        case .lime: return "Lime green"
        case .royalGreen: return "Royal green"
        }
    }
    var color: Color {
        switch self {
        case .red: return Color(red: 1, green: 0.1, blue: 0.1)
        case .magenta: return TFTheme.magenta
        case .hotPink: return TFTheme.hotpink
        case .lavender: return TFTheme.lavender
        case .yellow: return Color(red: 1, green: 0xdd / 255, blue: 0)
        case .orange: return Color(red: 1, green: 0x88 / 255, blue: 0)
        case .lime: return Color(red: 0x99 / 255, green: 0xdd / 255, blue: 0)
        case .royalGreen: return Color(red: 0x55 / 255, green: 0xaa / 255, blue: 0)
        }
    }
    static let key = "tf.stage.eyeColor"
    /// The lobster's color, from the same list; orange by default (16 Dec 2026).
    static let lobsterKey = "tf.stage.lobsterColor"
    static var saved: StageEyeColor { StageEyeColor(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .red }
}

/// The face's colors as a row of dots, for full screen. Each face keeps its own.
struct StageColorDots: View {
    @AppStorage(StageAvatar.key) private var avatar = StageAvatar.hal.rawValue
    @AppStorage(StageEyeColor.key) private var eye = StageEyeColor.red.rawValue
    @AppStorage(StageEyeColor.lobsterKey) private var lobsterColor = StageEyeColor.orange.rawValue
    var onPick: () -> Void = {}

    var body: some View {
        let hal = avatar == StageAvatar.hal.rawValue
        HStack(spacing: 10) {
            ForEach(StageEyeColor.allCases) { c in
                Button {
                    if hal { eye = c.rawValue } else { lobsterColor = c.rawValue }
                    onPick()
                } label: {
                    Circle().fill(c.color).frame(width: 28, height: 28)
                        .overlay(Circle().stroke(.white, lineWidth: (hal ? eye : lobsterColor) == c.rawValue ? 3 : 0))
                }
                .accessibilityLabel(c.title)
            }
        }
        .buttonStyle(.plain)
    }
}

/// The code window on top of the face (a tester: "have toggle for the text on top"); on by default.
enum StageCode {
    static let key = "tf.stage.showCode"
}

extension EnvironmentValues {
    @Entry var stageLayout: StageLayout = .folded
    /// Only the face, over the whole screen: no code window.
    @Entry var stageFull = false
    /// Half folded with the hinge upright, like a book: the face on the left, the text on the right.
    @Entry var stageSide = false
}

struct StageView: View {
    @ObservedObject var chat: ChatSession
    @ObservedObject var voice: VoiceChat
    /// Face to face is taking its turn: it speaks with its own voice, not VoiceChat's.
    var faceToFaceSpeaking = false
    /// What this phone calls itself, over its own bubbles.
    var name = ""
    /// Face to face's Talk button: both phones stop and listen. nil while it is off.
    var onTalk: (() -> Void)?
    var listeningToPerson = false
    /// A phone talks or thinks: the button says Stop.
    var busy = false
    @AppStorage(StageAvatar.key) private var avatar = StageAvatar.hal.rawValue
    @AppStorage(StageEyeColor.key) private var eye = StageEyeColor.red.rawValue
    @AppStorage(StageEyeColor.lobsterKey) private var lobsterColor = StageEyeColor.orange.rawValue
    @AppStorage(StageCode.key) private var showCode = true
    @AppStorage(Christmas.key) private var christmas = true
    @Environment(\.stageLayout) private var layout
    @Environment(\.stageFull) private var full
    @Environment(\.stageSide) private var side

    private var state: String {
        switch voice.mode {
        case .listening: return "listening"
        // The lips move only once the voice is heard; before that (the chirp, the voice starting) it's thinking.
        case .speaking: return voice.audible ? "speaking" : "thinking"
        case .idle:
            if faceToFaceSpeaking || chat.phase == .generating { return "thinking" }
            return voice.faceToFaceListening ? "listening" : "idle"
        }
    }

    /// The code being written, or the last reply's. Not its words: those are in the chat already, and a tester saw
    /// them scroll over the face (17 Dec 2026).
    private var code: String {
        guard let last = chat.messages.last(where: { $0.role == .assistant }) else { return "" }
        return CanvasCore.codeShown(last.text, writing: chat.phase == .generating)
    }

    /// How far the page being written is, for under the face.
    private var note: String {
        guard chat.phase == .generating, let last = chat.messages.last(where: { $0.role == .assistant }) else { return "" }
        return CanvasCore.pageNote(last.text)
    }

    /// The talk's last lines for the half the face leaves free, as JSON: "🗨 Fold8: ..." is another speaker's line.
    private var talk: String {
        guard full else { return "[]" }
        let lines: [[String: Any]] = chat.messages.suffix(14).compactMap { m in
            let text = m.text.components(separatedBy: "```").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard m.role != .note, !text.isEmpty else { return nil }
            if m.role == .assistant { return ["who": name, "text": text, "me": true] }
            guard text.hasPrefix("\u{1F5E8} "), let colon = text.range(of: ": ") else { return ["who": "person", "text": text, "me": false] }
            return ["who": String(text[text.index(text.startIndex, offsetBy: 2) ..< colon.lowerBound]),
                    "text": String(text[colon.upperBound...]), "me": false]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: Array(lines.suffix(6)), options: .sortedKeys) else { return "[]" }
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    var body: some View {
        // In half mode the entire other pane is already the live chat and code.
        // Splitting the smaller web view a second time would put both halves above the hinge.
        StageWebView(state: state, code: code, layout: layout == .half && !full ? "folded" : layout.rawValue,
                     avatar: avatar, eye: eye, lobsterColor: lobsterColor, showCode: showCode && !full, full: full, side: side, talk: talk, note: note,
                     mood: voice.mode == .speaking ? voice.heardMood.face : "calm", christmas: christmas ? "auto" : "off")
            .accessibilityLabel("Chat animation")
            .accessibilityHint("Double tap for the next layout")
        .background(Color.black)
        .overlay(alignment: full ? .bottom : .bottomLeading) {
            if let onTalk {
                Button(action: onTalk) {
                    Label(listeningToPerson ? "Listening to you…" : busy ? "Stop" : "Talk",
                          systemImage: busy && !listeningToPerson ? "stop.fill" : "mic.fill")
                        .font(.body.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 20).frame(height: 48)
                        .background(listeningToPerson ? TFTheme.hotpink : busy ? Color(red: 0.83, green: 0.18, blue: 0.18)
                                    : Color(white: 0.18).opacity(0.85), in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.35)))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Stops both phones so they listen to you")
                .padding(.bottom, full ? 22 : 8).padding(.leading, full ? 0 : 8)
            }
        }
    }
}

/// This phone's own loudness while it speaks (FaceToFaceAudio measures it), straight to the page on screen: ten times a
/// second is too often for a view update. Main thread.
@MainActor enum StageLevels {
    private final class Page { weak var view: WKWebView?; init(_ v: WKWebView) { view = v } }
    private static var pages: [Page] = []

    static func add(_ view: WKWebView) { pages = pages.filter { $0.view != nil && $0.view !== view } + [Page(view)] }

    static func send(_ levels: [Float], _ step: Int) {
        let list = levels.map { String(format: "%.5f", $0) }.joined(separator: ",")
        for p in pages { p.view?.evaluateJavaScript("stage.levels([\(list)],\(step))", completionHandler: nil) }
    }
}

/// The page, loaded once from the app bundle; every change after that is a stage.* call.
struct StageWebView: UIViewRepresentable {
    let state: String
    let code: String
    let layout: String
    let avatar: String
    let eye: String
    let lobsterColor: String
    let showCode: Bool
    var full = false
    var side = false
    var talk = "[]"
    var note = ""
    var mood = "calm"
    var christmas = "auto"

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        view.navigationDelegate = context.coordinator
        if let url = Bundle.main.url(forResource: "stage", withExtension: "html") {
            view.loadFileURL(url, allowingReadAccessTo: url)
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.apply(self, to: view)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private var loaded = false
        private var pending: StageWebView?
        private var sent: [String: String] = [:]
        private var sentShowCode: Bool?
        private var sentFull = ""
        private var sentTalk = "[]"

        func apply(_ s: StageWebView, to view: WKWebView) {
            guard loaded else { pending = s; return }
            send("avatar", s.avatar, view)
            send("color", s.eye, view)
            send("lobsterColor", s.lobsterColor, view)
            send("layout", s.layout, view)
            send("set", s.state, view)
            send("mood", s.mood, view)
            send("christmas", s.christmas, view)
            send("code", s.code, view)
            send("note", s.note, view)
            if sentFull != "\(s.full), \(s.side)" {
                sentFull = "\(s.full), \(s.side)"
                view.evaluateJavaScript("stage.full(\(sentFull))", completionHandler: nil)
            }
            if sentTalk != s.talk {
                sentTalk = s.talk
                view.evaluateJavaScript("stage.talk(\(s.talk))", completionHandler: nil)
            }
            if sentShowCode != s.showCode {
                sentShowCode = s.showCode
                view.evaluateJavaScript("stage.showCode(\(s.showCode))", completionHandler: nil)
            }
        }

        /// One call per changed value; the code goes as a JSON string, so any text is safe.
        private func send(_ name: String, _ value: String, _ view: WKWebView) {
            guard sent[name] != value else { return }
            sent[name] = value
            guard let data = try? JSONSerialization.data(withJSONObject: [value]),
                  let json = String(data: data, encoding: .utf8) else { return }
            view.evaluateJavaScript("stage.\(name)(\(json)[0])", completionHandler: nil)
        }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            StageLevels.add(view)
            if let p = pending { pending = nil; apply(p, to: view) }
        }

        /// Nothing but the bundled page loads here.
        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url?.isFileURL == true ? .allow : .cancel)
        }
    }
}

/// Settings: which face the chat animation shows, its color (HAL's eye or the lobster), and whether the code
/// window is on top.
struct StageSettingsRow: View {
    @AppStorage(StageAvatar.key) private var avatar = StageAvatar.hal.rawValue
    @AppStorage(StageEyeColor.key) private var eye = StageEyeColor.red.rawValue
    @AppStorage(StageEyeColor.lobsterKey) private var lobsterColor = StageEyeColor.orange.rawValue
    @AppStorage(StageCode.key) private var showCode = true
    private let columns = Array(repeating: GridItem(.fixed(28), spacing: 10), count: 8)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Chat animation", selection: $avatar) {
                ForEach(StageAvatar.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            let hal = avatar == StageAvatar.hal.rawValue
            let chosen = hal ? eye : lobsterColor
            Text(hal ? "Eye color" : "Lobster color").font(.subheadline).foregroundStyle(TFTheme.textMuted)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                ForEach(StageEyeColor.allCases) { c in
                    Button { if hal { eye = c.rawValue } else { lobsterColor = c.rawValue } } label: {
                        Circle().fill(c.color).frame(width: 26, height: 26)
                            .overlay(Circle().stroke(.white, lineWidth: chosen == c.rawValue ? 2.5 : 0))
                    }
                    .accessibilityLabel(c.title)
                    .accessibilityAddTraits(chosen == c.rawValue ? .isSelected : [])
                }
            }
            .buttonStyle(.plain)
            Toggle("Code window on top", isOn: $showCode)
                .font(.subheadline)
                .tint(TFTheme.magenta)
        }
    }
}
