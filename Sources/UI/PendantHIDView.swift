#if os(iOS)
import SwiftUI

struct PendantHIDView: View {
    @ObservedObject private var bridge = PendantHIDBridge.shared
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var feedback: String?
    #if VOICE_REMOTE
    @ObservedObject private var remote = VoiceRemote.shared
    private static let phrases: [(about: String, say: String)] = [
        ("Apps", "“Open Notes”, “app switcher”, “go home”"),
        ("Pages", "“Scroll down”, “scroll to the top”, “swipe left”, “go back”"),
        ("Pointer", "“Move right”, “click”, “double click”, “long press”"),
        ("Text", "“Type hello”, “press enter”, “next field”, “delete that”, “clear the text”"),
        ("Browser", "“Search for pizza”, “go to thinkoff.io”, “new tab”, “close tab”, “reload”"),
        ("iPhone", "“Open notifications”, “open Control Center”"),
        ("Sound", "“Volume up”, “volume down”, “mute”, “pause”, “next song”"),
        ("Light and Wi-Fi", "“Turn on the flashlight”, “brightness up”, “turn off Wi-Fi”"),
        ("Answers", "“What time is it”, “what’s the date”, “battery level”"),
        ("Finish", "“Stop listening”"),
    ]
    #endif

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Control this iPhone completely offline through your LocalFrontier XIAO ESP32-S3 pendant over Bluetooth HID. Nothing leaves this phone.")
                    Text("First pair “LocalFrontier” in iOS Settings -> Bluetooth and turn on Settings -> Accessibility -> Touch -> AssistiveTouch.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Pendant Connection") {
                    LabeledContent("Status", value: bridge.state.label)
                    if !bridge.lastStatus.isEmpty {
                        LabeledContent("Telemetry", value: bridge.lastStatus)
                            .font(.caption)
                    }
                    if let err = bridge.lastError {
                        Text(err).font(.caption).foregroundStyle(.red)
                    }
                    if bridge.state.isConnected {
                        Button("Disconnect Pendant", role: .destructive) {
                            bridge.disconnect()
                            feedback = "Disconnected."
                        }
                    } else {
                        Button(bridge.state == .scanning ? "Scanning…" : "Connect Pendant") {
                            feedback = nil
                            bridge.connect()
                        }
                        .disabled(bridge.state == .scanning)
                    }
                }

                #if VOICE_REMOTE
                if bridge.state.isConnected || remote.on {
                    Section("Voice Remote") {
                        Toggle("Listen in other apps", isOn: Binding(get: { remote.on }, set: { on in
                            if on { Task { await remote.start() } } else { remote.stop("switched off") }
                        }))
                        VStack(alignment: .leading, spacing: 6) {
                            Text("What you can say").font(.footnote.bold())
                            ForEach(Self.phrases, id: \.about) { row in
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(row.about).font(.caption).foregroundStyle(.secondary)
                                    Text(row.say).font(.footnote)
                                }
                            }
                        }
                        Text("Tabs and “reload” work in a browser that you opened by voice. “Delete that” and “clear the text” work right after “type” and delete only what was typed by voice. The volume and music need the board’s newest software.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text("The chat’s microphone button does the same after the first command. The microphone stays on in other apps until you say “stop listening”, or after 10 minutes without a command. Speech becomes text on this iPhone. Only commands are carried out; everything else is dropped.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text("AssistiveTouch has to be on for “go home” and “scroll”: iPhone Settings, Accessibility, Touch, AssistiveTouch.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        RemoteTapSwitch()
                        if let note = remote.note { Text(note).font(.footnote) }
                    }
                }
                #endif

                if bridge.state.isConnected {
                    Section("Live HID Tests") {
                        Button("Test Cursor Square") { runTest { await bridge.testWiggle() } }
                        Button("Click at Cursor") { runSingle("click", label: "Clicked") }
                        Button("Pointer to Top-Left (Home)") { runSingle("home", label: "Moved to top-left") }
                        Button("Release All Inputs (Reset)") { runSingle("reset", label: "Reset sent") }
                    }
                    .disabled(busy)
                }

                if let feedback {
                    Section {
                        Text(feedback).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("More for testing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private func runTest(_ work: @escaping () async -> String) {
        busy = true
        feedback = nil
        Task {
            defer { busy = false }
            feedback = await work()
        }
    }

    private func runSingle(_ cmd: String, label: String) {
        runTest {
            do {
                let reply = try await bridge.send(cmd)
                return reply.ok ? "\(label) (ok)." : "Error: \(reply.detail)"
            } catch {
                return (error as? PendantHIDCore.ValidationError)?.message ?? error.localizedDescription
            }
        }
    }
}
#endif
