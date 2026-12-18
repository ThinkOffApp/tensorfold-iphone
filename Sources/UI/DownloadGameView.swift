import SwiftUI
import WebKit

/// Cache Hit, the game to play while a model downloads (Resources/download-game.html). The page gets the download
/// progress through `lfDownload(fraction)` and `lfReady()`; its "Start chatting" button closes the game. Its only state
/// is the best level, kept in the page's own storage. It loads nothing from the network.
struct DownloadGameView: View {
    let family: ModelFamily
    @ObservedObject var downloads: ModelDownloadCenter
    let onClose: () -> Void

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            DownloadGameWebView(snapshot: downloads.snapshot(family), onChat: onClose)
                .ignoresSafeArea()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .padding(.trailing, 18).padding(.bottom, 28)
            .accessibilityLabel("Close the game")
        }
        .background(Color(red: 0.043, green: 0.039, blue: 0.063))
    }
}

private struct DownloadGameWebView: UIViewRepresentable {
    let snapshot: ModelDownloader.Snapshot
    let onChat: () -> Void

    static let html: String? = Bundle.main.url(forResource: "download-game", withExtension: "html")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    func makeCoordinator() -> Coordinator { Coordinator(onChat: onChat) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(context.coordinator, name: "lf")
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.navigationDelegate = context.coordinator
        // A fixed, never-resolved origin so the best level stays in the page's storage between plays.
        view.loadHTMLString(Self.html ?? "<p style='color:white'>Game missing</p>", baseURL: URL(string: "https://spark-chain.invalid/"))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.push(snapshot, to: view)
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "lf")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let onChat: () -> Void
        private var loaded = false
        private var pending: ModelDownloader.Snapshot?
        private var lastPercent = -1
        private var readySent = false

        init(onChat: @escaping () -> Void) { self.onChat = onChat }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.body as? String == "chat" { onChat() }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            if let s = pending { push(s, to: webView) }
        }

        /// Blocks every navigation away from the game page (links, form posts).
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.navigationType == .other && action.targetFrame?.isMainFrame != false && !loaded ? .allow : .cancel)
        }

        func push(_ s: ModelDownloader.Snapshot, to view: WKWebView) {
            guard loaded else { pending = s; return }
            if s.phase == .installed {
                guard !readySent else { return }
                readySent = true
                view.evaluateJavaScript("window.lfReady && lfReady()")
                return
            }
            let percent = Int(s.fraction * 1000)
            guard percent != lastPercent else { return }
            lastPercent = percent
            view.evaluateJavaScript("window.lfDownload && lfDownload(\(s.fraction))")
        }
    }
}
