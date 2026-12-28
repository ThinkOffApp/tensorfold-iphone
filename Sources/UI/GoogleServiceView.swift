import SwiftUI

/// Settings sheet for one of the read-only Google services (Gmail, Google Calendar, Google Drive). They share one
/// Google connection (PKCE OAuth, Keychain-only token): Connect asks Google only for this service's scope, on the
/// account already connected. Google cannot take back one scope alone, so Disconnect ends all three, and says so.
struct GoogleServiceView: View {
    @ObservedObject var chat: ChatSession
    let service: GoogleService
    @Environment(\.dismiss) private var dismiss
    @State private var clientId = GmailKeychain.clientId
    @State private var working = false
    @State private var problem: String?
    @ObservedObject private var premium = Premium.shared
    @State private var showPremium = false

    private var on: Bool { chat.googleOn(service) }
    /// The other services connected on the same Google account (Disconnect ends them too).
    private var others: [GoogleService] { GoogleService.allCases.filter { $0 != service && chat.googleOn($0) } }
    /// Every service not connected yet, this one included: one sign-in can ask Google for all of them.
    private var missing: [GoogleService] { GoogleService.allCases.filter { !chat.googleOn($0) } }

    private func connect(_ services: [GoogleService]) {
        working = true
        problem = nil
        Task {
            problem = await chat.connectGoogle(services, clientId: clientId)
            working = false
        }
    }

    private var intro: String {
        switch service {
        case .gmail:
            return "Let the model search and read your Gmail inbox on demand. Access is strictly read-only: it can never send, delete or modify email."
        case .calendar:
            return "Let the model look up your Google Calendar events when you ask. Access is strictly read-only: it can never add, change or delete events."
        case .drive:
            return "Let the model find your Google Drive files and read Google Docs, Google Sheets and text files when you ask. "
                + "Access is strictly read-only: it can never change, share or delete files."
        }
    }

    private var sent: String {
        switch service {
        case .gmail: return "Only your search query or message ID is sent directly to Google's Gmail API"
        case .calendar: return "Only the dates, your search words or an event ID are sent directly to Google's Calendar API"
        case .drive: return "Only your search words or a file ID are sent directly to Google's Drive API"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(intro)
                }

                if GmailKeychain.builtInClientId, premium.bridgesOpen, let line = premium.bridgeLine { Section { Text(line) } }

                if !premium.open(builtIn: GmailKeychain.builtInClientId) {
                    Section {
                        Text(on ? "\(service.title) is part of Premium. It stays connected and works again once Premium is active."
                             : "\(service.title) is part of Premium.")
                        Button("See Premium") { showPremium = true }
                    }
                }

                Section {
                    if on {
                        LabeledContent("Status", value: "Connected (read-only)")
                        if let email = chat.googleEmail, !email.isEmpty {
                            LabeledContent("Account", value: email)
                        }
                        Button(others.isEmpty ? "Disconnect \(service.title)" : "Disconnect Google", role: .destructive) {
                            working = true
                            problem = nil
                            Task {
                                await chat.disconnectGoogle()
                                working = false
                            }
                        }
                        .disabled(working)
                        if !others.isEmpty {
                            Text("Google cannot take back one permission alone, so this disconnects LocalFrontier from Google: "
                                 + "Gmail, Google Calendar and Google Drive all disconnect.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        if let email = chat.googleEmail, !email.isEmpty, GoogleService.allCases.contains(where: chat.googleOn) {
                            LabeledContent("Google account", value: email)
                        }
                        // Release builds carry the app's client ID (Info.plist GMAIL_OAUTH_CLIENT_ID): no field for it.
                        // A build without one (a developer's own) asks for it here.
                        if !GmailKeychain.builtInClientId {
                            TextField("Google iOS OAuth Client ID", text: $clientId)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        let blocked = working || !premium.open(builtIn: GmailKeychain.builtInClientId) || clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        if missing.count > 1 {
                            Button {
                                connect(missing)
                            } label: {
                                HStack {
                                    Text(working ? "Connecting…" : "Connect \(GoogleScopes.names(missing)) (read-only)")
                                    if working { Spacer(); ProgressView() }
                                }
                            }
                            .disabled(blocked)
                            Text("One Google sign-in for all of them. Google's page lets you untick any you don't want.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Button(missing.count > 1 ? "Connect only \(service.title)" : working ? "Connecting…" : "Connect \(service.title) (read-only)") {
                            connect([service])
                        }
                        .disabled(blocked)
                    }

                    if let problem {
                        Text(problem).foregroundStyle(.red)
                    }
                } header: {
                    Text("\(service.title) account")
                } footer: {
                    Text("Tokens stay only in this \(ThisDevice.name)'s Keychain. \(sent), never your chat history. Needs Phone tools on.")
                }

                if !chat.agentToolsEnabled {
                    Section {
                        Text("Phone tools are off, so the model cannot use \(service.title). Switch them on in Settings.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(TFTheme.bg)
            .navigationTitle("\(service.title) (read-only)")
            .sheet(isPresented: $showPremium) { PremiumView(premium: premium) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
