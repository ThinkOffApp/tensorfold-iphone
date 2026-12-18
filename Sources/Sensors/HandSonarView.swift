// Hidden in TestFlight builds: compiled only when the SENSORS_ENABLED build setting is YES (see project.yml).
#if os(iOS) && SENSORS_ENABLED
import SwiftUI

/// Hand sonar demo: a fuchsia shape that follows a hand in front of the phone, with the live numbers behind it.
struct HandSonarView: View {
    @ObservedObject var sonar: HandSonarModel
    private static let fuchsia = Color(red: 0xd9 / 255, green: 0x46 / 255, blue: 0xef / 255)

    var body: some View {
        Form {
            Section {
                Toggle("Run hand sonar", isOn: Binding(get: { sonar.running }, set: { on in
                    if on { Task { await sonar.start() } } else { sonar.stop() }
                }))
                field.frame(height: 300).listRowInsets(EdgeInsets())
                Text(sonar.status).font(.caption)
            }
            Section("Live") {
                row("Microphones", sonar.microphones)
                row("Range", sonar.estimate.present ? cm(sonar.estimate.rangeCm) : "no hand")
                row("Per channel", sonar.estimate.channelRangeCm.isEmpty ? "-" : sonar.estimate.channelRangeCm.map(cm).joined(separator: " / "))
                row("Left/right", sonar.estimate.lateralCm.map { String(format: "%+.1f cm, %+.1f dB", $0, sonar.estimate.levelBalanceDB ?? 0) } ?? "-")
                row("Shape x, y", String(format: "%+.2f, %.2f", sonar.estimate.x, sonar.estimate.y))
                row("Echo strength", String(format: "%.1f dB (needs %.1f)", sonar.estimate.strengthDB, 20 * log10(sonar.sensitivity)))
                row("Direct path", sonar.estimate.directPathDB.isEmpty ? "-" : sonar.estimate.directPathDB.map { String(format: "%.0f dB", $0) }.joined(separator: " / "))
                row("Audio gaps", "\(sonar.estimate.audioGaps)")
            }
            Section("Tuning") {
                VStack(alignment: .leading) {
                    Text("Chirp level \(Int(sonar.level * 100))%").font(.caption)
                    Slider(value: $sonar.level, in: 0.05...1)
                }
                VStack(alignment: .leading) {
                    Text(String(format: "Detection threshold %.1f x noise (lower finds weaker echoes, and more false ones)", sonar.sensitivity)).font(.caption)
                    Slider(value: $sonar.sensitivity, in: 3...15, step: 0.5)
                }
                Picker("Left/right from", selection: $sonar.lateralFrom) {
                    Text("Echo delay").tag(HandSonarConfig.Lateral.delay)
                    Text("Echo level").tag(HandSonarConfig.Lateral.level)
                }
                Toggle("Swap left and right", isOn: $sonar.flip)
                Toggle("Send hand position to Canvas pages", isOn: $sonar.sendToCanvas)
                Button("Recalibrate (keep hands away for 3 s)") { sonar.recalibrate() }.disabled(!sonar.running)
            }
            Section("Microphone gate") {
                if sonar.route.lines.isEmpty { Text("Shown after the first start.").font(.caption) }
                ForEach(Array(sonar.route.lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
            Section {
                Text("Experimental. The speaker plays short 18-21.5 kHz chirps (some people and most pets can hear them) and the microphones listen for their echo off your hand. Hold the phone still, or lay it on a table, screen up. Move one flat hand 10-60 cm in front of the screen: nearer moves the shape down, farther up. Left/right needs two separate microphone signals; with one the shape moves only up and down. Nothing is recorded or kept. Canvas pages get window events named localfrontier-hand with detail x, y, range and present.")
                    .font(.caption)
            }
        }
        .navigationTitle("Hand sonar")
    }

    private var field: some View {
        GeometryReader { geo in
            let e = sonar.estimate
            let w = geo.size.width, h = geo.size.height
            let size: CGFloat = e.present ? 70 : 44
            ZStack {
                Color.black
                Path { p in p.move(to: CGPoint(x: w / 2, y: 0)); p.addLine(to: CGPoint(x: w / 2, y: h)) }
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
                VStack {
                    Text("far (60 cm)").frame(maxWidth: .infinity, alignment: .leading)
                    Spacer()
                    Text("near (8 cm)").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption2).foregroundStyle(.white.opacity(0.4)).padding(8)
                Circle()
                    .fill(Self.fuchsia.opacity(e.present ? 1 : 0.25))
                    .shadow(color: Self.fuchsia.opacity(e.present ? 0.8 : 0), radius: 18)
                    .frame(width: size, height: size)
                    .position(x: w / 2 + CGFloat(e.x) * (w / 2 - size / 2 - 8),
                              y: size / 2 + 8 + CGFloat(1 - e.y) * (h - size - 16))
                    .animation(.linear(duration: 0.06), value: e.x)
                    .animation(.linear(duration: 0.06), value: e.y)
                    .animation(.easeOut(duration: 0.2), value: e.present)
                if let banner = banner(e) {
                    Text(banner)
                        .font(.callout.weight(.semibold)).foregroundStyle(.white)
                        .padding(10).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    private func banner(_ e: HandSonarEstimate) -> String? {
        guard sonar.running else { return "Off" }
        switch e.phase {
        case .warmingUp: return "Starting the speaker..."
        case .calibrating(let done): return "Hold still, keep hands away\ncalibrating \(Int(done * 100))%"
        case .tracking: return e.chirpHeard ? nil : "Chirp not heard: volume up?"
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack { Text(name); Spacer(); Text(value).monospacedDigit().foregroundStyle(.secondary) }.font(.callout)
    }

    private func cm(_ value: Double?) -> String { value.map { String(format: "%.1f cm", $0) } ?? "-" }
}
#endif
