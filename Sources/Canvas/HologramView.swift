import MetalKit
import SwiftUI
import UIKit

/// The 3D Canvas: a scene the model wrote, a built-in sample or an opened model file. On an iPhone Duo half folded like
/// a laptop (hinge partly open, 75 to 170 degrees, fold across the screen) it stands in the fold: the top panel and the
/// bottom panel are drawn as two windows onto one small stage, seen from the viewer's eyes, which the inner camera
/// follows (HologramEyeTracker, SeatedEye). Flat, closed or on other phones it is an ordinary 3D view: drag to turn,
/// pinch to zoom. While it is open the app stays in portrait, so the fold stays across the screen.
struct HologramCanvasView: View {
    let content: Canvas3D
    var onClose: () -> Void
    var onExpand: (() -> Void)? = nil
    /// Over the whole window (the fold stage needs both panels), not in the pane beside the chat.
    var fullWindow = false
    /// Room kept free above the buttons and below the bottom lines when the view ignores the safe area.
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    @StateObject private var state = HologramState()
    @State private var resets = 0
    @State private var showDiagnostics = true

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
                    Spacer(minLength: 0)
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
                    button("arrow.counterclockwise", "Reset view") { resets += 1 }
                    if let onExpand { button("arrow.up.left.and.arrow.down.right", "Full screen", onExpand) }
                    button("xmark", "Close Canvas", onClose)
                }
                .padding(.horizontal, 10)
                .padding(.top, 6 + topInset)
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
                if showDiagnostics, let line = state.diagnostics {
                    // In the fold stage only. A tap centres again on where the viewer is now; a long press hides it.
                    Text(line)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.leading)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                        .padding(.horizontal, 8).padding(.bottom, 8)
                        .onTapGesture { resets += 1 }
                        .onLongPressGesture { showDiagnostics = false }
                        .accessibilityHint("Tap to centre on where you are now")
                }
            }
            .padding(.bottom, bottomInset)
        }
        .modifier(HingeObserver(state: state))
        .statusBarHidden(fullWindow)
        .onAppear { HologramOrientation.hold() }
        .onDisappear { HologramOrientation.release() }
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

/// Keeps the app in portrait while any 3D Canvas is open: Ghostlight is portrait only, since turning the interface
/// makes the fold run down the view instead of across it. The app delegate asks `held`; other screens rotate as before.
@MainActor
enum HologramOrientation {
    private static var holds = 0
    private static var applied = false
    static var held: Bool { holds > 0 }

    static func hold() {
        holds += 1
        apply()
    }

    /// A little later, so a 3D view that replaces another (the pane becoming the fold stage) keeps portrait throughout.
    static func release() {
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

/// The hinge, from SwiftUI and from UIKit (whichever reports), and what the stage tells the controls. The Metal view
/// reads the hinge each frame.
final class HologramState: ObservableObject {
    var hingeDegrees: Float?
    var partlyOpen = false
    var hingeSource = "none"
    @Published var hint: String?
    @Published var diagnostics: String?
    /// The 3D view's tracking switch: plain camera face detection all the time instead of ARKit first.
    @Published var cameraOnly = HologramEyeTracker.preferredCameraOnly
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
/// (`.occlusion`), runs the eye tracker only while it shows a fold stage, and turns the scene with a drag.
final class HologramMetalView: MTKView {
    private var renderer: HologramRenderer?
    private let state: HologramState
    private let tracker = HologramEyeTracker()
    private var seated = SeatedEye()
    private var panelEye = PanelEye()
    private var eyeCheck = EyeTrackingCheck()
    private var lastReset = 0
    private var pinchStart: Float = 1
    private var foreground = true
    private var observers: [NSObjectProtocol] = []
    private var lastDiagnostics = 0.0
    private var lastFoldLog = ""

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
        if window == nil { tracker.stop() }
    }

    /// The view is going away: the camera goes off and drawing stops.
    func shutDown() {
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
        eyeCheck = EyeTrackingCheck()
        panelEye = PanelEye()
        seated.recenter()
        EventLog.add("3D canvas: centre taken again")
    }

    @objc private func pan(_ g: UIPanGestureRecognizer) {
        guard let renderer else { return }
        let d = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        renderer.yaw += Float(d.x) * 0.008
        // Up-down: the flat view's camera goes from below to almost overhead; the fold stage tips the scene freely.
        renderer.pitch = min(max(renderer.pitch + Float(d.y) * 0.005, -1.4), 1.4)
        renderer.tilt += Float(d.y) * 0.008
    }

    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        guard let renderer else { return }
        if g.state == .began { pinchStart = renderer.zoom }
        renderer.zoom = min(max(pinchStart * Float(g.scale), 0.5), 2.5)
    }

    // MARK: The fold

    private struct Regions { var division: CGRect?; var active = false; var camera: CGRect? }

    private func regions() -> Regions {
        var r = Regions()
        #if compiler(>=6.4) && !PRE_DUO_SDK
        if #available(iOS 27.1, *) {
            if let d = reservedRegions(kind: .division, options: .includeInactive).max(by: { $0.frame.width < $1.frame.width }) {
                let inset = d.frame.inset(by: d.margins)
                r.division = inset.isNull || inset.isEmpty ? d.frame : inset
                r.active = d.isActive
            }
            // The camera's patch: an occlusion region above the fold that is not the centred pill at the top.
            r.camera = reservedRegions(kind: .occlusion).map(\.frame).first { f in
                let pill = f.width / max(f.height, 1) > 2.1 && abs(f.midX - bounds.midX) < 18 && f.minY < 32
                return !pill && f.midY < (r.division?.minY ?? bounds.midY)
            }
        }
        #endif
        return r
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
        guard let deg = degrees, partly, FoldStage.isStageAngle(deg), across, bounds.height > 1, let division = regions.division else {
            if tracker.wanted { tracker.stop(); seated.reset() }
            let why = state.hingeDegrees == nil && regions.division == nil ? "flat view: no hinge and no fold region"
                : degrees == nil ? "flat view: no hinge report and the fold region is not active"
                : !partly ? "flat view: hinge at \(Int(deg_(degrees)))° but not partly open"
                : !FoldStage.isStageAngle(deg_(degrees)) ? "flat view: hinge at \(Int(deg_(degrees)))°, outside 75 to 170"
                : !across ? "flat view: the fold does not run across the view (turned?)" : "flat view"
            logFold(why)
            setHint(state.hingeDegrees == nil && regions.division == nil ? nil : "Fold halfway, like a laptop, to stand it in the fold")
            if state.diagnostics != nil { state.diagnostics = nil }
            return HologramPose()
        }
        logFold("fold stage at \(Int(deg))° (\(state.hingeDegrees == nil ? "assumed" : state.hingeSource))")
        let patch = regions.camera.map { SIMD2(Float($0.midX / bounds.width), Float($0.midY / bounds.height)) }
        let stage = FoldStage(hingeDegrees: deg, splitFraction: Float(division.midY / bounds.height), cameraPatch: patch)
        if tracker.cameraOnly != state.cameraOnly {
            // The switch was tapped: stop, and the lines below start it again the other way.
            if tracker.wanted { tracker.stop(); seated.reset() }
            tracker.cameraOnly = state.cameraOnly
        }
        if foreground, window != nil, !tracker.wanted {
            eyeCheck = EyeTrackingCheck()
            panelEye = PanelEye()
            tracker.start()
        }
        let camera = tracker.eye
        let now = CACurrentMediaTime()
        let measured = tracker.usesPanelCamera
        let eye: SIMD3<Float>
        if measured {
            eye = panelEye.update(cameraPoint: camera, stage: stage, time: now) ?? SeatedEye.restingEye(stage)
        } else {
            eye = seated.update(cameraPoint: camera, stage: stage, time: now)
        }
        if let status = eyeCheck.record(cameraX: camera?.x, stageX: eye.x, time: now) {
            EventLog.add("3D canvas: " + status)
        }
        setHint(tracker.denied || !tracker.wanted ? "Camera off: drag to turn"
                : camera == nil ? (measured || seated.uncentred ? "Look at the screen" : nil)
                : !measured && seated.centring ? "Hold still to centre" : nil)
        updateDiagnostics(degrees: deg, assumed: state.hingeDegrees == nil, division: division, camera: camera, eye: eye)
        return HologramPose(stage: stage, eye: eye)
    }

    private func deg_(_ d: Float?) -> Float { d ?? 0 }

    /// Hinge, fold region, tracker tier and camera, the eye as the camera sees it and as the stage uses it (cm),
    /// five times a second.
    private func updateDiagnostics(degrees: Float, assumed: Bool, division: CGRect, camera: SIMD3<Float>?, eye: SIMD3<Float>) {
        let now = CACurrentMediaTime()
        guard now - lastDiagnostics > 0.2 else { return }
        lastDiagnostics = now
        func cm(_ v: SIMD3<Float>) -> String { String(format: "x %+.1f y %+.1f z %+.1f", v.x * 100, v.y * 100, v.z * 100) }
        let line = "hinge \(Int(degrees))° \(assumed ? "assumed" : state.hingeSource) · fold at \(Int(division.midY))pt of \(Int(bounds.height))\n"
            + "tracker \(tracker.tier.rawValue) · \(tracker.device)\n"
            + "camera eye " + (camera.map(cm) ?? "none") + (seated.centring ? " · centring" : "") + "\n"
            + (tracker.usesPanelCamera ? "panel eye " : "seated eye ") + cm(eye) + " cm · tap: centre again"
        if state.diagnostics != line { state.diagnostics = line }
    }

    private func setHint(_ text: String?) {
        if state.hint != text { state.hint = text }
    }
}
