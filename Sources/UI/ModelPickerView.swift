import SwiftUI

/// The model selector: one card per model, smallest first, with what it is good for, its size and whether it is on
/// this phone. Opened from the model's name at the top and from an empty chat.
struct ModelPickerView: View {
    @ObservedObject var chat: ChatSession
    @ObservedObject var downloads: ModelDownloadCenter
    /// Called after the sheet's choice: the model is selected, or opens its download page when it is not here yet.
    let choose: (ModelFamily) -> Void
    /// Opens the page where models can be deleted.
    let manage: () -> Void
    @State private var storage = ""
    @Environment(\.dismiss) private var dismiss

    private var busy: Bool { chat.phase == .loading || chat.phase == .generating }

    var body: some View {
        NavigationStack {
            ZStack {
                TFTheme.bg.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("They all run on this \(ThisDevice.name), with no internet after the download. Larger models know more; "
                             + "smaller ones take far less space and memory, but get more facts wrong.")
                            .font(.footnote)
                            .foregroundStyle(TFTheme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                        if busy {
                            Text("Wait for the current answer or load to finish before switching.")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(TFTheme.hotpink)
                        }
                        Text(storage)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(TFTheme.lavender)
                        ForEach(ModelFamily.offered) { card($0) }
                        if !chat.availableModels.isEmpty {
                            Button("Delete a model") { dismiss(); manage() }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(TFTheme.lavender)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .disabled(busy)
                        }
                    }
                    .padding(16)
                }
            }
            .onAppear { storage = downloads.storageSummary() }
            .navigationTitle("Choose a model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.tint(TFTheme.hotpink)
                }
            }
        }
        .presentationDetents([.fraction(0.8), .large])
        .preferredColorScheme(.dark)
    }

    private func card(_ family: ModelFamily) -> some View {
        let current = family == chat.selectedModel
        let here = chat.availableModels.contains(family)
        return Button {
            dismiss()
            choose(family)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(family.displayName)
                        .font(.headline)
                        .foregroundStyle(.white)
                    Spacer(minLength: 8)
                    Text(here ? (current ? "In use" : "On this \(ThisDevice.name)") : downloads.pickerNote(family).capitalizedFirst)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(here ? (current ? .white : .green) : TFTheme.lavender)
                }
                if !family.goodFor.isEmpty {
                    Text(family.goodFor)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.leading)
                }
                Text([downloads.manifest(family).map { String(format: "%.1f GB", Double($0.totalBytes) / 1e9) }, family.specSubtitle]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(TFTheme.textMuted)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background {
                let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                if current { shape.fill(TFTheme.userBubbleGradient).opacity(0.5) } else { shape.fill(TFTheme.surface) }
            }
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(current ? TFTheme.hotpink.opacity(0.7) : TFTheme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityIdentifier("model-\(family.rawValue)")
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
