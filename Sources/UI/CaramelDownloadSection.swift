import SwiftUI

/// Hidden until the pack has a published, pinned source. Existing cable-installed voices still work.
struct CaramelDownloadSection: View {
    @ObservedObject var downloads = CaramelDownloadCenter.shared
    @State private var cellular = false

    var body: some View {
        if downloads.configured {
            VStack(alignment: .leading, spacing: 10) {
                Text("Caramel 2 voice").font(.body.weight(.semibold)).foregroundStyle(.white)
                Text("Natural on-device speech by Cloudy. English, two voices. Download once, then use offline.")
                    .font(.footnote).foregroundStyle(TFTheme.textSoft)
                if let manifest = downloads.manifest {
                    Text(ByteCountFormatter.string(fromByteCount: manifest.totalBytes, countStyle: .file))
                        .font(.caption).foregroundStyle(TFTheme.textMuted)
                }
                if let snapshot = downloads.snapshot {
                    switch snapshot.phase {
                    case .installed:
                        Label("Downloaded. Choose a Caramel voice above.", systemImage: "checkmark.circle")
                            .font(.footnote).foregroundStyle(TFTheme.textSoft)
                    case .downloading, .checking:
                        ProgressView(value: snapshot.fraction).tint(TFTheme.hotpink)
                        Text(snapshot.phase == .checking ? "Checking voice files…" : "Downloading voice…")
                            .font(.footnote).foregroundStyle(TFTheme.textSoft)
                        if snapshot.phase == .downloading { Button("Pause") { downloads.pause() } }
                    default:
                        Toggle("Use mobile data", isOn: $cellular).font(.footnote)
                        Button(snapshot.phase == .paused ? "Resume voice download" : "Download Caramel voice") {
                            downloads.start(allowCellular: cellular)
                        }.tint(TFTheme.hotpink)
                        if case .failed(let reason) = snapshot.phase {
                            Text(reason).font(.footnote).foregroundStyle(TFTheme.textSoft)
                        }
                    }
                    if snapshot.phase != .installed && snapshot.phase != .idle {
                        Button("Cancel voice download", role: .destructive) { downloads.cancel() }
                    }
                }
                if let problem = downloads.problem { Text(problem).font(.footnote).foregroundStyle(TFTheme.textSoft) }
            }.padding(.vertical, 12)
        }
    }
}
