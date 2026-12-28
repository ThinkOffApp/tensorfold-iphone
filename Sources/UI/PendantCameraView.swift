#if os(iOS)
import SwiftUI

/// The pendant's camera while its page is open: asks the board for pictures, follows it through its restart into camera
/// mode, and keeps only the newest picture, in memory.
@MainActor
final class PendantCamera: ObservableObject {
    @Published private(set) var phase = PendantCameraCore.Phase.idle
    @Published private(set) var picture: UIImage?
    @Published private(set) var perSecond = 0.0

    private struct Ended: Error { let phase: PendantCameraCore.Phase }

    private let bridge = PendantHIDBridge.shared
    private var run: Task<Void, Never>?
    private var assembler = PendantCameraCore.Assembler()
    private var rate = PendantCameraCore.Rate()
    private var newest: Data?
    private var decoding = false
    private var lastPictureAt = 0.0
    /// Decides again about the screen when the pictures end; set while they run.
    private var screenOwner: LocalAPIServer?

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func start(_ api: LocalAPIServer) {
        guard !phase.running else { return }
        phase = .looking
        screenOwner = api
        assembler = PendantCameraCore.Assembler()
        rate = PendantCameraCore.Rate()
        run = Task {
            do {
                #if DEBUG
                if Self.demo { try await playDemo() }
                #endif
                try await turnOn()
                try await stayOn()
            } catch {
                guard !Task.isCancelled else { return }
                end((error as? Ended)?.phase ?? .stopped)
            }
        }
    }

    func stop(_ last: PendantCameraCore.Phase = .idle) {
        guard phase.running else { return }
        end(last)
    }

    private func end(_ last: PendantCameraCore.Phase) {
        run?.cancel()
        run = nil
        bridge.unwatchVideo()
        Task { _ = try? await bridge.send("cam off") }
        EventLog.add("pendant camera: ended, \(assembler.pictures) pictures, \(assembler.dropped) dropped, \(assembler.missedChunks) chunks missed")
        phase = last
        picture = nil
        newest = nil
        perSecond = 0
        screenOwner?.updateIdleTimer()
        screenOwner = nil
    }

    /// `cam on` until the board says it is on. In its normal mode it restarts first; right after a session it can also be on
    /// its way back to normal, so this may take two restarts.
    private func turnOn() async throws {
        bridge.watchVideo { [weak self] in self?.receive($0) }
        var seen = -1
        for _ in 0..<3 {
            try await waitForLink(after: seen)
            seen = bridge.links
            for _ in 0..<30 where !bridge.videoReady { try await Task.sleep(for: .milliseconds(100)) }
            assembler = PendantCameraCore.Assembler()
            let reply = try? await bridge.send("cam on", timeout: 8)
            try Task.checkCancellation()
            switch reply.map(PendantCameraCore.answer) {
            case .on: return
            case .noCamera: throw Ended(phase: .noCamera)
            case .oldSoftware: throw Ended(phase: .oldSoftware)
            case .unclear: throw Ended(phase: .stopped)
            case .restarting: break
            case nil:
                // No answer: fine if the link went with it, the board is restarting.
                if bridge.state.isConnected, bridge.links == seen { throw Ended(phase: .stopped) }
            }
            phase = .switching
        }
        throw Ended(phase: .stopped)
    }

    /// Waits for a connection newer than `seen`. The bridge reconnects by itself; this makes it look now, and while it
    /// scans: a scan alone does not find a board that is already the iPhone's mouse again.
    private func waitForLink(after seen: Int) async throws {
        let limit = now + PendantCameraCore.reconnectSeconds
        var turn = 0
        while !bridge.state.isConnected || bridge.links <= seen {
            if turn % 25 == 0, bridge.state == .disconnected || bridge.state == .scanning { bridge.connect() }
            try await Task.sleep(for: .milliseconds(100))
            turn += 1
            if bridge.state == .bluetoothOff || bridge.state == .unauthorized { throw Ended(phase: .bluetooth(bridge.state.label)) }
            if now > limit { throw Ended(phase: .stopped) }
        }
    }

    /// Tells the board every 2 s that somebody is looking, until the link or the pictures stop.
    private func stayOn() async throws {
        let link = bridge.links
        lastPictureAt = now
        var nextKeepAlive = now
        while true {
            keepScreenOn()
            guard bridge.state.isConnected, bridge.links == link, now - lastPictureAt < PendantCameraCore.stalledSeconds else {
                throw Ended(phase: .stopped)
            }
            if now >= nextKeepAlive {
                nextKeepAlive = now + PendantCameraCore.keepAliveSeconds
                Task { _ = try? await bridge.send("cam ka") }
            }
            perSecond = rate.perSecond(at: now)
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    /// Again on every turn: Server mode decides the same setting on every change of the charger.
    private func keepScreenOn() {
        if !UIApplication.shared.isIdleTimerDisabled { UIApplication.shared.isIdleTimerDisabled = true }
    }

    private func receive(_ chunk: Data) {
        guard let whole = assembler.add(chunk) else { return }
        lastPictureAt = now
        newest = whole.jpeg
        guard !decoding else { return }
        decoding = true
        Task {
            // Off the main thread, one at a time; what came in meanwhile is replaced by the newest.
            while let jpeg = newest {
                newest = nil
                let image = await Task.detached(priority: .userInitiated) { UIImage(data: jpeg)?.preparingForDisplay() }.value
                guard phase.running, let image else { continue }
                rate.add(at: now)
                picture = image
                if phase != .live { phase = .live }
            }
            decoding = false
        }
    }

    #if DEBUG
    static let demo = ProcessInfo.processInfo.environment["TF_PENDANT_CAM_DEMO"] == "1"

    /// Drawn pictures through the same chunks and assembler, to see the page without a board.
    private func playDemo() async throws {
        var seq: UInt16 = 0, turn = 0
        while true {
            keepScreenOn()
            let step = turn
            let jpeg = await Task.detached { Self.demoPicture(step) }.value
            try Task.checkCancellation()
            PendantCameraCore.chunks(jpeg, seq: &seq, boardMs: UInt32(turn * 125)).forEach(receive)
            perSecond = rate.perSecond(at: now)
            turn += 1
            try await Task.sleep(for: .milliseconds(125))
        }
    }

    nonisolated private static func demoPicture(_ step: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 640, height: 480)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.6) { context in
            UIColor(TFTheme.surfaceRaised).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let angle = Double(step) / 12
            UIColor(TFTheme.hotpink).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 270 + 200 * cos(angle), y: 190 + 130 * sin(angle), width: 100, height: 100))
            ("Test picture \(step)" as NSString).draw(at: CGPoint(x: 24, y: 24), withAttributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 28, weight: .semibold), .foregroundColor: UIColor.white,
            ])
        }
    }
    #endif
}

/// Settings > Hardware > Pendant camera: what the pendant's camera sees, from Start until Stop, close or leaving the app.
struct PendantCameraView: View {
    let api: LocalAPIServer
    @StateObject private var camera = PendantCamera()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("Pendant camera").font(.headline).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.headline).foregroundStyle(TFTheme.textSoft)
                        .frame(width: 44, height: 44).background(TFTheme.surfaceRaised, in: Circle())
                }
                .accessibilityLabel("Close")
            }
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(TFTheme.surface)
                if let picture = camera.picture {
                    Image(uiImage: picture).resizable().scaledToFit()
                        .accessibilityLabel("Live picture from the pendant's camera")
                } else if camera.phase.running {
                    ProgressView().tint(TFTheme.lavender).accessibilityHidden(true)
                } else {
                    Image(systemName: "camera").font(.system(size: 44)).foregroundStyle(TFTheme.textDim).accessibilityHidden(true)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 4) {
                Text(camera.phase.line).foregroundStyle(camera.phase == .live ? .green : TFTheme.textSoft)
                    .multilineTextAlignment(.center)
                if camera.phase == .live {
                    Text("\(camera.perSecond.formatted(.number.precision(.fractionLength(1)))) pictures a second")
                        .font(.footnote.monospacedDigit()).foregroundStyle(TFTheme.textMuted)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .frame(minHeight: 44)
            Button { if camera.phase.running { camera.stop() } else { camera.start(api) } } label: {
                Text(camera.phase.running ? "Stop" : "Start").font(.headline)
                    .foregroundStyle(camera.phase.running ? .white : .black)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(camera.phase.running ? AnyShapeStyle(TFTheme.surfaceRaised) : AnyShapeStyle(TFTheme.accentGradient),
                                in: Capsule())
            }
            .accessibilityHint(camera.phase.running ? "Turns the pendant's camera off" : "Turns the pendant's camera on")
        }
        .padding()
        .background(TFTheme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onChange(of: camera.phase) { _, phase in
            if !phase.line.isEmpty { AccessibilityNotification.Announcement(phase.line).post() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            camera.stop(.stopped)
        }
        .onDisappear { camera.stop() }
        #if DEBUG
        .onAppear { if PendantCamera.demo { camera.start(api) } }
        #endif
    }
}
#endif
