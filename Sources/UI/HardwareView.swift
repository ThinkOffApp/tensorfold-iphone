#if os(iOS)
import SwiftUI

/// Settings > Hardware: the things around the phone it can work with today. A device gets its row here when it works,
/// never before (22 Dec 2026).
struct HardwareView: View {
    @ObservedObject var chat: ChatSession
    @ObservedObject var api: LocalAPIServer
    @ObservedObject private var pendant = PendantHIDBridge.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isSceneCaptured) private var screenShared
    @State private var showPendant = false
    @State private var showRemote = false
    @State private var showConnect = false
    @State private var showCamera = false

    static let projectorPrompt = "Make a full-screen page for a projector: slow glowing shapes that drift and change colour on a pure black background. No text and no buttons."

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Your \(ThisDevice.name) is the brain. These give it hands, a big screen and other devices to talk to.")
                        .foregroundStyle(.secondary)
                }
                Section {
                    RemoteSetupRows { showRemote = true }
                } footer: {
                    Text(RemoteSetupRows.footer)
                }
                #if VOICE_REMOTE
                if RemoteSwitcher.file() != nil {
                    Section("Flashlight, Wi-Fi and brightness by voice") { RemoteShortcutRows() }
                }
                #endif
                Section {
                    row("Pendant camera", "camera", pendant.state.isConnected ? "Live view" : "Not connected",
                        good: pendant.state.isConnected) { showCamera = true }
                } footer: {
                    Text("What the pendant's camera sees, live over Bluetooth. The pictures are only shown: nothing is saved or sent.")
                }
                Section {
                    LabeledContent {
                        Text(screenShared ? "Screen is shared" : "Not connected").foregroundStyle(screenShared ? .green : .secondary)
                    } label: {
                        Label("Projector or TV", systemImage: "videoprojector")
                    }
                    Text("1. Open Control Center and choose Screen Mirroring, or plug in a USB-C to HDMI adapter (some models send no video over the cable).\n2. Let the model draw a page.\n3. Tap the full screen button on the page.")
                        .font(.callout)
                    Button("Draw glowing shapes") {
                        if chat.send(Self.projectorPrompt, canvas: true) { dismiss() }
                    }
                    .disabled(chat.phase != .ready)
                } footer: {
                    Text("The projector shows what this \(ThisDevice.name) shows. Black stays dark, so shapes on black look best on a wall.")
                }
                Section {
                    row("Computers and other phones", "laptopcomputer.and.iphone", api.enabled ? "On" : "Off", good: api.enabled) { showConnect = true }
                } footer: {
                    Text("Connect lets your own devices on the same Wi-Fi ask the model on this \(ThisDevice.name).")
                }
                Section {
                    row("More for testing", "wrench.and.screwdriver", "", good: false) { showPendant = true }
                } footer: {
                    Text("Single commands for the pendant, to try out one part.")
                }
            }
            .navigationTitle("Hardware")
            .tint(TFTheme.lavender)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $showPendant) { PendantHIDView() }
            .fullScreenCover(isPresented: $showRemote) { RemoteSetupView() }
            .onAppear { if RemoteSetupGuide.wasInterrupted() || RemoteSetupView.pretended { showRemote = true } }
            .sheet(isPresented: $showConnect) { LocalAPIView(api: api) }
            .fullScreenCover(isPresented: $showCamera) { PendantCameraView(api: api) }
        }
    }

    private func row(_ title: String, _ icon: String, _ state: String, good: Bool, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack {
                Label { Text(title).foregroundStyle(Color.primary) } icon: { Image(systemName: icon).foregroundStyle(TFTheme.lavender) }
                Spacer()
                Text(state).foregroundStyle(good ? .green : .secondary)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
    }
}
#endif
