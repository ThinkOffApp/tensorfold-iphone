import SwiftUI

/// Licences and credits: the engine's licence and notices as shipped in the bundle, and each model's licence line
/// and attribution from its manifest.
struct AcknowledgementsView: View {
    @ObservedObject var downloads: ModelDownloadCenter
    @Environment(\.dismiss) private var dismiss

    private static let engineTexts: [(title: String, resource: String, ext: String)] = [
        ("Licence (Apache License 2.0)", "TensorFold-LICENSE", "txt"),
        ("Notice", "TensorFold-NOTICE", "txt"),
        ("Third party notices", "TensorFold-THIRD_PARTY_NOTICES", "md"),
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                TFTheme.bg.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 14) {
                        TFCard(title: "TensorFold engine") {
                            Text("The engine that runs the models on this iPhone is TensorFold, used under the Apache License 2.0.")
                                .font(.footnote)
                                .foregroundStyle(TFTheme.textSoft)
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(Self.engineTexts, id: \.resource) { item in
                                NavigationLink {
                                    BundledTextView(title: item.title, resource: item.resource, ext: item.ext)
                                } label: {
                                    HStack {
                                        Text(item.title)
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.white)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(TFTheme.textDim)
                                    }
                                    .padding(.vertical, 6)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        ForEach(downloads.manifests, id: \.family) { manifest in
                            ModelCreditsCard(manifest: manifest)
                        }
                        Text("The models are downloaded from huggingface.co, from the makers' own pages. They are not part of the app.")
                            .font(.caption)
                            .foregroundStyle(TFTheme.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Acknowledgements")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.tint(TFTheme.hotpink)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// A text file from the app bundle, shown as it is. Split into paragraphs so a long file scrolls smoothly.
struct BundledTextView: View {
    let title: String
    let resource: String
    let ext: String

    private var paragraphs: [String] {
        guard let url = Bundle.main.url(forResource: resource, withExtension: ext),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return ["This text is missing from the app."]
        }
        return text.components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        let blocks = paragraphs
        ZStack {
            TFTheme.bg.ignoresSafeArea()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(blocks.indices, id: \.self) { index in
                        Text(blocks[index])
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(TFTheme.textSoft)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }
}
