import AVFoundation
import MetalKit
import SwiftUI
import UIKit

/// The 3D Canvas: a scene the model wrote, a built-in sample or an opened model file. On an iPhone Duo half folded like
/// a laptop (hinge partly open, 75 to 170 degrees, fold across the screen) it stands in the fold: the top panel and the
/// bottom panel are drawn as two windows onto one small stage, seen from the viewer's eyes, which the inner camera
/// follows (HologramEyeTracker, FlatEye). Flat, closed or on other phones it is a window that turns with
/// the viewer's movement too, seen by the front camera. Drag to turn, pinch to zoom. While it is open the app stays in portrait, so the fold stays across the screen.
struct HologramCanvasView: View {
    let content: Canvas3D
    var onClose: () -> Void
    var onExpand: (() -> Void)? = nil
    /// Over the whole window (the fold stage needs both panels), not in the pane beside the chat.
    var fullWindow = false
    /// Room kept free above the buttons and below the bottom lines when the view ignores the safe area.
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    @ObservedObject private var film = FilmingSwitch.shared
    @StateObject private var state = HologramState()
    @State private var resets = 0
    @AppStorage(HologramState.followKey) private var follow = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            HologramStageView(content: content, state: state, resets: resets)
                .ignoresSafeArea(edges: fullWindow ? .all : [])
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(content.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        .contentShape(Rectangle())
                        .onLongPressGesture { state.showDiagnostics.toggle() }
                    Spacer(minLength: 0)
                    if state.showDiagnostics {
                    Button {
                        state.cameraOnly.toggle()
                        UserDefaults.standard.set(state.cameraOnly, forKey: HologramEyeTracker.cameraOnlyKey)
                    } label: {
                        Text(state.cameraOnly ? "Tracking: Camera" : "Tracking: ARKit")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 34)
                            .background(.white.opacity(0.14), in: Capsule())
                    }
                    .accessibilityLabel("Head tracking method")
                    .accessibilityValue(state.cameraOnly ? "Camera only" : "ARKit first")
                    }
                    button(state.filming ? "video.fill" : "video", state.filming ? "Follow the filming camera: on" : "Follow the filming camera: off") {
                        film.on.toggle()
                        state.touched()
                    }
                    button(follow ? "eye" : "eye.slash", follow ? "Follow my eyes: on" : "Follow my eyes: off") { follow.toggle() }
                    button("arrow.counterclockwise", "Reset view") { resets += 1 }
                    if let onExpand { button("arrow.up.left.and.arrow.down.right", "Full screen", onExpand) }
                    button("xmark", "Close Canvas", onClose)
                }
                .padding(.horizontal, 10)
                .padding(.top, 6 + topInset)
                .opacity(state.quiet ? (state.filming ? 0 : 0.12) : 1)
                .animation(.easeInOut(duration: 0.6), value: state.quiet)
                Spacer(minLength: 0)
                if let hint = state.hint {
                    Text(hint)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.7))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.black.opacity(0.45), in: Capsule())
                        .padding(.bottom, 6)
                        .allowsHitTesting(false)
                }
                if state.showDiagnostics, let line = state.diagnostics {
                    // A tap centres again on where the viewer is now; a long press hides it.
                    Text(line)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.leading)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                        .padding(.horizontal, 8).padding(.bottom, 8)
                        .onTapGesture { resets += 1 }
                        .onLongPressGesture { state.showDiagnostics = false }
                        .accessibilityHint("Tap to centre on where you are now")
                }
            }
            .padding(.bottom, bottomInset)
        }
        .modifier(HingeObserver(state: state))
        .statusBarHidden(fullWindow)
        .onAppear { HologramOrientation.hold(); film.viewAppeared() }
        .onDisappear { HologramOrientation.release(); film.viewGone() }
    }

    private func button(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.white.opacity(0.14), in: Circle())
        }
        .accessibilityLabel(label)
    }
}

/// Keeps an iPhone Duo in portrait while any 3D Canvas is open (other phones turn as always): Ghostlight is portrait only, since turning the interface
/// makes the fold run down the view instead of across it. The app delegate asks `held`; other screens rotate as before.
@MainActor
enum HologramOrientation {
    private static var holds = 0
    private static var applied = false
    static var held: Bool { holds > 0 }
    /// A phone with a fold: it has a camera inside.
    private static let foldable: Bool = {
        #if compiler(>=6.4) && !PRE_DUO_SDK
        if #available(iOS 27.1, *) { return AVCaptureDevice.default(.builtInInnerUltraWideCamera, for: .video, position: .front) != nil }
        #endif
        return false
    }()

    static func hold() {
        guard foldable else { return }
        holds += 1
        apply()
    }

    /// A little later, so a 3D view that replaces another (the pane becoming the fold stage) keeps portrait throughout.
    static func release() {
        guard foldable else { return }
        holds = max(0, holds - 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { apply() }
    }

    private static func apply() {
        guard UIDevice.current.userInterfaceIdiom == .phone, applied != held else { return }
        applied = held
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            var vc = scene.keyWindow?.rootViewController
            while let v = vc {
                v.setNeedsUpdateOfSupportedInterfaceOrientations()
                vc = v.presentedViewController
            }
            if held {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { error in
                    EventLog.add("3D canvas: portrait not applied, \(error.localizedDescription)")
                }
            }
        }
        EventLog.add("3D canvas: portrait \(held ? "held" : "released")")
    }
}

/// Someone films this phone: the view follows their camera, by its light. One switch for all 3D views, since folding the
/// phone or Full screen makes a new view in the middle of a video; off when the last one is gone.
@MainActor
final class FilmingSwitch: ObservableObject {
    static let shared = FilmingSwitch()
    @Published var on = false {
        didSet {
            guard on != oldValue else { return }
            // The screen stays on while it is filmed. Server mode may still want it afterwards.
            UIApplication.shared.isIdleTimerDisabled = on
            if !on { LocalAPIServer.current?.updateIdleTimer() }
        }
    }
    private var views = 0

    /// Server mode's own rule for the screen may switch this off (charger, Control Center): asked every frame.
    func keepAwake() { if on, !UIApplication.shared.isIdleTimerDisabled { UIApplication.shared.isIdleTimerDisabled = true } }

    func viewAppeared() { views += 1 }
    func viewGone() {
        views = max(0, views - 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if self.views == 0 { self.on = false } }
    }
}

/// The hinge, from SwiftUI and from UIKit (whichever reports), and what the stage tells the controls. The Metal view
/// reads the hinge each frame.
final class HologramState: ObservableObject {
    var hingeDegrees: Float?
    var partlyOpen = false
    var hingeSource = "none"
    @Published var hint: String?
    @Published var diagnostics: String?
    /// In the fold, a few seconds after the last touch: the title and buttons step back so only the thing is lit.
    @Published var quiet = false
    var lastTouch = CACurrentMediaTime()
    func touched() { lastTouch = CACurrentMediaTime(); if quiet { quiet = false } }
    /// The 3D view's tracking switch: plain camera face detection all the time instead of ARKit first.
    @Published var cameraOnly = HologramEyeTracker.preferredCameraOnly
    /// The person's switch for the camera following them.
    static let followKey = "hologram.follow"
    var follow: Bool { UserDefaults.standard.object(forKey: Self.followKey) as? Bool ?? true }
    @MainActor var filming: Bool { FilmingSwitch.shared.on }
    /// The tracking numbers, for testing: a long press on the title shows and hides them.
    @Published var showDiagnostics = false
}

/// Reads the real hinge angle (iOS 27.1, iPhone Duo). The handler is made outside the main actor and hops onto it, since
/// updates may come on another thread (as Ghostlight does).
private struct HingeObserver: ViewModifier {
    let state: HologramState

    #if compiler(>=6.4) && !PRE_DUO_SDK
    @available(iOS 27.1, *)
    nonisolated static func handler(_ state: HologramState) -> (DeviceHingeContext, DeviceHingeContext) -> Void {
        { _, new in
            let degrees = new.hinge.map { Float($0.angle.degrees) }
            let partly = new.hinge?.status == .partiallyOpen
            Task { @MainActor in
                guard let degrees else { return }
                state.hingeDegrees = degrees
                state.partlyOpen = partly
                state.hingeSource = "SwiftUI"
            }
        }
    }
    #endif

    func body(content: Content) -> some View {
        #if compiler(>=6.4) && !PRE_DUO_SDK
        if #available(iOS 27.1, *) {
            content.onHingeChange(Self.handler(state))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct HologramStageView: UIViewRepresentable {
    let content: Canvas3D
    let state: HologramState
    let resets: Int

    func makeUIView(context: Context) -> UIView {
        HologramMetalView(content: content, state: state) ?? Self.fallback()
    }

    func updateUIView(_ view: UIView, context: Context) {
        (view as? HologramMetalView)?.reset(to: resets)
    }

    static func dismantleUIView(_ view: UIView, coordinator: ()) {
        (view as? HologramMetalView)?.shutDown()
    }

    /// Without Metal (it should not happen on a phone) a line says so, instead of a blank pane.
    static func fallback() -> UIView {
        let label = UILabel()
        label.text = "3D cannot be shown on this device."
        label.textColor = .lightGray
        label.textAlignment = .center
        label.backgroundColor = .black
        return label
    }
}

/// The Metal view: draws with HologramRenderer, finds the fold line (the `.division` reserved region) and the camera
/// (`.occlusion`), runs the eye tracker while it is the 3D view in front, and turns the scene with a drag.
final class HologramMetalView: MTKView {
    private var renderer: HologramRenderer?
    private let state: HologramState
    private let tracker = HologramEyeTracker()
    private var viewer = FlatEye(), stageViewer = StageEye()
    /// The inner lens's place in this view, and the fold as it is drawn: neither jumps when it is told anew.
    private var lensPlace = LensPlace(), foldEase = FoldEase()
    private var noFaceSince: Double?
    private var sawFace = false
    /// The viewer is seen, or was a moment ago: the scene stays turned to them and does not start to turn by itself.
    private var following: Bool { state.filming || tracker.wanted && sawFace && CACurrentMediaTime() - (noFaceSince ?? .infinity) < 20 }
    private var restarted = 0.0, patience = 4.0
    private var wasStage = false, lastFold: FoldEase.Now?
    /// While filming: the light was seen, so nothing is written over the picture any more.
    private var lit = false
    private var lastQuarter: Int?
    /// The 3D views on screen, the newest last: a full-screen one lies over the pane's, and one camera serves one view.
    private static let onScreen = NSHashTable<HologramMetalView>.weakObjects()
    private static var turns = 0
    private var place = 0
    private var inFront: Bool { !Self.onScreen.allObjects.contains { $0.place > place } }
    /// Under a sheet or another full screen (Settings, the QR scanner): the camera goes off, and is theirs. Menus and
    /// alerts do not count.
    private var covered: Bool {
        var r: UIResponder? = self
        while let n = r, !(n is UIViewController) { r = n.next }
        guard let over = (r as? UIViewController)?.presentedViewController, !over.isBeingDismissed, !(over is UIAlertController) else { return false }
        // SwiftUI shows its full-screen covers as .overFullScreen.
        return [.fullScreen, .overFullScreen].contains(over.modalPresentationStyle) || over.presentationController is UISheetPresentationController
    }
    private var eyeCheck = EyeTrackingCheck()
    private var lastReset = 0
    private var pinchStart: Float = 1
    private var foreground = true
    private var observers: [NSObjectProtocol] = []
    private var lastDiagnostics = 0.0
    private var lastFoldLog = "", lastHoles: String?

    init?(content: Canvas3D, state: HologramState) {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        self.state = state
        super.init(frame: .zero, device: device)
        guard let renderer = HologramRenderer(view: self, content: content) else { return nil }
        self.renderer = renderer
        delegate = renderer
        backgroundColor = .black
        isMultipleTouchEnabled = true
        renderer.poseProvider = { [weak self] size in self?.pose(size) ?? HologramPose() }
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
        tracker.onChange = { EventLog.add("3D canvas: " + $0) }
        #if compiler(>=6.4) && !PRE_DUO_SDK
        if #available(iOS 27.1, *) { addInteraction(UIHingeInteraction(updateHandler: Self.hingeHandler(state))) }
        #endif
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.foreground = false
            self?.tracker.stop()
            self?.isPaused = true
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.foreground = true
            self?.isPaused = self?.window == nil
        })
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    #if compiler(>=6.4) && !PRE_DUO_SDK
    private final class UpdateBox: @unchecked Sendable { let update: AnyObject; init(_ u: AnyObject) { update = u } }

    /// UIKit's hinge, a second source beside SwiftUI's: built outside the main actor, read on it.
    @available(iOS 27.1, *)
    nonisolated static func hingeHandler(_ state: HologramState) -> (UIHingeInteraction, UIHingeInteraction.Update) -> Void {
        { _, update in
            let box = UpdateBox(update)
            Task { @MainActor in
                guard let hinge = (box.update as? UIHingeInteraction.Update)?.hinge else { return }
                // UIHinge.angle is in radians; a value past a full turn can only be degrees.
                let a = Float(hinge.angle)
                state.hingeDegrees = a > 6.5 ? a : a * 180 / .pi
                state.partlyOpen = hinge.status == .partiallyOpen
                state.hingeSource = "UIKit"
            }
        }
    }
    #endif

    override func didMoveToWindow() {
        super.didMoveToWindow()
        isPaused = window == nil || !foreground
        if window == nil {
            Self.onScreen.remove(self)
            tracker.stop()
        } else {
            Self.turns += 1
            place = Self.turns
            Self.onScreen.add(self)
        }
    }

    /// The view is going away: the camera goes off and drawing stops.
    func shutDown() {
        Self.onScreen.remove(self)
        tracker.stop()
        isPaused = true
        renderer?.poseProvider = nil
    }

    /// Reset view (or a tap on the diagnostics line): the turn and zoom, and the seated centre is taken again.
    func reset(to count: Int) {
        guard count != lastReset, let renderer else { return }
        lastReset = count
        renderer.yaw = 0.5
        renderer.pitch = 0.38
        renderer.tilt = 0
        renderer.zoom = 1
        state.touched()
        eyeCheck = EyeTrackingCheck()
        viewer.recenter()
        if state.filming { tracker.chooseLightAgain() }
        EventLog.add("3D canvas: centre taken again")
    }

    @objc private func tap() { state.touched() }

    @objc private func pan(_ g: UIPanGestureRecognizer) {
        state.touched()
        guard let renderer else { return }
        let d = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        renderer.yaw += Float(d.x) * 0.008
        // Up-down: the flat view's camera goes from below to almost overhead; the fold stage tips the scene freely.
        if wasStage {
            renderer.tilt += Float(d.y) * 0.008
        } else {
            renderer.pitch = min(max(renderer.pitch + Float(d.y) * 0.005, -1.4), 1.4)
        }
    }

    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        state.touched()
        guard let renderer else { return }
        if g.state == .began { pinchStart = renderer.zoom }
        renderer.zoom = min(max(pinchStart * Float(g.scale), 0.5), 2.5)
    }

    // MARK: The fold

    private struct Regions { var division: CGRect?; var active = false }

    private func regions() -> Regions {
        var r = Regions()
        #if compiler(>=6.4) && !PRE_DUO_SDK
        if #available(iOS 27.1, *) {
            if let d = reservedRegions(kind: .division, options: .includeInactive).max(by: { $0.frame.width < $1.frame.width }) {
                let inset = d.frame.inset(by: d.margins)
                r.division = inset.isNull || inset.isEmpty ? d.frame : inset
                r.active = d.isActive
            }
            // Where the camera is; its place and size go to the log. A second region comes and goes on a tester's iPhone at the
            // upper left (LensPlace).
            let found = reservedRegions(kind: .occlusion).map(\.frame).filter { !$0.isEmpty && bounds.width > 1 && bounds.height > 1 }
            lensPlace.see(found.map { LensPlace.Region(left: Float($0.minX), top: Float($0.minY), width: Float($0.width), height: Float($0.height)) },
                          width: Float(bounds.width), height: Float(bounds.height))
            let holes = found.map { f in
                "\(Int(f.midX / bounds.width * 100))% across \(Int(f.midY / bounds.height * 100))% down, \(Int(f.width))x\(Int(f.height)) pt"
            }.joined(separator: "; ")
            if holes != lastHoles { lastHoles = holes; EventLog.add("3D canvas: camera hole \(holes.isEmpty ? "not in this view" : holes)") }
        }
        #endif
        #if targetEnvironment(simulator)
        // The simulator has no fold: a pretend one, by its angle.
        if let a = ProcessInfo.processInfo.environment["TF_SIM_FOLD"].flatMap(Float.init), bounds.height > bounds.width {
            state.hingeDegrees = a
            state.partlyOpen = true
            r.division = CGRect(x: 0, y: bounds.midY, width: bounds.width, height: 1)
        }
        #endif
        return r
    }

    /// On the iPhone Duo's inner screen, asked of the whole window: a pane beside the chat need not touch the fold, and
    /// the camera on the outside looks the other way then.
    private var onInnerScreen: Bool {
        #if compiler(>=6.4) && !PRE_DUO_SDK
        if #available(iOS 27.1, *), let window {
            return !window.reservedRegions(kind: .division, options: .includeInactive).isEmpty
        }
        #endif
        return false
    }

    /// Why this frame is or is not a fold stage, for the event log (only when it changes).
    private func logFold(_ why: String) {
        guard why != lastFoldLog else { return }
        lastFoldLog = why
        EventLog.add("3D canvas: " + why)
    }

    private func pose(_ size: CGSize) -> HologramPose {
        let regions = regions()
        // No hinge report yet: an active fold across the view means half folded; Ghostlight's 119° stands in.
        var degrees = state.hingeDegrees
        var partly = state.partlyOpen
        if degrees == nil, regions.active, let d = regions.division, d.width > d.height { degrees = 119; partly = true }
        let across = regions.division.map { $0.width > $0.height && $0.midY > bounds.minY && $0.midY < bounds.maxY } ?? false
        guard let deg = degrees, partly, FoldStage.isStageAngle(deg, was: wasStage), across, bounds.height > 1, let division = regions.division else {
            let why = state.hingeDegrees == nil && regions.division == nil ? "flat view: no hinge and no fold region"
                : degrees == nil ? "flat view: no hinge report and the fold region is not active"
                : !partly ? "flat view: hinge at \(Int(deg_(degrees)))° but not partly open"
                : !FoldStage.isStageAngle(deg_(degrees), was: wasStage) ? "flat view: hinge at \(Int(deg_(degrees)))°, outside 75 to 170"
                : !across ? "flat view: the fold does not run across the view (turned?)" : "flat view"
            logFold(why)
            if !state.filming { state.touched() }
            return flatPose(inner: onInnerScreen)
        }
        logFold("fold stage at about \(Int((deg / 15).rounded()) * 15)°")
        if !wasStage { foldEase = FoldEase() }
        let fold = foldEase.update(hinge: deg, lens: lensPlace.at, split: Float(division.midY / bounds.height), time: CACurrentMediaTime())
        let (camera, lean, eye) = watch(inner: true, cameraOnly: state.cameraOnly, fold: fold)
        lastFold = fold
        updateDiagnostics("hinge \(Int(deg))° \(state.hingeDegrees == nil ? "assumed" : state.hingeSource) · fold at \(Int(division.midY))pt of \(Int(bounds.height))", camera: camera, lean: lean)
        return HologramPose(stage: fold.stage, eye: eye, follows: following)
    }

    /// The camera kept on, and how far the viewer leans; with what the log and the hint say about it.
    private func watch(inner: Bool, cameraOnly: Bool, fold: FoldEase.Now?) -> (camera: SIMD3<Float>?, lean: SIMD2<Float>, eye: SIMD3<Float>) {
        let stage = fold != nil
        tracker.shown(orientation: window?.windowScene?.effectiveGeometry.interfaceOrientation.rawValue ?? 1)
        turnedPicture()   // before flat and fold change: the place is handed over in the new directions
        // The same lens started again (the app was left, a sheet closed, flat became fold): the viewer is still where they were.
        let same = tracker.inner == inner && tracker.filming == state.filming
        if follow(inner: inner, cameraOnly: cameraOnly) {
            eyeCheck = EyeTrackingCheck()
            lit = false
            if !same {
                viewer = FlatEye()
                stageViewer = StageEye()
                sawFace = false
            }
        }
        // Flat and fold draw the same viewer, who has not moved because the view changed.
        if stage != wasStage, let fold = fold ?? lastFold {
            if stage {
                stageViewer = StageEye()
                stageViewer.take(over: viewer, lens: fold.lens, stage: fold.stage)
            } else { viewer.take(over: stageViewer, lens: fold.lens, stage: fold.stage) }
        }
        wasStage = stage
        viewer.gain = state.filming ? FlatEye.foldGain : FlatEye.flatGain
        viewer.steady = state.filming
        stageViewer.steady = state.filming
        if state.filming, tracker.tookNewLight() { viewer.recenter() }
        let now = CACurrentMediaTime(), camera = tracker.eye, told = tracker.takeSights()
        turnedPicture()   // these may be the first that lie another way; one from before the turn is laid the same way
        let sights = told.map { $0.stood(by: lastQuarter) }
        // What is drawn now is on the glass about one screen picture later.
        let shown = now + 1.0 / 60
        // Half folded the eye's own place counts, flat only how far it moved.
        let lean: SIMD2<Float>, eye: SIMD3<Float>
        if let fold {
            eye = stageViewer.update(sights: sights, lens: fold.lens, wall: fold.wall, stage: fold.stage, time: shown)
            lean = fold.stage.lean(of: eye)
        } else {
            lean = viewer.update(sights: sights, time: shown)
            eye = FoldStage.defaultEye
        }
        record(sights, drawn: fold == nil ? SIMD3(lean.x, lean.y, 0) : eye, fold: stage, now: now)
        if tracker.wanted, !tracker.denied,
           let status = eyeCheck.record(cameraX: camera?.x, stageX: lean.x * 0.4, lean: lean, lost: state.filming ? nil : tracker.seen, far: camera.map { simd_length($0) }, time: now) {
            EventLog.add("3D canvas: \(stage ? "fold" : "flat")\(state.filming ? ", filmed" : ""), " + status + (state.filming ? "" : ", " + tracker.pace))
        }
        if camera != nil { sawFace = true }
        if camera != nil || !tracker.wanted { noFaceSince = nil } else if noFaceSince == nil { noFaceSince = now }
        if (stage || state.filming && lit), !state.quiet, now - state.lastTouch > 4 { state.quiet = true }
        if state.filming {
            FilmingSwitch.shared.keepAwake()
            if camera != nil { lit = true }
            setHint(cameraHint ?? (lit ? nil : "Turn on the light of the phone that films, and point it at this screen"))
            return (camera, lean, eye)
        }
        // Said once for a few seconds, not for as long as the room is dark.
        let gone = (2..<7).contains(now - (noFaceSince ?? now))
        setHint(!state.follow ? nil : cameraHint ?? (!gone ? nil : stage ? "The camera cannot see you: tilt its half toward your face" : "Look at the screen: it follows your eyes"))
        return (camera, lean, eye)
    }

    /// Test versions only: the last minute's numbers, no pictures, written over the last ones every few seconds.
    private static let recordTo: URL? = Bundle.main.bundleIdentifier?.hasPrefix("com.thinkoff.") == true
        ? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("eye-path.csv") : nil
    private static let recordQueue = DispatchQueue(label: "app.localfrontier.hologram.record", qos: .utility)
    private static var recording = EyeRecording()
    private static var recorded = 0.0

    private func record(_ sights: [Sight], drawn: SIMD3<Float>, fold: Bool, now: Double) {
        guard let to = Self.recordTo, !sights.isEmpty else { return }
        for s in sights {
            Self.recording.add(.init(time: s.time, kind: s.kind, side: s.side, point: s.point * 100, hinge: fold ? state.hingeDegrees ?? 119 : nil, lens: lensPlace.at, drawn: drawn * 100))
        }
        guard now - Self.recorded > 3 else { return }
        Self.recorded = now
        let copy = Self.recording
        Self.recordQueue.async { try? copy.text.write(to: to, atomically: true, encoding: .utf8) }
    }

    private func deg_(_ d: Float?) -> Float { d ?? 0 }

    /// The camera on while this view is in front and following is on, on the side of the screen that shows it. True when
    /// it was started just now.
    private func follow(inner: Bool, cameraOnly: Bool) -> Bool {
        guard state.follow || state.filming, foreground, window != nil, inFront, !covered else {
            if tracker.wanted { tracker.stop() }
            return false
        }
        let now = CACurrentMediaTime()
        if tracker.eye != nil { patience = 4 }
        if tracker.wanted, tracker.inner != inner || tracker.cameraOnly != cameraOnly || tracker.filming != state.filming { tracker.stop() }
        if tracker.wanted, !tracker.denied, tracker.stalled, now - restarted > patience {
            restarted = now
            patience = min(patience * 2, 60)
            EventLog.add("3D canvas: no picture from the camera for 3 s, started again")
            tracker.stop()
        }
        guard !tracker.wanted else { return false }
        for other in Self.onScreen.allObjects where other !== self { other.tracker.stop() }
        tracker.start(inner: inner, cameraOnly: cameraOnly, filming: state.filming)
        return true
    }

    /// Not half folded: the scene behind the glass, looked at from where the viewer leans.
    private func flatPose(inner: Bool) -> HologramPose {
        let (camera, lean, _) = watch(inner: inner, cameraOnly: true, fold: nil)
        updateDiagnostics("flat", camera: camera, lean: lean)
        return HologramPose(follows: following, lean: lean)
    }

    /// The camera cannot help now: say what still works.
    private var cameraHint: String? {
        if tracker.denied { return "Camera off: drag to turn" }
        switch tracker.trouble {
        case .none: return nil
        case .elsewhere: return "Camera in use elsewhere: drag to turn"
        case .failed, .missing: return "Camera off: drag to turn"
        }
    }

    /// The camera's picture is turned another way than before (the phone was rotated): right and up are other ways now, the
    /// viewer is where they were, and flat that place is the new middle.
    private func turnedPicture() {
        let q = tracker.quarter
        if let q, let lastQuarter, q != lastQuarter {
            viewer.turned(by: q - lastQuarter)
            if wasStage { stageViewer = StageEye() }   // the fold stands the other way round
        }
        lastQuarter = q
    }

    /// The posture, tracker tier and camera, and what the camera makes of the viewer, five times a second.
    private func updateDiagnostics(_ posture: String, camera: SIMD3<Float>?, lean: SIMD2<Float>) {
        let now = CACurrentMediaTime()
        guard state.showDiagnostics, now - lastDiagnostics > 0.2 else { return }
        lastDiagnostics = now
        let line = posture + "\ntracker \(tracker.tier.rawValue) · \(tracker.device)\n"
            + (camera.map { String(format: "eyes %.0f cm away", $0.z * 100) } ?? (state.filming ? "no light" : "no eyes, last \(tracker.seen ?? "never seen")"))
            + String(format: " · lean %+.0f° %+.0f°", lean.x * 180 / .pi, lean.y * 180 / .pi)
        if state.diagnostics != line { state.diagnostics = line }
    }

    private func setHint(_ text: String?) {
        if state.hint != text { state.hint = text }
    }
}
