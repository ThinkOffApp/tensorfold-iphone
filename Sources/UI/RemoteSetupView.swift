#if os(iOS)
import SwiftUI
import UIKit

/// The guide that sets up Remote, one instruction at a time (RemoteSetup has the words, RemoteSetupGuide the checks).
/// Full screen and not a sheet: the pointer check needs the whole page as its target, and the stroke for "scroll down"
/// begins low on the page, so nothing but the practice page may be there.
struct RemoteSetupView: View {
    @ObservedObject private var guide = RemoteSetupGuide.shared
    @Environment(\.dismiss) private var dismiss
    @State private var page = ScrollPosition(edge: .top)

    private var row: RemoteSetup.Row { RemoteSetup.row(guide.state) }
    private var steps: [RemoteSetup.Step] { RemoteSetup.steps(guide.facts) }
    /// The page is there before it is needed: the words that start listening also move it.
    private var showsPage: Bool { [.sayScroll, .heardElse, .notHeard, .notHeardLong, .pageMoving, .sayScrollAgain, .pageTouched, .sayHome, .homeElse, .homeStill, .homeByHand].contains(guide.state) }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 14) {
                header.padding(.horizontal)
                // Large text: the card scrolls instead of pushing the practice page off the screen.
                ViewThatFits(in: .vertical) {
                    card
                    ScrollView { card }
                }
                .frame(maxWidth: 560, maxHeight: showsPage ? max(geo.size.height * 0.55, 200) : .infinity, alignment: .top)
                .fixedSize(horizontal: false, vertical: showsPage && geo.size.height > 600)
                .padding(.horizontal)
                if showsPage { practice } else { Spacer(minLength: 0) }
            }
            .padding(.top, 8)
            .frame(maxWidth: .infinity)
        }
        .background(TFTheme.bg.ignoresSafeArea())
        .overlay { if guide.state == .pointerChecking { target } }
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.2), value: guide.state)
        .onAppear {
            RemotePortrait.hold(true)
            #if DEBUG && targetEnvironment(simulator)
            if let state = RemoteSetupPretend.still { guide.pretend(state); return }
            #endif
            guide.open()
        }
        .onDisappear { guide.close(); RemotePortrait.hold(false) }
        .onChange(of: guide.state) { _, state in
            let row = RemoteSetup.row(state)
            AccessibilityNotification.Announcement(local([row.text, row.say ?? ""].joined(separator: " "))).post()
        }
        .onChange(of: guide.pageStart) { page.scrollTo(edge: .top) }
        #if DEBUG && targetEnvironment(simulator)
        .frame(width: RemoteSetupPretend.size?.width, height: RemoteSetupPretend.size?.height)
        #endif
    }

    static var pretended: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return RemoteSetupPretend.still != nil || RemoteSetupPretend.wanted == "live"
        #else
        return false
        #endif
    }

    private func local(_ text: String) -> String {
        #if DEBUG && targetEnvironment(simulator)
        if RemoteSetupPretend.size != nil { return text }     // a foldable iPhone's size, shown on an iPad
        #endif
        return text.replacingOccurrences(of: "iPhone", with: ThisDevice.name)
    }

    // MARK: Header: where we are

    private var header: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Set up Remote").font(.headline).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.headline).foregroundStyle(TFTheme.textSoft)
                        .frame(width: 44, height: 44).background(TFTheme.surfaceRaised, in: Circle())
                }
                .accessibilityLabel("Close")
            }
            HStack(spacing: 8) {
                ForEach(steps, id: \.rawValue) { mark($0) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.step.map { "Step \($0.rawValue) of \(steps.count)" } ?? "All \(steps.count) steps done")
        }
    }

    private func mark(_ step: RemoteSetup.Step) -> some View {
        let done = guide.done.contains(step), now = row.step == step
        return Group {
            if done { Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(.black) }
            else { Text("\(step.rawValue)").font(.footnote.bold()).foregroundStyle(now ? .black : TFTheme.textMuted) }
        }
        .frame(maxWidth: .infinity, minHeight: 28)
        .background(done ? Color.green : now ? TFTheme.lavender : TFTheme.surfaceRaised, in: Capsule())
    }

    // MARK: The one thing to do now

    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let step = row.step {
                Text("Step \(step.rawValue) of \(steps.count)").font(.subheadline).foregroundStyle(TFTheme.textMuted)
                Text(step.title).font(.title2.bold()).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
            } else {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 52)).foregroundStyle(.green).accessibilityHidden(true)
            }
            Text(local(row.text)).font(row.step == nil ? .title2.bold() : .title3).foregroundStyle(TFTheme.textSoft)
                .fixedSize(horizontal: false, vertical: true)
            if let say = row.say {
                HStack(spacing: 12) {
                    loudness
                    Text("“\(say)”").font(.title.bold()).foregroundStyle(TFTheme.lavender)
                }
            }
            if !row.examples.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(row.examples, id: \.self) { Text("“\($0)”").font(.callout.bold()).foregroundStyle(TFTheme.lavender) }
                }
            }
            if row.hint != nil || (row.busy && row.say == nil) {
                HStack(spacing: 10) {
                    if row.busy && row.say == nil { ProgressView().controlSize(.small).tint(TFTheme.lavender).accessibilityHidden(true) }
                    if let hint = row.hint {
                        Text(local(hint)).font(.callout).foregroundStyle(TFTheme.textMuted).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let action = row.button {
                Button { tap(action) } label: {
                    Text(action.rawValue).font(.headline).foregroundStyle(.black).frame(maxWidth: .infinity, minHeight: 50)
                        .background(TFTheme.accentGradient, in: Capsule())
                }
                .padding(.top, 4)
            }
            if !row.small.isEmpty {
                VStack(spacing: 0) {
                    ForEach(row.small, id: \.self) { action in
                        Button { tap(action) } label: {
                            Text(action.rawValue).font(.callout).foregroundStyle(TFTheme.lavender)
                                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(TFTheme.border) }
    }

    private func tap(_ action: RemoteSetup.Action) {
        guide.tap(action)
        if action == .done || action == .close { dismiss() }
    }

    /// Five bars that move with the sound: the person sees whether the microphone hears anything at all.
    private var loudness: some View {
        TimelineView(.periodic(from: .now, by: 0.12)) { _ in
            let level = guide.world.level
            HStack(spacing: 4) {
                ForEach(0..<5, id: \.self) { n in
                    Capsule().fill(TFTheme.lavender).frame(width: 5, height: 6 + 26 * level * [0.5, 0.8, 1, 0.8, 0.5][n])
                }
            }
            .frame(height: 32)
            .animation(.easeOut(duration: 0.12), value: level)
        }
        .accessibilityHidden(true)
    }

    // MARK: The practice page: moves only for a spoken "scroll down"

    private var practice: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                Text("This page is for practice. It moves when you say “scroll down”.")
                    .font(.footnote).foregroundStyle(TFTheme.textMuted).padding(.vertical, 8)
                ForEach(1..<121, id: \.self) { n in
                    Text("\(n)").font(.title3.monospacedDigit()).foregroundStyle(TFTheme.textDim)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(.horizontal)
        }
        .scrollPosition($page)
        .scrollDisabled(!guide.pageUnlocked)
        .gesture(TouchWatch { guide.touchedPage() })
        .onScrollGeometryChange(for: Double.self) { $0.contentOffset.y } action: { _, y in guide.pageIsAt(y) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(edges: .bottom)
        .accessibilityHidden(true)
    }

    // MARK: The pointer check: the whole page is the target

    private var target: some View {
        ZStack {
            TFTheme.bg.opacity(0.94)
            VStack(spacing: 18) {
                ProgressView().controlSize(.large).tint(TFTheme.lavender)
                Text(local(row.text)).font(.title2.bold()).foregroundStyle(.white).multilineTextAlignment(.center)
            }
            .padding(32)
            TouchTarget { guide.touched($0) }
            ForEach(Array(guide.landed.enumerated()), id: \.offset) { _, p in
                Circle().strokeBorder(TFTheme.hotpink, lineWidth: 4).frame(width: 46, height: 46).position(p).allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
    }
}

/// Notices every touch that begins on the practice page and takes part in nothing: the page still moves with it.
private struct TouchWatch: UIGestureRecognizerRepresentable {
    let began: () -> Void

    final class Watcher: UIGestureRecognizer, UIGestureRecognizerDelegate {
        var began: (() -> Void)?
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { for _ in touches { began?() } }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { true }
    }

    func makeUIGestureRecognizer(context: Context) -> Watcher {
        let watcher = Watcher()
        watcher.cancelsTouchesInView = false
        watcher.delegate = watcher
        watcher.began = began
        return watcher
    }

    func updateUIGestureRecognizer(_ watcher: Watcher, context: Context) { watcher.began = began }
}

/// Keeps an iPhone upright while the guide is open: on its side the practice page is lower than the place where the
/// pendant's stroke begins. The app delegate asks `held`. An iPad has the height either way.
@MainActor
enum RemotePortrait {
    private(set) static var held = false

    static func hold(_ on: Bool) {
        guard UIDevice.current.userInterfaceIdiom == .phone, held != on else { return }
        held = on
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            var controller = scene.keyWindow?.rootViewController
            while let c = controller {
                c.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = c.presentedViewController
            }
            if on { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) }
        }
    }
}

/// Reports where each touch begins and lets nothing through to the page below.
private struct TouchTarget: UIViewRepresentable {
    let began: (CGPoint) -> Void

    final class Catcher: UIView {
        var began: ((CGPoint) -> Void)?
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            for touch in touches { began?(touch.location(in: self)) }
        }
    }

    func makeUIView(context: Context) -> Catcher {
        let view = Catcher()
        view.isMultipleTouchEnabled = true
        view.began = began
        return view
    }

    func updateUIView(_ view: Catcher, context: Context) { view.began = began }
}

/// Settings > Hardware: "Remote" with "Set up", "Works" or what is missing, and one line with "Fix it" for something lost
/// or "Start" when it only does not listen.
struct RemoteSetupRows: View {
    let open: () -> Void
    @ObservedObject private var guide = RemoteSetupGuide.shared

    static var footer: String {
        #if VOICE_REMOTE
        let how = "Say “scroll down” or “open Notes” and it does it."
        #else
        let how = "Tell the chat “go home” or “open Notes” and it does it."
        #endif
        return "A small extra device, the LocalFrontier pendant, taps, scrolls and types on this \(ThisDevice.name) for you. \(how) Works offline."
    }

    var body: some View {
        // The pendant's absence counts only after 30 s, which nothing announces.
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let badge = guide.badge
            VStack(alignment: .leading, spacing: 10) {
                Button(action: open) {
                    HStack {
                        Label { Text("Remote").foregroundStyle(Color.primary) } icon: {
                            Image(systemName: "computermouse").foregroundStyle(TFTheme.lavender)
                        }
                        Spacer()
                        Text(badge.text).foregroundStyle(badge.works ? .green : .secondary)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                if let line = badge.line {
                    HStack {
                        Text(line.replacingOccurrences(of: "iPhone", with: ThisDevice.name)).font(.callout)
                            .foregroundStyle(badge.starts ? Color.secondary : .orange)
                        Spacer()
                        Button(badge.starts ? "Start" : "Fix it") { guide.startWanted = badge.starts; open() }
                            .font(.callout.bold()).foregroundStyle(TFTheme.lavender)
                    }
                }
            }
            .buttonStyle(.borderless)
        }
        .task {
            while !Task.isCancelled {
                guide.glance()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}
#endif
