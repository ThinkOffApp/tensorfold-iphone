// Adapted from Ghostlight (MIT, Nyllon LLC): the tiers of Tracking/ARKitFaceEyeProvider.swift (ARKit face, ARKit + Vision, inner camera + Vision) and its VisionEyeTriangulator. Licence: Resources/Acknowledgements/Ghostlight-LICENSE.txt.
import ARKit
import AVFoundation
import CoreImage
import Vision
import simd

/// Where the viewer's eyes are, for the 3D Canvas. A flat view uses the camera on the screen's own side with Vision; the
/// fold stage chooses as Ghostlight does:
/// 1. ARKit face tracking, on the iPhone Duo's inner camera format when there is one (else ARKit's default front one).
/// 2. ARKit + Vision: after 150 ms without usable ARKit input, Vision face landmarks on the same
///    frames.
/// 3. Inner camera + Vision: when ARKit face tracking is not supported, or delivers no frame within 2 s, an
///    AVCaptureSession on the inner ultra wide camera with Vision landmarks.
/// Runs only while asked (a 3D view is on screen and following is on). Nothing from the camera is kept or sent: each frame gives one
/// point, the middle between the eyes as the camera sees them (+x the viewer's right, +y up, +z toward them), and is let go.
final class HologramEyeTracker: NSObject, ARSessionDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum Tier: String { case off = "off", arkit = "ARKit face", arkitVision = "ARKit + Vision", camera = "inner camera + Vision" }

    private let lock = NSLock()
    private var latest: (point: SIMD3<Float>, time: TimeInterval)?
    /// What the pictures since the last look said, each once, with the time it was taken.
    private var sights: [Sight] = []
    private var tierValue = Tier.off
    private var deviceValue = ""
    private var arFrames = 0
    private var fallback = EyeFallback()
    private var activeAR: ObjectIdentifier?
    private var reportedVision = Set<String>()
    /// Bumped by every start and stop: work begun for an older one (the camera question, the watchdog) is dropped.
    private var generation = 0

    private var session: ARSession?
    private var capture: AVCaptureSession?
    private let arQueue = DispatchQueue(label: "app.localfrontier.hologram.arkit")
    /// One queue for every 3D view: the camera and Center Stage belong to the whole app.
    private static let captureQueue = DispatchQueue(label: "app.localfrontier.hologram.capture")
    private static let centerStage = CenterStageHold()
    private var holdsCenterStage = false            // on captureQueue
    private var captureObservers: [NSObjectProtocol] = []   // on captureQueue
    private let vision = VisionEyeRunner()
    /// Following the light of a camera that films this phone, not a face (LightFollower).
    private(set) var filming = false
    private var light = LightFollower(shortest: 1.0 / 20_000)   // on captureQueue
    private var newLight = false
    private var camera: AVCaptureDevice?                                          // on captureQueue
    /// How the screen is turned now (UIInterfaceOrientation's number).
    private var orientation = 1
    func shown(orientation o: Int) { lock.withLock { orientation = o } }
    private(set) var wanted = false
    /// The camera inside the opened iPhone Duo, or the one on its outside (every other iPhone's front camera).
    private(set) var inner = false
    private var lastFrame = 0.0
    private var lensDegrees: Float = 72
    /// Why there is no picture, when it is known: the camera is elsewhere (it comes back by itself), did not open (worth
    /// another try) or is not there.
    enum Trouble { case none, elsewhere, failed, missing }
    private var troubleValue = Trouble.none
    var trouble: Trouble { lock.withLock { troubleValue } }
    /// Should run, but the camera has given no picture for 3 seconds.
    var stalled: Bool {
        lock.withLock {
            (troubleValue == .failed || (troubleValue == .none && tierValue != .off)) && ProcessInfo.processInfo.systemUptime - lastFrame > 3
        }
    }
    private var quarterValue: Int?
    /// How the pictures' points lie now: when it changes, right and up did. Known at once where the lens's place says it,
    /// also before the first picture; else from the newest point. Nil for ARKit's own face, which does not turn with the screen.
    var quarter: Int? {
        lock.withLock {
            if filming || inner && (cameraOnly || tierValue == .camera) { return knownQuarter }
            return tierValue == .arkit ? nil : quarterValue
        }
    }
    private(set) var denied = false
    /// Skip ARKit: the inner camera with Vision face landmarks all the time, so tracking never changes method mid-view.
    /// A comparison switch in the 3D view (20 Dec 2026: the eye tracking works poorly). Read at start().
    /// Honour an explicit choice; the iPhone Duo's inner camera first otherwise.
    static var preferredCameraOnly: Bool {
        if let saved = UserDefaults.standard.object(forKey: cameraOnlyKey) as? Bool { return saved }
        #if compiler(>=6.4) && !PRE_DUO_SDK
        if #available(iOS 27.1, *) {
            return AVCaptureDevice.default(.builtInInnerUltraWideCamera, for: .video, position: .front) != nil
        }
        #endif
        return false
    }
    private(set) var cameraOnly = HologramEyeTracker.preferredCameraOnly
    static let cameraOnlyKey = "hologram.cameraOnly"
    /// Told (on the main queue) when the tier or camera changes, for the event log and the diagnostics line.
    var onChange: ((String) -> Void)?

    /// Where in the picture the face was last found.
    var seen: String? { vision.seen }
    /// Pictures a second and milliseconds of work for each, for the log.
    var pace: String { "\(Int(lock.withLock { rate }.rounded())) pictures a second, \(Int((vision.work * 1000).rounded())) ms each" }
    private var rate = 0.0, startedAt = 0.0, lastLook = 0.0   // under lock
    var tier: Tier { lock.withLock { tierValue } }
    var device: String { lock.withLock { deviceValue } }

    /// The newest eye point, if one came in the last 0.4 s.
    var eye: SIMD3<Float>? {
        #if targetEnvironment(simulator)
        // The simulator has no camera: a viewer who leans, for looking at the picture (centimetres, "right,up").
        if wanted, let t = ProcessInfo.processInfo.environment["TF_SIM_VIEWER"] {
            let v = t.split(separator: ",").compactMap { Float($0) }
            let on = ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 6) > 3
            if v.count == 2 { return SIMD3(on ? v[0] / 100 : 0, on ? v[1] / 100 : 0, 0.4) }
        }
        #endif
        return lock.withLock {
            guard let latest, ProcessInfo.processInfo.systemUptime - latest.time < 0.4 else { return nil }
            return latest.point
        }
    }

    /// The pictures' points since the last call, the oldest first.
    func takeSights() -> [Sight] {
        #if targetEnvironment(simulator)
        if let p = eye, ProcessInfo.processInfo.environment["TF_SIM_VIEWER"] != nil { return [Sight(point: p, time: ProcessInfo.processInfo.systemUptime)] }
        #endif
        return lock.withLock { defer { sights = [] }; return sights }
    }

    /// Called with the lock held.
    private func tell(_ s: Sight) {
        latest = (s.point, ProcessInfo.processInfo.systemUptime)
        sights.append(s)
        if sights.count > 12 { sights.removeFirst() }
    }

    /// When a picture was taken, on the clock everything here uses (seconds since the phone started). A camera that says
    /// something impossible is taken to be 50 ms behind.
    private static func taken(_ buffer: CMSampleBuffer, _ clock: CMClock?) -> Double {
        let now = ProcessInfo.processInfo.systemUptime, stamp = CMSampleBufferGetPresentationTimeStamp(buffer)
        let t = CMSyncConvertTime(stamp, from: clock ?? CMClockGetHostTimeClock(), to: CMClockGetHostTimeClock()).seconds
        return t.isFinite && now - t >= 0 && now - t < 0.3 ? t : now - 0.05
    }

    /// `inner`: the picture is on the iPhone Duo's inner screen. `cameraOnly`: Vision on the camera, without ARKit.
    /// `filming`: the light of the filming camera is followed.
    func start(inner: Bool, cameraOnly: Bool, filming: Bool = false) {
        guard !wanted else { return }
        wanted = true
        denied = false
        self.inner = inner
        self.cameraOnly = cameraOnly
        self.filming = filming
        let gen = lock.withLock {
            generation += 1
            reportedVision.removeAll()
            lastFrame = ProcessInfo.processInfo.systemUptime
            startedAt = lastFrame
            troubleValue = .none
            return generation
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            begin(gen)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    // Closed or stopped while the question was up: do not start the camera now.
                    guard self.wanted, gen == self.lock.withLock({ self.generation }) else { return }
                    self.lock.withLock { self.lastFrame = ProcessInfo.processInfo.systemUptime }
                    if granted { self.begin(gen) } else { self.denied = true; self.report("camera not allowed") }
                }
            }
        default:
            denied = true
            report("camera not allowed")
        }
    }

    func stop() {
        guard wanted else { return }
        wanted = false
        lock.withLock { generation += 1; activeAR = nil; latest = nil; sights = []; tierValue = .off; troubleValue = .none }
        session?.pause()
        session = nil
        stopCapture()
        vision.reset()
    }

    private func report(_ text: String) {
        let send: () -> Void = { self.onChange?(text) }
        if Thread.isMainThread { send() } else { DispatchQueue.main.async(execute: send) }
    }

    private func setTier(_ t: Tier, device: String? = nil) {
        let changed = lock.withLock { () -> Bool in
            let c = tierValue != t || (device != nil && device != deviceValue)
            tierValue = t
            if let device { deviceValue = device }
            return c
        }
        if changed { report("tier \(t.rawValue), \(self.device)") }
    }

    /// Once per outcome per session. A face can be found before it yields a usable eye point.
    private func receiveVision(_ result: VisionEyeRunner.Result, taken time: Double, generation gen: Int, expected: Tier) {
        let first = lock.withLock { () -> Bool in
            guard gen == generation, tierValue == expected else { return false }
            if let p = result.point, p.x.isFinite, p.y.isFinite, p.z.isFinite {
                tell(Sight(point: p, time: time, kind: result.kind, side: result.side, farKnown: result.farKnown, byBox: result.byBox, quarter: result.quarter))
                quarterValue = result.quarter
            }
            return reportedVision.insert(result.outcome + "\(orientation)").inserted
        }
        if first { report("Vision " + result.outcome + ", screen turned \(lock.withLock { orientation })") }
    }

    /// The turn for a light, as the lens sits. A face does not say it: someone at the side of a phone that lies flat is
    /// upright in another direction than the screen. Upright the inner lens's picture is upside down
    /// (a tester's iPhone, 26 Dec 2026), an ordinary front camera's lies on its side. Called with the lock held.
    private var knownQuarter: Int {
        let more = [1: 0, 2: 2, 3: 3, 4: 1][orientation] ?? 0
        return ((inner ? 2 : 3) + more) % 4
    }

    // MARK: Choosing

    private func begin(_ gen: Int) {
        if filming { startCamera(gen, why: "following the light of the filming camera") } else if cameraOnly { startCamera(gen, why: "camera only chosen") } else { startBest(gen) }
    }

    private func startBest(_ gen: Int) {
        guard ARFaceTrackingConfiguration.isSupported else { startCamera(gen, why: "ARKit face tracking not supported"); return }
        let configuration = ARFaceTrackingConfiguration()
        configuration.worldAlignment = .gravity
        configuration.isLightEstimationEnabled = false
        configuration.maximumNumberOfTrackedFaces = 1
        let formats = ARFaceTrackingConfiguration.supportedVideoFormats
        var chosen: ARConfiguration.VideoFormat?
        #if compiler(>=6.4) && !PRE_DUO_SDK
        if #available(iOS 27.1, *) {
            // As Ghostlight: the inner (upright panel) camera at its highest frame rate, then resolution.
            chosen = formats.filter { $0.captureDeviceType == .builtInInnerUltraWideCamera }.max { a, b in
                a.framesPerSecond != b.framesPerSecond ? a.framesPerSecond < b.framesPerSecond
                    : a.imageResolution.width * a.imageResolution.height < b.imageResolution.width * b.imageResolution.height
            }
        }
        #endif
        if chosen == nil { chosen = formats.first { $0.framesPerSecond >= 60 } }
        if let chosen { configuration.videoFormat = chosen }
        let f = configuration.videoFormat
        let label = Self.shortName(f.captureDeviceType) + " \(Int(f.imageResolution.width))x\(Int(f.imageResolution.height))@\(f.framesPerSecond)"
            + (chosen == nil ? " (default)" : "")
        report("ARKit formats: " + formats.map { Self.shortName($0.captureDeviceType) + "@\($0.framesPerSecond)" }.joined(separator: ", "))
        let s = ARSession()
        lock.withLock { arFrames = 0; fallback = EyeFallback(); activeAR = ObjectIdentifier(s) }
        s.delegate = self
        s.delegateQueue = arQueue
        session = s
        setTier(.arkit, device: label)
        s.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        // Ghostlight's watchdog: no ARKit frame in 2 s, then the inner camera with Vision.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.wanted, gen == self.lock.withLock({ self.generation }),
                  self.lock.withLock({
                      guard self.arFrames == 0 else { return false }
                      self.activeAR = nil
                      self.lastFrame = ProcessInfo.processInfo.systemUptime
                      return true
                  }) else { return }
            self.session?.pause()
            self.session = nil
            self.startCamera(gen, why: "ARKit gave no frames in 2 s")
        }
    }

    static func shortName(_ t: AVCaptureDevice.DeviceType) -> String {
        #if compiler(>=6.4) && !PRE_DUO_SDK
        if #available(iOS 27.1, *) {
            if t == .builtInInnerUltraWideCamera { return "inner UW" }
            if t == .builtInOuterUltraWideCamera { return "outer UW" }
        }
        #endif
        switch t {
        case .builtInTrueDepthCamera: return "TrueDepth"
        case .builtInUltraWideCamera: return "UW"
        case .builtInWideAngleCamera: return "wide"
        default: return t.rawValue.replacingOccurrences(of: "AVCaptureDeviceTypeBuiltIn", with: "")
        }
    }

    // MARK: Tiers 1 and 2: ARKit

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // Only numbers leave this function; the frame and its image are not kept.
        var native: SIMD3<Float>?
        let inverseCamera = simd_inverse(frame.camera.transform)
        if let face = frame.anchors.lazy.compactMap({ $0 as? ARFaceAnchor }).first(where: { $0.isTracked }) {
            let inCamera = inverseCamera * face.transform
            // The bridge between the eyes and each eye, in the face's own metres (+x is the user's left).
            func point(_ x: Float) -> SIMD3<Float> {
                let p = inCamera * SIMD4<Float>(x, 0.025, 0.055, 1)
                return SIMD3(p.x, p.y, p.z)
            }
            let p = FoldStage.panelCameraPoint(point(0), inverseCamera: inverseCamera, leftToRight: point(-0.0315) - point(0.0315))
            if p.x.isFinite, p.y.isFinite, p.z > 0.08, p.z < 1.5 { native = p }
        }
        // Keep the last working orientation even if ARKit recovers for just one frame.
        // Swap the source and point together so a late Vision result cannot overwrite a native point.
        var change: String?
        let gen = lock.withLock { () -> Int? in
            guard activeAR == ObjectIdentifier(session) else { return nil }
            arFrames += 1
            lastFrame = ProcessInfo.processInfo.systemUptime
            let needsVision = fallback.needsVision(at: frame.timestamp, hasUsablePoint: native != nil)
            if !needsVision, let native { tell(Sight(point: native, time: frame.timestamp, kind: .native)) }
            guard native != nil || needsVision else { return nil }
            let source: Tier = needsVision ? .arkitVision : .arkit
            if tierValue != source {
                tierValue = source
                change = "tier \(source.rawValue), \(deviceValue)"
            }
            return needsVision ? generation : nil
        }
        if let change { report(change) }
        guard let gen else { return }
        let time = frame.timestamp
        vision.submit(frame.capturedImage, intrinsics: frame.camera.intrinsics, time: time) { [weak self] result in
            self?.receiveVision(result, taken: time, generation: gen, expected: .arkitVision)
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        report("ARKit failed: \(error.localizedDescription)")
    }

    // MARK: Tier 3: the inner camera with Vision

    private func startCamera(_ gen: Int, why: String) {
        report(why)
        let types: [AVCaptureDevice.DeviceType] = {
            var t: [AVCaptureDevice.DeviceType] = []
            #if compiler(>=6.4) && !PRE_DUO_SDK
            if #available(iOS 27.1, *) { t.append(inner ? .builtInInnerUltraWideCamera : .builtInOuterUltraWideCamera) }
            #endif
            return t + [.builtInTrueDepthCamera, .builtInUltraWideCamera, .builtInWideAngleCamera]
        }()
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .front).devices
        guard let device = types.lazy.compactMap({ t in devices.first { $0.deviceType == t } }).first else {
            fail(gen, "no front camera", .missing)
            return
        }
        Self.captureQueue.async { [weak self] in
            guard let self, gen == self.lock.withLock({ self.generation }) else { return }
            let s = AVCaptureSession()
            s.beginConfiguration()
            s.sessionPreset = .inputPriority
            guard let input = try? AVCaptureDeviceInput(device: device), s.canAddInput(input) else {
                s.commitConfiguration()
                self.fail(gen, "camera input failed", .failed)
                return
            }
            s.addInput(input)
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)]
            output.setSampleBufferDelegate(self, queue: Self.captureQueue)
            guard s.canAddOutput(output) else { s.commitConfiguration(); self.fail(gen, "camera output failed", .failed); return }
            s.addOutput(output)
            // Center Stage pans and crops, which bends the rays: off while this runs, as it was afterwards. Before the format:
            // while it is on, some picture rates are refused, and that closes the app.
            if device.formats.contains(where: \.isCenterStageSupported), !self.holdsCenterStage {
                self.holdsCenterStage = true
                Self.centerStage.take()
            }
            let label = Self.configureFormat(device, quick: !self.filming)
            let degrees = device.activeFormat.videoFieldOfView
            self.camera = device
            self.light = LightFollower(shortest: device.activeFormat.minExposureDuration.seconds)
            if self.filming { self.expose() } else { Self.exposeByItself(device) }
            self.lock.withLock { self.lensDegrees = degrees > 20 ? degrees : 72 }
            if let c = output.connection(with: .video) {
                if c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = .off }
                if c.isCameraIntrinsicMatrixDeliverySupported { c.isCameraIntrinsicMatrixDeliveryEnabled = true }
                // As the lens sees it: mirrored, a lean to the right would look like one to the left.
                if c.isVideoMirroringSupported {
                    c.automaticallyAdjustsVideoMirroring = false
                    c.isVideoMirrored = false
                }
            }
            s.commitConfiguration()
            let center = NotificationCenter.default
            self.captureObservers = [
                center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: s, queue: nil) { [weak self] _ in
                    self?.interrupted(gen, true)
                },
                center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: s, queue: nil) { [weak self] _ in
                    self?.interrupted(gen, false)
                },
            ]
            self.capture = s
            s.startRunning()
            self.setTier(.camera, device: label + (s.isRunning ? "" : " (did not start)"))
        }
    }

    private func stopCapture() {
        // Holds the tracker until the camera is off, also when its view is gone already.
        Self.captureQueue.async { [self] in
            captureObservers.forEach(NotificationCenter.default.removeObserver)
            captureObservers = []
            capture?.outputs.forEach { ($0 as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil, queue: nil) }
            capture?.stopRunning()
            capture = nil
            if let camera { Self.exposeByItself(camera) }
            camera = nil
            if holdsCenterStage { holdsCenterStage = false; Self.centerStage.release() }
        }
    }

    /// A picture so short that only the light is left in it.
    private func expose() {
        guard let camera, camera.isExposureModeSupported(.custom), (try? camera.lockForConfiguration()) != nil else { return }
        let f = camera.activeFormat
        // Compared as the camera's own times: a rounding below its shortest would close the app.
        let time = CMTimeMinimum(CMTimeMaximum(CMTime(seconds: light.exposure, preferredTimescale: 1_000_000_000), f.minExposureDuration), f.maxExposureDuration)
        camera.setExposureModeCustom(duration: time, iso: f.minISO)
        camera.unlockForConfiguration()
    }

    private static func exposeByItself(_ camera: AVCaptureDevice) {
        guard camera.exposureMode != .continuousAutoExposure, camera.isExposureModeSupported(.continuousAutoExposure),
              (try? camera.lockForConfiguration()) != nil else { return }
        camera.exposureMode = .continuousAutoExposure
        camera.unlockForConfiguration()
    }

    /// The light's place in one picture, as a point half a metre away: only its direction is used.
    private func followLight(_ pixels: CVPixelBuffer, focal: Float, taken time: Double) {
        guard CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard CVPixelBufferIsPlanar(pixels), let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { return }
        let w = CVPixelBufferGetWidthOfPlane(pixels, 0), h = CVPixelBufferGetHeightOfPlane(pixels, 0)
        let before = light.exposure
        let step = light.step(base.assumingMemoryBound(to: UInt8.self), width: w, height: h, row: CVPixelBufferGetBytesPerRowOfPlane(pixels, 0))
        let exposure = light.exposure
        if exposure != before { expose() }
        guard let spot = step.spot else { return }
        let first = lock.withLock { () -> String? in
            guard tierValue == .camera else { return nil }
            let q = knownQuarter, z: Float = 0.5
            let m = FaceTurn.turned(SIMD2(spot.x - Float(w) / 2, Float(h) / 2 - spot.y), q)
            tell(Sight(point: SIMD3(-m.x / focal * z, m.y / focal * z, z), time: time, kind: .light, quarter: q))
            quarterValue = q
            if step.isNew { newLight = true }
            return step.isNew ? "light found, picture turned \(q * 90), screen turned \(orientation), 1/\(Int(1 / exposure)) s" : nil
        }
        if let first { report(first) }
    }

    /// Reset view: which light is meant is chosen again.
    func chooseLightAgain() {
        Self.captureQueue.async { self.light.chooseAgain(); self.expose(); self.lock.withLock { self.latest = nil; self.sights = [] } }
    }

    /// True once after another light was taken: its place is the new middle.
    func tookNewLight() -> Bool { lock.withLock { defer { newLight = false }; return newLight } }

    private func fail(_ gen: Int, _ why: String, _ trouble: Trouble) {
        guard lock.withLock({ gen == generation ? { troubleValue = trouble; return true }() : false }) else { return }
        setTier(.off, device: why)
    }

    private func interrupted(_ gen: Int, _ on: Bool) {
        let known = lock.withLock { () -> Bool in
            guard gen == generation else { return false }
            troubleValue = on ? .elsewhere : .none
            lastFrame = ProcessInfo.processInfo.systemUptime
            return true
        }
        if known { report(on ? "the camera is used elsewhere" : "the camera is back") }
    }

    /// Center Stage, a setting of the whole app: off while any 3D view uses the camera, then as it was. Used on
    /// `captureQueue` only.
    private final class CenterStageHold: @unchecked Sendable {
        private var users = 0
        private var saved: (mode: AVCaptureDevice.CenterStageControlMode, enabled: Bool)?
        func take() {
            if users == 0 { saved = (AVCaptureDevice.centerStageControlMode, AVCaptureDevice.isCenterStageEnabled) }
            users += 1
            AVCaptureDevice.centerStageControlMode = .app
            AVCaptureDevice.isCenterStageEnabled = false
        }
        func release() {
            users -= 1
            guard users == 0, let saved else { return }
            AVCaptureDevice.centerStageControlMode = .app
            AVCaptureDevice.isCenterStageEnabled = saved.enabled
            AVCaptureDevice.centerStageControlMode = saved.mode
            self.saved = nil
        }
    }

    /// The format that sees the most, counted across its narrower side first: a viewer who leans must stay in the picture,
    /// and in a 1280x720 one they were lost at its edge (a tester's iPhone, 26 Dec 2026). Of equals the one nearest to
    /// 1280 wide, at 30 frames a second: the view glides between them, and the model may be answering beside it.
    private static func configureFormat(_ device: AVCaptureDevice, quick: Bool) -> String {
        func size(_ f: AVCaptureDevice.Format) -> CMVideoDimensions { CMVideoFormatDescriptionGetDimensions(f.formatDescription) }
        func rate(_ f: AVCaptureDevice.Format) -> Double { f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0 }
        func sees(_ f: AVCaptureDevice.Format) -> (narrow: Int, wide: Int) {
            let d = size(f), across = Double(f.videoFieldOfView) * .pi / 180
            let up = 2 * atan(tan(across / 2) * Double(d.height) / Double(max(d.width, 1)))
            let a = Int((across * 180 / .pi).rounded()), b = Int((up * 180 / .pi).rounded())
            return (min(a, b), max(a, b))
        }
        let fitting = device.formats.filter { let d = size($0); return d.width >= 640 && d.width <= 4100 && d.height >= 480 && rate($0) >= 29 }
        func better(_ a: AVCaptureDevice.Format, _ b: AVCaptureDevice.Format) -> Bool {   // a before b
            let x = sees(a), y = sees(b)
            if abs(x.narrow - y.narrow) > 1 { return x.narrow > y.narrow }
            if abs(x.wide - y.wide) > 1 { return x.wide > y.wide }
            if quick, (rate(a) >= 59) != (rate(b) >= 59) { return rate(a) >= 59 }
            return abs(size(a).width - 1280) < abs(size(b).width - 1280)
        }
        if let best = fitting.min(by: better), (try? device.lockForConfiguration()) != nil {
            device.activeFormat = best
            // Straightened pictures are cut narrower.
            if device.isGeometricDistortionCorrectionSupported { device.isGeometricDistortionCorrectionEnabled = false }
            // Following a light counts on 30 a second. A face: as many as there are, fewer in a dark room so each is brighter.
            let fast = quick && rate(best) >= 59 && (!device.isCenterStageActive || (best.videoFrameRateRangeForCenterStage?.maxFrameRate ?? 0) >= 59)
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: fast ? 60 : 30)
            let slowest = best.videoSupportedFrameRateRanges.map(\.minFrameRate).min() ?? 30
            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: quick && slowest <= 24 ? 24 : fast ? 60 : 30)
            if device.isLowLightBoostSupported { device.automaticallyEnablesLowLightBoostWhenAvailable = quick }
            if device.minAvailableVideoZoomFactor < device.videoZoomFactor { device.videoZoomFactor = device.minAvailableVideoZoomFactor }
            device.unlockForConfiguration()
        }
        let d = size(device.activeFormat), v = sees(device.activeFormat)
        let widest = device.formats.map { sees($0).wide }.max() ?? 0
        return shortName(device.deviceType) + " \(d.width)x\(d.height), up to \(Int(rate(device.activeFormat))) a second, sees \(v.wide) by \(v.narrow) degrees, widest of all \(widest)"
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = Self.taken(sampleBuffer, capture?.synchronizationClock)
        var intrinsics: simd_float3x3?
        if let data = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix, attachmentModeOut: nil) as? Data,
           data.count >= MemoryLayout<simd_float3x3>.size {
            intrinsics = data.withUnsafeBytes { $0.loadUnaligned(as: simd_float3x3.self) }
        }
        let (gen, degrees, known, guess) = lock.withLock { () -> (Int, Float, Int?, Int) in
            let now = ProcessInfo.processInfo.systemUptime, gap = now - lastFrame
            if gap > 0.001, gap < 1 { rate += (1 / gap - rate) * 0.05 }
            lastFrame = now
            // Where the eyes are does not depend on how the head is held: with the inner lens the turn is known, and a
            // viewer who lies on their side must not turn it (a tester's iPhone, 26 Dec 2026).
            return (generation, lensDegrees, inner ? knownQuarter : nil, knownQuarter)
        }
        if filming {
            var focal = EyePoint.focal(longSide: Float(max(CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels))), degrees: degrees)
            if let k = intrinsics, abs(k.columns.0.x) > 10 { focal = abs(k.columns.0.x) }
            followLight(pixels, focal: focal, taken: time)
            return
        }
        // Nobody there for 3 s: a look eight times a second is enough, and keeps the phone cool. The first find brings all back.
        let look = lock.withLock { () -> Bool in
            let now = ProcessInfo.processInfo.systemUptime
            if now - max(latest?.time ?? 0, startedAt) > 3, now - lastLook < 0.12 { return false }
            lastLook = now
            return true
        }
        guard look else { return }
        vision.submit(pixels, intrinsics: intrinsics, degrees: degrees, known: known, guess: guess, time: time) { [weak self] result in
            self?.receiveVision(result, taken: time, generation: gen, expected: .camera)
        }
    }
}

/// Vision face landmarks on one frame at a time (a busy runner drops frames). The picture is taken as it comes; which way
/// up it is, the lens's place or the face says (FaceFinder).
private final class VisionEyeRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.localfrontier.hologram.vision", qos: .userInitiated)
    private let lock = NSLock()
    private var busy = false
    private let finder = FaceFinder()      // on queue
    private var finderEpoch = -1           // on queue
    private var epoch = 0
    private var workValue = 0.0
    /// Seconds one picture takes, about.
    var work: Double { lock.withLock { workValue } }
    /// Where the face was when it was last found, for the log.
    private var lastSeen: String?
    var seen: String? { lock.withLock { lastSeen } }

    func reset() { lock.withLock { epoch += 1; lastSeen = nil } }

    struct Result {
        let outcome: String
        var point: SIMD3<Float>? = nil
        var quarter: Int? = nil
        var kind = Sight.Kind.eyes, side: Float = 0.5, farKnown = true, byBox: SIMD3<Float>? = nil
    }

    /// `degrees`: the lens's angle across the picture, for a frame without intrinsics.
    func submit(_ pixels: CVPixelBuffer, intrinsics: simd_float3x3?, degrees: Float = 72, known: Int? = nil, guess: Int = 0, time: Double, done: @escaping (Result) -> Void) {
        let stamp = lock.withLock { () -> Int? in
            guard !busy else { return nil }
            busy = true
            return epoch
        }
        guard let stamp else { return }
        let box = PixelBox(pixels)
        queue.async { [self] in
            let result = run(box.buffer, intrinsics: intrinsics, degrees: degrees, known: known, guess: guess, time: time, stamp: stamp)
            let current = lock.withLock {
                busy = false
                return epoch == stamp
            }
            if current { done(result) }
        }
    }

    private func run(_ pixels: CVPixelBuffer, intrinsics: simd_float3x3?, degrees: Float, known: Int?, guess: Int, time: Double, stamp: Int) -> Result {
        let began = CACurrentMediaTime()
        guard lock.withLock({ epoch == stamp }) else { return Result(outcome: "stopped") }
        if finderEpoch != stamp { finder.reset(); finderEpoch = stamp }
        var focal = EyePoint.focal(longSide: Float(max(CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels))), degrees: degrees)
        if let k = intrinsics, abs(k.columns.0.x) > 10 { focal = abs(k.columns.0.x) }
        let found = finder.find(CIImage(cvPixelBuffer: pixels), known: known, guess: guess, focal: focal, time: time)
        lock.withLock {
            guard epoch == stamp else { return }
            workValue += (CACurrentMediaTime() - began - workValue) * 0.1
            if let found { lastSeen = found.side < 0.18 ? "at the picture's edge" : "in the picture's middle" }
        }
        guard let found else { return Result(outcome: "frame without face") }
        // The finder has stood the picture up already.
        guard let p = EyePoint.point(found.middle, far: found.far, focal: focal) else {
            return Result(outcome: "face found, no usable eye point")
        }
        return Result(outcome: "\(found.how == .eyes ? "eyes found" : "face found by its box"), picture turned \(found.quarter * 90)",
                      point: p, quarter: found.quarter, kind: found.how == .eyes ? .eyes : .box, side: found.side, farKnown: found.farKnown,
                      byBox: found.byBox.flatMap { EyePoint.point($0, far: found.far, focal: focal) })
    }

    private final class PixelBox: @unchecked Sendable { let buffer: CVPixelBuffer; init(_ b: CVPixelBuffer) { buffer = b } }
}
