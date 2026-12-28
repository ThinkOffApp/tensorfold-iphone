import SwiftUI

extension WhatsNewNotes {
    /// The notes bundled with the app (Resources/whats-new.json), if any.
    static var bundled: WhatsNewNotes? {
        guard let url = Bundle.main.url(forResource: "whats-new", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        var has = Set<String>()
        #if VOICE_REMOTE
        has.insert("remote")
        #endif
        #if SENSORS_ENABLED
        has.insert("rooms")
        #endif
        return decode(data, has: has)
    }
}

/// The release notes, on the first three opens of a new version (WhatsNewGate).
struct WhatsNewSheet: View {
    let notes: WhatsNewNotes
    let onDontShowAgain: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(notes.items.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.headline).foregroundStyle(TFTheme.lavender)
                            Text(item.text).font(.subheadline).foregroundStyle(TFTheme.textSoft)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Button("Don't show again") {
                        onDontShowAgain()
                        dismiss()
                    }
                    .font(.footnote)
                    .foregroundStyle(TFTheme.textMuted)
                    .padding(.top, 6)
                }
                .padding(20)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(TFTheme.bg)
            .navigationTitle(notes.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }
}
