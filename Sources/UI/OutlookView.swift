import SwiftUI

/// Settings sheet for the opt-in read-only Microsoft Outlook (Mail & Calendar) connector
/// (PKCE OAuth via Microsoft Graph, Keychain-only tokens).
struct OutlookView: View {
    @ObservedObject var chat: ChatSession
    @Environment(\.dismiss) private var dismiss
    @State private var clientId = OutlookKeychain.clientId
    @State private var working = false
    @State private var problem: String?
    @ObservedObject private var premium = Premium.shared
    @State private var showPremium = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Let the model search and read your Outlook mail and upcoming calendar events on demand. Access is strictly read-only — it can never send, delete or modify email or events.")
                }

                if OutlookKeychain.builtInClientId, premium.bridgesOpen, let line = premium.bridgeLine { Section { Text(line) } }

                if !premium.open(builtIn: OutlookKeychain.builtInClientId) {
                    Section {
                        Text(chat.outlookOn ? "Outlook is part of Premium. Your Outlook account stays connected and works again once Premium is active."
                             : "Outlook is part of Premium.")
                        Button("See Premium") { showPremium = true }
                    }
                }

                Section {
                    if chat.outlookOn {
                        LabeledContent("Status", value: "Connected (read-only)")
                        if let email = chat.outlookEmail, !email.isEmpty {
                            LabeledContent("Account", value: email)
                        }
                        Button("Disconnect Outlook", role: .destructive) {
                            working = true
                            problem = nil
                            Task {
                                await chat.disconnectOutlook()
                                working = false
                            }
                        }
                        .disabled(working)
                        if let personalURL = URL(string: "https://account.live.com/consent/Manage") {
                            Link("Microsoft permissions (personal account)", destination: personalURL)
                        }
                        if let workURL = URL(string: "https://myapps.microsoft.com") {
                            Link("Microsoft permissions (work or school)", destination: workURL)
                        }
                    } else {
                        if !OutlookKeychain.builtInClientId {
                            TextField("Microsoft App (Client) ID", text: $clientId)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        Button {
                            working = true
                            problem = nil
                            Task {
                                let err = await chat.connectOutlook(clientId: clientId)
                                problem = err
                                working = false
                            }
                        } label: {
                            HStack {
                                Text(working ? "Connecting…" : "Connect Outlook (read-only)")
                                if working { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(working || !premium.open(builtIn: OutlookKeychain.builtInClientId) || (!OutlookKeychain.builtInClientId && clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    }

                    if let problem {
                        Text(problem).foregroundStyle(.red)
                    }
                } header: {
                    Text("Microsoft account")
                } footer: {
                    Text("Tokens stay only in this \(ThisDevice.name)'s Keychain. Only your search query, message ID, or date window is sent directly to Microsoft Graph — never your chat history. Needs Phone tools on.")
                }

                if !chat.agentToolsEnabled {
                    Section {
                        Text("Phone tools are off, so the model cannot access Outlook. Switch them on in Settings.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(TFTheme.bg)
            .navigationTitle("Outlook (read-only)")
            .sheet(isPresented: $showPremium) { PremiumView(premium: premium) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
