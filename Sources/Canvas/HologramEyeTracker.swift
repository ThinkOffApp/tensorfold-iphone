// Adapted from Ghostlight (MIT, Nyllon LLC): the tiers of Tracking/ARKitFaceEyeProvider.swift (ARKit face, ARKit + Vision, inner camera + Vision) and its VisionEyeTriangulator. Licence: Resources/Acknowledgements/Ghostlight-LICENSE.txt.
import ARKit
import AVFoundation
import Vision
import simd

/// Where the viewer's eyes are, for the 3D Canvas's fold stage, chosen as Ghostlight does:
/// 1. ARKit face tracking, on the iPhone Duo's inner camera format when there is one (else ARKit's default front one).
/// 2. ARKit + Vision: after 150 ms without usable ARKit input, Vision face landmarks on the same
///    frames, trying image orientations until a face is found.
/// 3. Inner camera + Vision: when ARKit face tracking is not supported, or delivers no frame within 2 s, an
///    AVCaptureSession on the inner ultra wide camera with Vision landmarks.
/// Runs only while asked (the fold stage is on screen). Nothing from the camera is kept or sent: each frame gives one
/// point, the middle between the eyes in the wall panel's camera space (+x screen right, +y up the wall, +z toward
/// the viewer), and is let go.
final class HologramEyeTracker: NSObject, ARSessionDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum Tier: String { case off = "off", arkit = "ARKit face", arkitVision = "ARKit + Vision", camera = "inner camera + Vision" }

    private let lock = NSLock()
    private var latest: (point: SIMD3<Float>, time: TimeInterval)?
    private var tierValue = Tier.off
    private var deviceValue = ""
    private var innerLens = false
    var usesPanelCamera: Bool { lock.withLock { tierValue != .off && innerLens } }
    private var arFrames = 0
    private var fallback = EyeFallback()
    private var activeAR: ObjectIdentifier?
    private var reportedVision = Set<String>()
    /// Bumped by every start and stop: work begun for an older one (the camera question, the watchdog) is dropped.
    private var generation = 0

    private var session: ARSession?
    private var capture: AVCaptureSession?
    private var centerStage: (mode: AVCaptureDevice.CenterStageControlMode, enabled: Bool)?
    private let arQueue = DispatchQueue(label: "app.localfrontier.hologram.arkit")
    private let captureQueue = DispatchQueue(label: "app.localfrontier.hologram.capture")
    private let vision = VisionEyeRunner()
    private(set) var wanted = false
    private(set) var denied = false
    /// Skip ARKit: the inner camera with Vision face landmarks all the time, so tracking never changes method mid-view.
    /// A comparison switch in the 3D view (20 Dec 2026: the eye tracking works poorly). Read at start().
    /// Honour an explicit choice. For a first fold session prefer the lens whose pose we can project.
    static var preferredCameraOnly: Bool {
        if let saved = UserDefaults.standard.object(forKey: cameraOnlyKey) as? Bool { return saved }
        #if compiler(>=6.4) && !PRE_DUO_SDK
        if #available(iOS 27.1, *) {
            return AVCaptureDevice.default(.builtInInnerUltraWideCamera, for: .video, position: .front) != nil
        }
        #endif
        return false
    }
    var cameraOnly = HologramEyeTracker.preferredCameraOnly
    static let cameraOnlyKey = "hologram.cameraOnly"
    /// Told (on the main queue) when the tier or camera changes, for the event log and the diagnostics line.
    var onChange: ((String) -> Void)?

    var tier: Tier { lock.withLock { tierValue } }
    var device: String { lock.withLock { deviceValue } }

    /// The newest eye point, if one came in the last 0.4 s.
    var eye: SIMD3<Float>? {
        lock.withLock {
            guard let latest, ProcessInfo.processInfo.systemUptime - latest.time < 0.4 else { return nil }
            return latest.point
        }
    }

    func start() {
        guard !wanted else { return }
        wanted = true
        let gen = lock.withLock { generation += 1; reportedVision.removeAll(); return generation }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            begin(gen)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    // Closed or stopped while the question was up: do not start the camera now.
                    guard self.wanted, gen == self.lock.withLock({ self.generation }) else { return }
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
        lock.withLock { generation += 1; activeAR = nil; latest = nil; tierValue = .off }
        session?.pause()
        session = nil
        stopCapture()
        vision.reset()
    }

    private func report(_ text: String) {
        let send: () -> Void = { self.onChange?(text) }
        if Thread.isMainThread { send() } else { DispatchQueue.main.async(execute: send) }
    }

    private func setTier(_ t: Tier, device: String? = nil, lens: AVCaptureDevice.DeviceType? = nil) {
        let changed = lock.withLock { () -> Bool in
            let c = tierValue != t || (device != nil && device != deviceValue)
            innerLens = false
            #if compiler(>=6.4) && !PRE_DUO_SDK
            if #available(iOS 27.1, *) { innerLens = lens == .builtInInnerUltraWideCamera }
            #endif
            tierValue = t
            if let device { deviceValue = device }
            return c
        }
        if changed { report("tier \(t.rawValue), \(self.device)") }
    }

    /// Once per outcome per session. A face can be found before it yields a usable eye point.
    private func receiveVision(_ result: VisionEyeRunner.Result, generation gen: Int, expected: Tier) {
        let first = lock.withLock { () -> Bool in
            guard gen == generation, tierValue == expected else { return false }
            if let p = result.point, p.x.isFinite, p.y.isFinite, p.z.isFinite { latest = (p, ProcessInfo.processInfo.systemUptime) }
            return reportedVision.insert(result.outcome).inserted
        }
        if first { report("Vision " + result.outcome) }
    }

    // MARK: Choosing

    private func begin(_ gen: Int) {
        if cameraOnly { startCamera(gen, why: "camera only chosen") } else { startBest(gen) }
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
        setTier(.arkit, device: label, lens: f.captureDeviceType)
        s.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        // Ghostlight's watchdog: no ARKit frame in 2 s, then the inner camera with Vision.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.wanted, gen == self.lock.withLock({ self.generation }),
                  self.lock.withLock({
                      guard self.arFrames == 0 else { return false }
                      self.activeAR = nil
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
            let needsVision = fallback.needsVision(at: frame.timestamp, hasUsablePoint: native != nil)
            if !needsVision, let native { latest = (native, ProcessInfo.processInfo.systemUptime) }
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
        vision.submit(frame.capturedImage, intrinsics: frame.camera.intrinsics) { [weak self] result in
            self?.receiveVision(result, generation: gen, expected: .arkitVision)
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
            if #available(iOS 27.1, *) { t.append(.builtInInnerUltraWideCamera) }
            #endif
            return t + [.builtInTrueDepthCamera, .builtInUltraWideCamera, .builtInWideAngleCamera]
        }()
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .front).devices
        guard let device = types.lazy.compactMap({ t in devices.first { $0.deviceType == t } }).first ?? devices.first else {
            setTier(.off, device: "no front camera")
            return
        }
        captureQueue.async { [weak self] in
            guard let self, gen == self.lock.withLock({ self.generation }) else { return }
            let s = AVCaptureSession()
            s.beginConfiguration()
            s.sessionPreset = .inputPriority
            guard let input = try? AVCaptureDeviceInput(device: device), s.canAddInput(input) else {
                s.commitConfiguration()
                self.setTier(.off, device: "camera input failed")
                return
            }
            s.addInput(input)
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)]
            output.setSampleBufferDelegate(self, queue: self.captureQueue)
            guard s.canAddOutput(output) else { s.commitConfiguration(); self.setTier(.off, device: "camera output failed"); return }
            s.addOutput(output)
            let label = Self.configureFormat(device)
            if let c = output.connection(with: .video) {
                if c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = .off }
                if c.isCameraIntrinsicMatrixDeliverySupported { c.isCameraIntrinsicMatrixDeliveryEnabled = true }
            }
            s.commitConfiguration()
            // Center Stage pans and crops, which bends the rays: off while this runs, as it was afterwards.
            if device.activeFormat.isCenterStageSupported {
                self.centerStage = (AVCaptureDevice.centerStageControlMode, AVCaptureDevice.isCenterStageEnabled)
                AVCaptureDevice.centerStageControlMode = .app
                AVCaptureDevice.isCenterStageEnabled = false
            }
            self.capture = s
            s.startRunning()
            self.setTier(.camera, device: label + (s.isRunning ? "" : " (did not start)"), lens: device.deviceType)
        }
    }

    private func stopCapture() {
        captureQueue.async { [weak self] in
            guard let self else { return }
            self.capture?.stopRunning()
            self.capture = nil
            if let saved = self.centerStage {
                AVCaptureDevice.centerStageControlMode = .app
                AVCaptureDevice.isCenterStageEnabled = saved.enabled
                AVCaptureDevice.centerStageControlMode = saved.mode
                self.centerStage = nil
            }
        }
    }

    /// As Ghostlight: a 640x480 to 1280x960 format at 30 to 60 frames a second, the fastest, then the largest.
    private static func configureFormat(_ device: AVCaptureDevice) -> String {
        func fps(_ f: AVCaptureDevice.Format) -> Double { min(f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0, 60) }
        func px(_ f: AVCaptureDevice.Format) -> Int32 { let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription); return d.width * d.height }
        let fitting = device.formats.filter { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width >= 640 && d.width <= 1280 && d.height >= 480 && d.height <= 960 && fps(f) >= 29
        }
        if let best = fitting.max(by: { abs(fps($0) - fps($1)) > 1 ? fps($0) < fps($1) : px($0) < px($1) }),
           (try? device.lockForConfiguration()) != nil {
            device.activeFormat = best
            let rate = CMTime(value: 1, timescale: CMTimeScale(max(30, Int32(fps(best).rounded()))))
            device.activeVideoMinFrameDuration = rate
            device.activeVideoMaxFrameDuration = rate
            device.unlockForConfiguration()
        }
        let d = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        return shortName(device.deviceType) + " \(d.width)x\(d.height)"
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var intrinsics: simd_float3x3?
        if let data = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix, attachmentModeOut: nil) as? Data,
           data.count >= MemoryLayout<simd_float3x3>.size {
            intrinsics = data.withUnsafeBytes { $0.loadUnaligned(as: simd_float3x3.self) }
        }
        let gen = lock.withLock { generation }
        vision.submit(pixels, intrinsics: intrinsics) { [weak self] result in
            self?.receiveVision(result, generation: gen, expected: .camera)
        }
    }
}

/// Vision face landmarks on one frame at a time (a busy runner drops frames), trying the orientations a front
/// camera image may come in until a face is found, then keeping that one (Ghostlight's AutoProbingVisionRunner).
private final class VisionEyeRunner: @unchecked Sendable {
    private struct Probe { let orientation: CGImagePropertyOrientation; let mirrored: Bool; let swaps: Bool }
    private static let probes = [Probe(orientation: .down, mirrored: false, swaps: false), Probe(orientation: .up, mirrored: false, swaps: false),
                                 Probe(orientation: .leftMirrored, mirrored: true, swaps: true), Probe(orientation: .right, mirrored: false, swaps: true),
                                 Probe(orientation: .left, mirrored: false, swaps: true)]
    private let queue = DispatchQueue(label: "app.localfrontier.hologram.vision", qos: .userInteractive)
    private let lock = NSLock()
    private var busy = false
    private var search = EyeProbes()
    private var epoch = 0

    func reset() { lock.withLock { epoch += 1; search = EyeProbes() } }

    struct Result {
        let outcome: String
        var point: SIMD3<Float>? = nil
    }

    func submit(_ pixels: CVPixelBuffer, intrinsics: simd_float3x3?, done: @escaping (Result) -> Void) {
        let ticket = lock.withLock { () -> (Int, Int)? in
            guard !busy else { return nil }
            busy = true
            return (epoch, search.index)
        }
        guard let (stamp, index) = ticket else { return }
        let box = PixelBox(pixels)
        queue.async { [self] in
            let result = run(box.buffer, intrinsics: intrinsics, probe: Self.probes[index])
            let current = lock.withLock {
                busy = false
                guard epoch == stamp else { return false }
                search.record(usable: result.point != nil, count: Self.probes.count)
                return true
            }
            if current { done(result) }
        }
    }

    private func run(_ pixels: CVPixelBuffer, intrinsics: simd_float3x3?, probe: Probe) -> Result {
        let request = VNDetectFaceLandmarksRequest()
        let succeeded = (try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: probe.orientation).perform([request])) != nil
        guard succeeded,
              let face = request.results?.max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height })
        else {
            return Result(outcome: succeeded ? "frame without face" : "request failed")
        }
        let w = Float(CVPixelBufferGetWidth(pixels)), h = Float(CVPixelBufferGetHeight(pixels))
        let size = probe.swaps ? SIMD2(h, w) : SIMD2(w, h)
        var k = intrinsics
        if k == nil, probe.swaps {
            let f = w * 0.5 / tan(72 * .pi / 360)
            k = simd_float3x3(SIMD3(f, 0, 0), SIMD3(0, f, 0), SIMD3(w * 0.5, h * 0.5, 1))
        }
        let (l, r) = Self.eyes(face)
        guard let p = VisionEyeTriangulator.eye(left: l, right: r, imageSize: size, intrinsics: k, mirrored: probe.mirrored),
              p.z > 0.08, p.z < 1.5 else { return Result(outcome: "face found, no usable eye point") }
        return Result(outcome: "face found, eye point accepted", point: p)
    }

    /// The two eye centres in the oriented image (0...1, origin bottom left): pupils, else eye outlines, else a guess.
    private static func eyes(_ face: VNFaceObservation) -> (SIMD2<Float>, SIMD2<Float>) {
        let b = face.boundingBox
        func centre(_ r: VNFaceLandmarkRegion2D?) -> SIMD2<Float>? {
            guard let r, r.pointCount > 0 else { return nil }
            let p = r.normalizedPoints
            let mx = p.map(\.x).reduce(0, +) / CGFloat(r.pointCount), my = p.map(\.y).reduce(0, +) / CGFloat(r.pointCount)
            return SIMD2(Float(b.origin.x + mx * b.width), Float(b.origin.y + my * b.height))
        }
        let l = centre(face.landmarks?.leftPupil) ?? centre(face.landmarks?.leftEye)
            ?? SIMD2(Float(b.origin.x + 0.31 * b.width), Float(b.origin.y + 0.62 * b.height))
        let r = centre(face.landmarks?.rightPupil) ?? centre(face.landmarks?.rightEye)
            ?? SIMD2(Float(b.origin.x + 0.69 * b.width), Float(b.origin.y + 0.62 * b.height))
        return (l, r)
    }

    private final class PixelBox: @unchecked Sendable { let buffer: CVPixelBuffer; init(_ b: CVPixelBuffer) { buffer = b } }
}

/// Ghostlight's VisionEyeTriangulator: two eye centres in an image to a 3D point in panel camera space, taking the
/// eyes to be 63 mm apart. Depth from their distance in pixels and the focal length (intrinsics, else a 72° view).
enum VisionEyeTriangulator {
    static func eye(left: SIMD2<Float>, right: SIMD2<Float>, imageSize: SIMD2<Float>, intrinsics: simd_float3x3?,
                    mirrored: Bool) -> SIMD3<Float>? {
        let w = imageSize.x, h = imageSize.y
        guard w > 1, h > 1, left.x.isFinite, left.y.isFinite, right.x.isFinite, right.y.isFinite else { return nil }
        let ipd = simd_length(SIMD2((right.x - left.x) * w, (right.y - left.y) * h))
        guard ipd > 1e-3 else { return nil }
        var fx = w * 0.5 / tan(72 * .pi / 360), fy = fx
        if let k = intrinsics, abs(k.columns.0.x) > 10, abs(k.columns.1.y) > 10 {
            let k00 = abs(k.columns.0.x), k11 = abs(k.columns.1.y), k02 = abs(k.columns.2.x), k12 = abs(k.columns.2.y)
            // Intrinsics of a landscape sensor with a portrait image (or the other way): swap the axes.
            let swap = (h > w * 1.05 && k02 > k12 * 1.05) || (w > h * 1.05 && k12 > k02 * 1.05)
            fx = swap ? k11 : k00
            fy = swap ? k00 : k11
        }
        let z = min(max(fx * 0.063 / max(ipd, 4), 0.16), 1.15)
        let mid = (left + right) * 0.5
        let x = (mirrored ? 1 : -1) * ((mid.x - 0.5) * w / fx) * z
        let y = ((mid.y - 0.5) * h / fy) * z
        let p = SIMD3(x, y, z)
        return p.x.isFinite && p.y.isFinite ? p : nil
    }
}
