import SwiftUI

/// Settings > Local API: off by default. Shows the address and key other devices on the same Wi-Fi use.
struct LocalAPIView: View {
    @ObservedObject var api: LocalAPIServer
    @Environment(\.dismiss) private var dismiss
    @State private var showKey = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Connect", isOn: Binding(get: { api.enabled }, set: { api.setEnabled($0) }))
                } footer: {
                    Text("Lets other devices on your Wi-Fi ask the model on this \(ThisDevice.name), with the OpenAI chat API. "
                         + "Off by default. Works only while LocalFrontier is open, answers only callers on your local "
                         + "network who send the key, and never uses mobile data. Questions sent this way are not saved "
                         + "in your chats, and the phone tools (calendar, timers, notes) are not available to them."
                         + (api.chat?.callerToolsBlocked == true
                            ? "\n\nAn app that sends its own tools with a question, as many chat and agent apps always do, gets an error while Phone tools is on. Turn Phone tools off in Settings for such an app." : ""))
                }
                if api.enabled {
                    Section {
                        Toggle("Server mode", isOn: Binding(get: { api.serverMode }, set: { api.setServerMode($0) }))
                        if api.serverMode {
                            Label(api.charging ? "Charging: the screen stays awake and the API keeps answering."
                                               : "Plug in the charger to keep the screen awake.",
                                  systemImage: api.charging ? "bolt.fill" : "bolt.slash")
                        }
                    } footer: {
                        Text("For a phone left on a charger as a model server for your own devices. iOS only lets the API "
                             + "answer while LocalFrontier is open, so keep the app open; the screen stays on while charging. "
                             + "If the \(ThisDevice.name) gets too hot, the API answers “busy” until it cools down.")
                    }
                    Section("Connect") {
                        if let problem = api.problem {
                            Label(problem, systemImage: "exclamationmark.triangle")
                        } else {
                            Label(api.listening ? "Listening" : "Starting...", systemImage: api.listening ? "dot.radiowaves.left.and.right" : "hourglass")
                        }
                        if let address = api.address {
                            copyRow("Base URL", address)
                        } else {
                            Text("Join a Wi-Fi network to get an address.")
                        }
                        Toggle("Allow Tailscale", isOn: Binding(get: { api.allowTailscale }, set: { api.setAllowTailscale($0) }))
                        if api.allowTailscale {
                            if let address = api.tailscaleAddress {
                                copyRow("On Tailscale", address)
                            } else {
                                Text("Turn Tailscale on to answer your devices away from home.")
                            }
                        }
                        HStack {
                            Text("Key")
                            Spacer()
                            Text(showKey ? api.key : String(repeating: "•", count: 12))
                                .font(.footnote.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Button(showKey ? "Hide key" : "Show key") { showKey.toggle() }
                        Button("Copy key") { UIPasteboard.general.string = api.key }
                        Button("New key", role: .destructive) { api.newKey() }
                        copyRow("Model", api.modelID)
                    }
                    Section {
                        Text(example)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Button("Copy example") { UIPasteboard.general.string = example }
                    } header: {
                        Text("Try it from a computer on the same Wi-Fi")
                    } footer: {
                        Text("One question at a time; while the model answers one, up to 8 others wait in line (or get “busy” if full). "
                             + "\(api.served) answered since the app opened" + (api.lastCaller.map { ", last from \($0)" } ?? "")
                             + (api.lastTokensPerSecond > 0 ? String(format: ", last at %.1f tokens/s.", api.lastTokensPerSecond) : "."))
                    }
                }
            }
            .navigationTitle("Connect")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var example: String {
        let base = api.address ?? "http://IPHONE-ADDRESS:\(LocalAPIServer.port)/v1"
        return "curl \(base)/chat/completions \\\n"
            + "  -H \"Authorization: Bearer $KEY\" \\\n"
            + "  -H \"Content-Type: application/json\" \\\n"
            + "  -d '{\"model\":\"\(api.modelID)\",\"messages\":[{\"role\":\"user\",\"content\":\"Hello\"}]}'"
    }

    private func copyRow(_ title: String, _ value: String) -> some View {
        Button {
            UIPasteboard.general.string = value
        } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                Text(value).font(.footnote.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Image(systemName: "doc.on.doc").foregroundStyle(.secondary)
            }
        }
    }
}
