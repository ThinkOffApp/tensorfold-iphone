import SwiftUI
import WebKit

/// Puts a Canvas page beside the chat while one is open: on top of the chat in portrait (the page gets the upper part,
/// the chat and its composer stay below), and to the right of it in landscape and on a wide iPad window. The chat keeps
/// its place in the layout either way, so opening, closing or rotating does not reset its scroll position or the text
/// being typed.
struct CanvasSplit<Chat: View>: View {
    let page: CanvasPage?
    /// Shown in the page's place while no page is open (the chat animation, with Canvas on).
    var stage: AnyView? = nil
    /// Only the face, over the whole screen; the top bar's button and the one on the face both set it.
    @Binding var stageFull: Bool
    let onClose: () -> Void
    /// Switches Canvas off, from the ✕ on the face (17 Dec 2026: "how do i close the canvas?").
    var onStageClose: (() -> Void)? = nil
    /// Opens a 3D sample or file from the face, where the top bar has no place for that menu (a phone's width).
    var onOpen3D: ((CanvasPage) -> Void)? = nil
    /// Sends Fix it's message (the page's script error) to the model as the next chat message.
    var onFix: ((String) -> Void)? = nil
    @ViewBuilder let chat: Chat
    @State private var fullScreen: CanvasPage?

    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var picked: StagePick?

    // The fold can change without a resize. Read the system region on the whole
    // window here: neither already-split child is guaranteed to overlap the crease.
    private func pose(_ geo: GeometryProxy) -> (layout: StageLayout, division: CGRect?) {
        var division: CGRect?
        var inner = false
        #if compiler(>=6.4) && !PRE_DUO_SDK
        if #available(iOS 27.1, *) {
            division = geo.reservedRegions(kind: .division).first?.frame
            inner = !geo.reservedRegions(kind: .division, options: .includeInactive).isEmpty
        }
        #endif
        return (.automatic(regular: widthClass == .regular, hasInnerDisplay: inner, division: division), division)
    }

    var body: some View {
        GeometryReader { geo in
            let pose = pose(geo)
            // 3D content, half folded across the screen: it takes both panels, over the chat (which keeps its state).
            let fold3D = page?.threeD != nil && fullScreen == nil && pose.division.map { $0.width > $0.height } == true
            let shown = !fold3D && (page != nil || stage != nil)
            let shape = CanvasPartition(size: geo.size, division: pose.division, pick: page == nil && stage != nil ? picked : nil)
            let wide = shape.sideBySide
            let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                if shown, !wide {
                    top.frame(height: shape.first)
                    Rectangle().fill(TFTheme.border).frame(height: shape.gap)
                }
                chat.frame(width: shown && wide ? shape.first : nil)
                if shown, wide {
                    Rectangle().fill(TFTheme.border).frame(width: shape.gap)
                    top
                }
            }
            .accessibilityHidden(fold3D)   // covered by the 3D scene below
            .animation(.easeInOut(duration: 0.25), value: picked)
            .environment(\.stageLayout, picked == nil ? pose.layout : .folded)
            .onChange(of: pose.layout) { _, _ in picked = nil }
            .overlay {
                if fold3D, let page, let threeD = page.threeD {
                    // The scene takes the whole window; its own buttons stay below the app's top bar, which is drawn
                    // over it and took their taps.
                    HologramCanvasView(content: threeD, onClose: onClose, fullWindow: true,
                                       topInset: geo.safeAreaInsets.top, bottomInset: geo.safeAreaInsets.bottom)
                        .id(page.id)
                        .ignoresSafeArea()
                }
            }
        }
        .fullScreenCover(item: $fullScreen) { CanvasView(page: $0, onFix: onFix) }
        .fullScreenCover(isPresented: $stageFull) { if let stage { StageFullScreen(content: stage) } }
        // A finished page, or Canvas switched off, ends it.
        .onChange(of: page?.id) { _, id in if id != nil { stageFull = false } }
        .onChange(of: stage == nil) { _, gone in if gone { stageFull = false } }
    }

    @ViewBuilder private var top: some View {
        if let page {
            pane(page)
        } else if let stage {
            StageControls(picked: $picked, content: stage, onClose: onStageClose, onOpen3D: onOpen3D) { stageFull = true }
        }
    }

    private func pane(_ page: CanvasPage) -> some View {
        CanvasView(page: page, onClose: onClose, onExpand: { fullScreen = page }, onFix: onFix)
            .id(page.id)
    }
}

/// The person's own split of the window, and the buttons on the face.
private struct StageControls: View {
    @Binding var picked: StagePick?
    let content: AnyView
    var onClose: (() -> Void)? = nil
    var onOpen3D: ((CanvasPage) -> Void)? = nil
    let onFull: () -> Void

    var body: some View {
        content
            .simultaneousGesture(TapGesture(count: 2).onEnded { picked = StagePick.after(picked) })
            .overlay(alignment: .topLeading) {
                Menu {
                    Picker("Layout", selection: $picked) {
                        Text("Automatic").tag(StagePick?.none)
                        Text("Big face").tag(StagePick?.some(.big))
                        Text("Half and half").tag(StagePick?.some(.half))
                        Text("Small face").tag(StagePick?.some(.small))
                    }
                } label: {
                    Image(systemName: picked == .half ? "rectangle.split.1x2" : "rectangle.3.group")
                        .foregroundStyle(.white)
                        .padding(9)
                        .background(.black.opacity(0.65), in: Circle())
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Canvas layout")
                .padding(4)
            }
            .overlay(alignment: .topLeading) {
                if let onOpen3D {
                    Hologram3DMenu(onOpen: onOpen3D, onFace: true)
                        .padding(4)
                        .padding(.leading, 46)
                }
            }
            .overlay(alignment: .topTrailing) {
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(9)
                            .background(.black.opacity(0.65), in: Circle())
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Close canvas")
                    .padding(4)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Button(action: onFull) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .foregroundStyle(.white)
                        .padding(9)
                        .background(.black.opacity(0.65), in: Circle())
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Full screen")
                .padding(4)
            }
    }
}

/// Only the face, over the whole screen, without the status bar (16 Dec 2026: "how do i make canvas full
/// screen on both when folded open"). The close button fades after three seconds; a tap brings it back.
private struct StageFullScreen: View {
    let content: AnyView
    @Environment(\.dismiss) private var dismiss
    @State private var shown = 1

    @Environment(\.horizontalSizeClass) private var widthClass

    /// Closed, half open (with the hinge) or open: the page lays out the face and the chat for each.
    private func pose(_ geo: GeometryProxy) -> (layout: StageLayout, division: CGRect?) {
        var division: CGRect?
        var inner = false
        #if compiler(>=6.4) && !PRE_DUO_SDK
        if #available(iOS 27.1, *) {
            division = geo.reservedRegions(kind: .division).first?.frame
            inner = !geo.reservedRegions(kind: .division, options: .includeInactive).isEmpty
        }
        #endif
        return (.automatic(regular: widthClass == .regular, hasInnerDisplay: inner, division: division), division)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black
            GeometryReader { geo in
                let pose = pose(geo)
                content
                    .environment(\.stageLayout, pose.layout)
                    .environment(\.stageSide, pose.division.map { $0.height > $0.width } ?? false)
            }
            if shown > 0 {
                StageColorDots { withAnimation { shown += 1 } }
                    .padding(.leading, 24).padding(.top, 32)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.18), in: Circle())
                }
                .accessibilityLabel("Close full screen")
                .padding(24)
                .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .environment(\.stageFull, true)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .simultaneousGesture(TapGesture().onEnded { withAnimation { shown += 1 } })
        .accessibilityAction(.escape) { dismiss() }
        .task(id: shown) {
            guard shown > 0, !UIAccessibility.isVoiceOverRunning else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { withAnimation { shown = 0 } }
        }
    }
}

/// Runs a Canvas page, offline: the page gets a no-network Content-Security-Policy (CanvasCore.lockedDown), a content
/// rule list blocks every http(s) and ws(s) load, links and redirects are refused, and nothing is stored (a
/// non-persistent website data store). Shown in the split beside the chat (onClose given) or full screen (onClose nil:
/// the close button dismisses it).
struct CanvasView: View {
    let page: CanvasPage
    var onClose: (() -> Void)? = nil
    var onExpand: (() -> Void)? = nil
    var onFix: ((String) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var reloads = 0
    /// The page's first uncaught script error, shown under the page until it is run again.
    @State private var scriptError: ScriptError?
    /// The page written out as an .html file for the share sheet.
    @State private var shareFile: ShareFile?

    struct ScriptError: Equatable {
        let message: String
        let line: Int
    }

    var body: some View {
        if let threeD = page.threeD {
            HologramCanvasView(content: threeD, onClose: { if let onClose { onClose() } else { dismiss() } },
                               onExpand: onExpand, fullWindow: onClose == nil)
        } else {
            pageBody
        }
    }

    private var pageBody: some View {
        // The buttons sit in their own strip above the page, so they never cover what the page draws in its corner.
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button { scriptError = nil; reloads += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Run again")
                Button { UIPasteboard.general.string = page.html } label: { Image(systemName: "doc.on.doc") }
                    .accessibilityLabel("Copy HTML")
                Button { shareFile = ShareFile.write(page) } label: { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel("Share page")
                if let onExpand {
                    Button { onExpand() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                        .accessibilityLabel("Full screen")
                }
                Button { if let onClose { onClose() } else { dismiss() } } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Close Canvas")
            }
            .font(.body.weight(.semibold))
            .buttonStyle(.bordered)
            .tint(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.black)
            CanvasWebView(html: page.html, reloads: reloads) { message, line in
                if scriptError == nil { scriptError = ScriptError(message: String(message.prefix(200)), line: line) }
            }
                .ignoresSafeArea(edges: onClose == nil ? .bottom : [])
                .background(Color.black)
        }
        .overlay(alignment: .bottom) { if let scriptError { errorBar(scriptError) } }
        .background(Color.black)
        .sheet(item: $shareFile) { ShareSheet(items: [$0.url]).ignoresSafeArea() }
    }

    private func errorBar(_ error: ScriptError) -> some View {
        HStack(spacing: 10) {
            Text((error.message.hasPrefix(CanvasCore.checkPrefix)
                    ? "This page is not drawing right:\n" + error.message.dropFirst(CanvasCore.checkPrefix.count)
                    : "This page has an error, so it may not run:\n" + error.message)
                 + (error.line > 0 ? " (line \(error.line))" : ""))
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onFix {
                Button("Fix it") {
                    onFix(CanvasCore.fixPrompt(html: page.html, error: error.message, line: error.line))
                    if onClose == nil { dismiss() }
                }
                .font(.caption.weight(.bold))
                .buttonStyle(.borderedProminent)
                .tint(TFTheme.hotpink)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(red: 0.10, green: 0.08, blue: 0.13).opacity(0.94))
    }
}

/// A Canvas page written to a temporary .html file named after its question, with the LocalFrontier footer line
/// (CanvasCore.shared): what Share hands to the share sheet. The page shown in the app is not changed.
struct ShareFile: Identifiable {
    let url: URL
    var id: URL { url }

    static func write(_ page: CanvasPage) -> ShareFile? {
        // A folder of its own per share, so two pages from the same question do not overwrite each other mid-share.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share/" + page.id.uuidString)
        let url = dir.appendingPathComponent(CanvasCore.shareFileName(prompt: page.prompt))
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try CanvasCore.shared(page.html).write(to: url, atomically: true, encoding: .utf8)
            return ShareFile(url: url)
        } catch {
            EventLog.add("canvas share failed: \(error.localizedDescription)")
            return nil
        }
    }
}

/// The iOS share sheet.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct CanvasWebView: UIViewRepresentable {
    let html: String
    let reloads: Int
    let onError: (String, Int) -> Void

    /// The page's own address. It names nothing that can be loaded; it is there because a page without an address
    /// (baseURL nil) gets its script errors as "Script error." with no line, which tells the model nothing.
    static let pageURL = URL(string: "canvas-page://page/")!

    static let underTest = ProcessInfo.processInfo.environment["TF_AUTOCHAT_CANVAS"] != nil
    /// What the first canvas shows, from a 48 x 48 copy: its size, how many of the 2304 points are lit and how many
    /// are coloured, and a sum that changes when the picture does.
    static let measureJS = "(function(){var c=document.querySelector('canvas');if(!c)return 'no canvas';"
        + "try{var s=document.createElement('canvas');s.width=48;s.height=48;var g=s.getContext('2d');g.drawImage(c,0,0,48,48);"
        + "var d=g.getImageData(0,0,48,48).data,n=0,col=0,h=0;for(var i=0;i<d.length;i+=4){"
        + "var mx=Math.max(d[i],d[i+1],d[i+2]),mn=Math.min(d[i],d[i+1],d[i+2]);if(mx>40)n++;if(mx>60&&mx-mn>50)col++;"
        + "h=(h*31+d[i]+d[i+1]*3+d[i+2]*7)%1000003;}"
        + "return 'canvas '+c.width+'x'+c.height+' lit '+n+' coloured '+col+' of 2304 sum '+h;}catch(e){return 'measure failed '+e;}})()"

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.addUserScript(
            WKUserScript(source: CanvasCore.errorHook, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        context.coordinator.onError = onError
        config.userContentController.add(context.coordinator, name: CanvasCore.errorHandlerName)
        let view = SizedWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.contentInsetAdjustmentBehavior = .never
        CanvasRules.apply(to: config.userContentController) {
            view.whenSized { view.loadHTMLString(CanvasCore.lockedDown(html), baseURL: CanvasWebView.pageURL) }
        }
        context.coordinator.shownReloads = reloads
        #if SENSORS_ENABLED
        context.coordinator.followHand(view)
        #endif
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.onError = onError
        guard reloads != context.coordinator.shownReloads else { return }
        context.coordinator.shownReloads = reloads
        view.loadHTMLString(CanvasCore.lockedDown(html), baseURL: CanvasWebView.pageURL)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var shownReloads = 0
        var onError: ((String, Int) -> Void)?

        #if SENSORS_ENABLED
        private var handObserver: NSObjectProtocol?

        /// Hand sonar (Sources/Sensors/HandSonar.swift): each estimate becomes a `localfrontier-hand` window event in
        /// the page, detail {x, y, range, present}: x -1 left to 1 right, y 0 near to 1 far, range in cm (-1: none).
        func followHand(_ view: WKWebView) {
            handObserver = NotificationCenter.default.addObserver(forName: .localFrontierHand, object: nil, queue: .main) { [weak view] note in
                guard let view, let info = note.userInfo else { return }
                func num(_ key: String) -> String {
                    let v = info[key] as? Double ?? 0
                    return v.isFinite ? String(format: "%.4f", v) : "0"
                }
                let present = (info["present"] as? Bool) == true ? "true" : "false"
                view.evaluateJavaScript("window.dispatchEvent(new CustomEvent('localfrontier-hand',{detail:{x:\(num("x")),y:\(num("y")),range:\(num("range")),present:\(present)}}))")
            }
        }

        deinit { if let handObserver { NotificationCenter.default.removeObserver(handObserver) } }
        #endif

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == CanvasCore.errorHandlerName, let body = message.body as? [String: Any],
                  let text = body["message"] as? String, !text.isEmpty else { return }
            let line = (body["line"] as? NSNumber)?.intValue ?? 0
            onError?(text, line)
            if CanvasWebView.underTest {
                NotificationCenter.default.post(name: .canvasTestError, object: nil, userInfo: ["message": text, "line": line])
            }
        }

        /// Headless Canvas test only: after the page has run for 4 s, measures what its canvas shows, twice a second
        /// apart, and posts the result.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard CanvasWebView.underTest else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak webView] in
                webView?.evaluateJavaScript(CanvasWebView.measureJS) { first, _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        guard let webView else { return }
                        webView.evaluateJavaScript(CanvasWebView.measureJS) { second, _ in
                            let a = first as? String ?? "?", b = second as? String ?? "?"
                            NotificationCenter.default.post(name: .canvasTestMeasure, object: nil,
                                                            userInfo: ["text": b + (a == b ? " · still" : " · moving")])
                        }
                    }
                }
            }
        }

        /// Only the page itself (about:blank, data: and blob: frames) may load; any link or redirect is refused.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let scheme = action.request.url?.scheme?.lowercased() ?? "about"
            let own = action.request.url == CanvasWebView.pageURL && action.navigationType == .other
            decisionHandler(own || ["about", "data", "blob"].contains(scheme) ? .allow : .cancel)
        }
    }
}

/// Loads the first page only once the view has a size. Pages read innerWidth and innerHeight when they start, and in the
/// split beside the chat the view is created at zero size and laid out a moment later; loading at once gave such pages
/// a 0 x 0 drawing area until Run again.
private final class SizedWebView: WKWebView {
    private var pending: (() -> Void)?

    func whenSized(_ load: @escaping () -> Void) {
        pending = load
        setNeedsLayout()
        layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, let load = pending else { return }
        pending = nil
        load()
    }
}

/// A content rule list that blocks every network load, compiled once and kept.
@MainActor
private enum CanvasRules {
    private static var compiled: WKContentRuleList?
    /// One rule each: WebKit refuses a list with "|" in it, and until 0.8 nothing was blocked here (only by the policy).
    private static let json = "[" + ["https?", "wss?", "ftp"].map { #"{"trigger":{"url-filter":"^\#($0)://"},"action":{"type":"block"}}"# }
        .joined(separator: ",") + "]"

    static func apply(to controller: WKUserContentController, then load: @escaping () -> Void) {
        if let compiled {
            controller.add(compiled)
            return load()
        }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "canvas-offline", encodedContentRuleList: json) { list, _ in
            Task { @MainActor in
                if let list {
                    compiled = list
                    controller.add(list)
                }
                load()   // the page's own Content-Security-Policy still blocks the network if this failed
            }
        }
    }
}

extension Notification.Name {
    /// Headless Canvas test (TF_AUTOCHAT_CANVAS): what the error bar got, and what the canvas showed after 5 s.
    static let canvasTestError = Notification.Name("tf.canvasTestError")
    static let canvasTestMeasure = Notification.Name("tf.canvasTestMeasure")
}
