import SwiftUI

struct SlackView: View {
    @ObservedObject var chat: ChatSession
    @ObservedObject private var premium = Premium.shared
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    @State private var working = false
    @State private var showPremium = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Search messages and read matching text in a private chat. Try “Find the launch date in #design.” Slack receives the search query. The model runs on this phone.")
                    Text("Ask it to post, e.g. “Tell #team I'm offline on the flight.” The message shows on a card first and goes to Slack, as you, only when you tap Send. It can never edit or delete messages.")
                    Text("Slack controls access to private channels and direct messages. Answers may remain in your chat history.")
                    if let line = premium.bridgeLine { Text(line) }
                    if !premium.bridgesOpen {
                        Button("See Premium") { showPremium = true }
                    }
                }
                Section {
                    if chat.slackOn {
                        LabeledContent("Status", value: "Connected")
                        Button("Disconnect Slack", role:.destructive) { change(false) }
                    } else if SlackVault.client.isEmpty {
                        Text("Slack is awaiting workspace setup in this build.")
                    } else {
                        Button("Connect Slack") { change(true) }.disabled(!premium.bridgesOpen)
                    }
                    if working { ProgressView() }
                    if let problem { Text(problem).foregroundStyle(.secondary) }
                } footer: {
                    Text("Needs Phone tools on. Connecting or disconnecting updates the model’s tools and starts a fresh chat.")
                }
                .disabled(working)
            }
            .navigationTitle("Slack")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.disabled(working) }
            .interactiveDismissDisabled(working)
            .sheet(isPresented:$showPremium) { PremiumView(premium:premium) }
        }
    }

    private func change(_ on: Bool) {
        working = true
        problem = nil
        Task {
            defer { working = false; chat.updateSlack() }
            do {
                if on {
                    try await SlackConnection.shared.connect()
                } else if try await !SlackConnection.shared.disconnect() {
                    problem = "Disconnected locally. Slack did not confirm revocation. Remove the connection in Slack as well."
                }
            } catch {
                problem = (error as? SlackCore.Refused).map { SlackCore.refusalMessage($0.reason) }
                    ?? ((error as? SlackCore.Failure) ?? .offline).rawValue
            }
        }
    }
}
