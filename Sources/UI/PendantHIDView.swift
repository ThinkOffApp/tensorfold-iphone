#if os(iOS)
import SwiftUI

struct PendantHIDView: View {
    @ObservedObject var chat: ChatSession
    @ObservedObject private var bridge = PendantHIDBridge.shared
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var feedback: String?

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
            .navigationTitle("Pendant Remote")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onChange(of: bridge.state.isConnected) { _, _ in
                chat.updatePendant()
            }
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
