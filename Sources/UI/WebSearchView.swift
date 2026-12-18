import SwiftUI

/// Settings for web search: the user's own Brave or Tavily key, or both with a choice between them. Only the search
/// words leave the phone; the chat itself never does.
struct WebSearchView: View {
    @ObservedObject var chat: ChatSession
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var problem: String?
    @State private var saved: [WebSearchService] = WebSearchService.allCases.filter { WebSearchKey.load($0) != nil }
    @State private var service = WebSearchKey.service

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("With web search on, the model can look up news, prices and other facts it may not know. "
                         + "It uses your own key from Brave or Tavily.")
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
            .navigationTitle("Web search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func refresh() {
        saved = WebSearchService.allCases.filter { WebSearchKey.load($0) != nil }
        service = WebSearchKey.service
    }

    private func done(_ ok: Bool) {
        if ok { key = "" }
        problem = ok ? nil : "Could not change the key now. Try again when the model is not answering."
        refresh()
    }
}
