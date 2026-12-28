import SwiftUI

/// Settings for web search: the user's own Brave or Tavily key, or both with a choice between them, and the built-in
/// search where it is offered (BuiltInSearchStore). Only the search words leave the phone; the chat itself never does.
struct WebSearchView: View {
    @ObservedObject var chat: ChatSession
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var problem: String?
    @State private var saved: [WebSearchService] = WebSearchService.allCases.filter { WebSearchKey.load($0) != nil }
    @State private var service = WebSearchKey.service
    @ObservedObject private var premium = Premium.shared
    @State private var showPremium = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("With web search on, the model can look up news, prices and other facts it may not know. "
                         + (BuiltInSearchStore.offered ? "Use the built-in search, or your own key from Brave or Tavily."
                            : "It uses your own key from Brave or Tavily."))
                    if Premium.bridgesFree { Text("The built-in search, which needs no key, comes with the App Store version.") }
                }
                if BuiltInSearchStore.offered { builtIn }
                Section {
                    Link(destination: WebSearchService.brave.signupURL) {
                        Label("Brave: about 1,000 free searches a month, needs a card", systemImage: "arrow.up.right.square")
                    }
                    Link(destination: WebSearchService.tavily.signupURL) {
                        Label("Tavily: 1,000 free searches a month, no card", systemImage: "arrow.up.right.square")
                    }
                }
                Section {
                    SecureField("Paste a Brave or Tavily key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Save key") { done(chat.setWebSearchKey(key)) }
                        .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if saved.count > 1 {
                        Picker("Search with", selection: Binding(get: { service ?? .brave },
                                                                 set: { WebSearchKey.choose($0); refresh() })) {
                            ForEach(saved, id: \.self) { Text($0.name).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    } else if let service {
                        LabeledContent("Searching with", value: service.name)
                    }
                    ForEach(saved, id: \.self) { one in
                        Button("Remove \(one.name) key", role: .destructive) { done(chat.removeWebSearchKey(one)) }
                    }
                    if let problem {
                        Text(problem).foregroundStyle(.red)
                    }
                } header: {
                    Text("Your search key")
                } footer: {
                    Text("Keys stay in this \(ThisDevice.name)'s keychain. A search sends only the search words to the service "
                         + "you picked, never your chat, name or anything about this phone. Web search needs Phone tools on.")
                }
                if !chat.agentToolsEnabled {
                    Section {
                        Text("Phone tools are off, so the model cannot search. Switch them on in the ⋯ menu.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(TFTheme.bg)
            .sheet(isPresented: $showPremium) { PremiumView(premium: premium) }
            .navigationTitle("Web search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    /// Off until the user turns it on here, under the line that says where the words go.
    private var builtIn: some View {
        Section {
            Toggle("Built-in web search", isOn: Binding(get: { BuiltInSearchStore.switchedOn }, set: { changed(chat.setBuiltInSearch($0)) }))
                .tint(TFTheme.hotpink)
                .disabled(!premium.bridgesOpen && !BuiltInSearchStore.switchedOn)
            if premium.bridgesOpen {
                Text(BuiltInSearch.countLine(plan: premium.isPremium ? .premium : .day, dayStarted: BridgeDayStore.state() == .running,
                                             count: BuiltInSearchStore.count, paidUntil: Premium.paidUntil))
            }
            if let line = premium.bridgeLine { Text(line) }
            if !premium.isPremium { Button("See Premium") { showPremium = true } }
        } header: {
            Text("Without a key")
        } footer: {
            Text("The search words go through our server to Brave, with the App Store's proof of this app or your subscription. "
                 + "We keep neither the words nor the results. Prices come from Yahoo Finance, which gets only the name you ask about. "
                 + "Only for the chat on this \(ThisDevice.name): not for Connect or rooms. "
                 + (service == nil ? "" : "Your own key is used first."))
        }
    }

    private func refresh() {
        saved = WebSearchService.allCases.filter { WebSearchKey.load($0) != nil }
        service = WebSearchKey.service
    }

    private func done(_ ok: Bool) {
        if ok { key = "" }
        changed(ok)
    }

    private func changed(_ ok: Bool) {
        problem = ok ? nil : "Could not change this now. Try again when the model is not answering."
        refresh()
    }
}
