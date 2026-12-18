import SwiftUI

/// Settings, "Model list": the address of a model list by someone else. Its model is offered beside the app's own;
/// nothing is downloaded until the user says so on the model's page.
struct ModelListView: View {
    @ObservedObject var chat: ChatSession
    @ObservedObject var downloads: ModelDownloadCenter
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ListedModel.address ?? ""
    @State private var saved = ListedModel.address
    @State private var checking = false
    @State private var problem: String?

    private var clean: String { typed.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://", text: $typed)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(use)
                        .accessibilityIdentifier("model-list-address")
                    Button(action: use) {
                        HStack {
                            Text(checking ? "Checking the list" : "Use this list")
                            if checking { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(checking || clean.isEmpty || clean == saved)
                    if saved != nil {
                        Button("Remove this list", role: .destructive) {
                            downloads.removeList()
                            saved = nil
                            typed = ""
                            problem = nil
                        }
                        .disabled(checking)
                    }
                    if let problem { Text(problem).foregroundStyle(.red) }
                } header: {
                    Text("Model list address")
                } footer: {
                    Text("Paste the address of a model list to get one more model beside the app's own. "
                         + "Whoever runs the list chooses the model, so use one you trust. "
                         + "Files come from huggingface.co, and each one is checked against the list.")
                }
                if let manifest = downloads.manifest(.qwen4Listed) {
                    Section {
                        NavigationLink {
                            ModelDownloadView(family: .qwen4Listed, chat: chat, downloads: downloads)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(manifest.name)
                                Text(chat.availableModels.contains(.qwen4Listed) ? "On this \(ThisDevice.name)"
                                     : "From huggingface.co/\(manifest.repo)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text(saved == nil ? "Kept on this \(ThisDevice.name)" : "Model in this list")
                    }
                    if let words = manifest.instructions, !words.isEmpty {
                        Section {
                            Text(words).font(.footnote).textSelection(.enabled)
                        } header: {
                            Text("What the list tells this model")
                        } footer: {
                            Text("These words start every chat with this model. Other models do not get them.")
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(TFTheme.bg)
            .navigationTitle("Model list")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .tint(TFTheme.hotpink)
        .preferredColorScheme(.dark)
    }

    private func use() {
        guard !checking, !clean.isEmpty, clean != saved else { return }
        checking = true
        problem = nil
        Task { @MainActor in
            do {
                try await downloads.addList(clean)
                saved = ListedModel.address
                typed = saved ?? ""
            } catch {
                problem = error.localizedDescription
            }
            checking = false
        }
    }
}
