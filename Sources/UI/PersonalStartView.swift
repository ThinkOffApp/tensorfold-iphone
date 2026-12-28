import SwiftUI
import UIKit

/// Where the personal answers live: the typed answers and choices in UserDefaults, the selfie as a small JPEG in the
/// app's own Application Support folder, kept out of device backups. Nothing is sent anywhere; the selfie is only
/// shown back to the user as their picture in the chat and is never given to the model.
enum PersonalStore {
    static let shownKey = "tf.personal.shown"
    private static let nameKey = "tf.personal.name"
    private static let workKey = "tf.personal.work"
    private static let helpKey = "tf.personal.help"
    private static let styleKey = "tf.personal.style"
    private static let languageKey = "tf.personal.language"
    private static let agentKey = "tf.personal.agent"
    /// Posted after the sheet saved, so other screens (the chat's selfie) can catch up.
    static let changed = Notification.Name("tf.personal.changed")

    /// The saved answers, cleaned: help values from older versions (Ideas, Work, Fun) are dropped here.
    static var answers: PersonalStart {
        get {
            let d = UserDefaults.standard
            return PersonalStart(name: d.string(forKey: nameKey) ?? "", work: d.string(forKey: workKey) ?? "",
                                 help: d.stringArray(forKey: helpKey) ?? [], style: d.string(forKey: styleKey) ?? "",
                                 language: d.string(forKey: languageKey) ?? "", agent: d.string(forKey: agentKey) ?? "").cleaned
        }
        set {
            let kept = newValue.cleaned
            let d = UserDefaults.standard
            d.set(kept.name, forKey: nameKey)
            d.set(kept.work, forKey: workKey)
            d.set(kept.help, forKey: helpKey)
            d.set(kept.style, forKey: styleKey)
            d.set(kept.language, forKey: languageKey)
            d.set(kept.agent, forKey: agentKey)
        }
    }

    /// The line for the model's system message, or nil when nothing was answered.
    static var systemLine: String? { answers.systemLine }

    /// One line of what was answered, for the download screen, or nil when nothing was answered.
    static var summary: String? { answers.summary }

    private static var avatarURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("personal/avatar.jpg")
    }

    static func loadAvatar() -> UIImage? {
        UIImage(contentsOfFile: avatarURL.path)
    }

    /// Keeps the selfie as a 256-point square JPEG; nil deletes it.
    static func saveAvatar(_ image: UIImage?) {
        var url = avatarURL
        guard let image else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let side: CGFloat = 256
        let scale = side / min(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let square = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        guard let data = square.jpegData(compressionQuality: 0.85) else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        } catch {
            EventLog.add("avatar save failed: \(error.localizedDescription)")
        }
    }
}

/// The user's selfie in a circle, or nothing when there is none.
struct PersonalAvatar: View {
    let image: UIImage
    var size: CGFloat = 26

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().stroke(TFTheme.hotpink.opacity(0.5), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// The personal sheet: says up front that everything stays on the phone, then asks five optional questions (a name,
/// what the user works on, what to help with, how answers should be and in which language, a selfie). Every step can
/// be skipped, and Skip in the corner ends it at any point, keeping the answers given so far. Shown once by itself;
/// Settings > About you and the download screen open it again.
struct PersonalStartSheet: View {
    let onDone: () -> Void

    @State private var step = 0
    @State private var name = PersonalStore.answers.name
    @State private var work = PersonalStore.answers.work
    @State private var help = Set(PersonalStore.answers.help)
    @State private var style = PersonalStore.answers.style
    @State private var language = PersonalStore.answers.language
    @State private var agent = PersonalStore.answers.agent
    /// What was stored when the sheet opened: shown on the first page instead of the welcome.
    private let storedAtOpen = PersonalStore.answers.stored
    @State private var selfie = PersonalStore.loadAvatar()
    @State private var selfieChanged = false
    @State private var showCamera = false
    @FocusState private var focused: Field?

    private enum Field { case name, agent, work, language }

    private let lastStep = 5

    var body: some View {
        NavigationStack {
            ZStack {
                TFTheme.bg.ignoresSafeArea()
                VStack(spacing: 22) {
                    stepContent
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Spacer(minLength: 0)
                    if step > 0 {
                        HStack(spacing: 6) {
                            ForEach(1...lastStep, id: \.self) { i in
                                Capsule()
                                    .fill(i <= step ? TFTheme.hotpink : TFTheme.surfaceRaised)
                                    .frame(width: i == step ? 18 : 7, height: 7)
                            }
                        }
                    }
                    Button(action: next) {
                        Text(nextLabel)
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(TFTheme.userBubbleGradient, in: Capsule())
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 20)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(step == 0 && !storedAtOpen.isEmpty ? "Done" : "Skip") { finish() }
                        .tint(TFTheme.lavender)
                }
                if step > 0 {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { withAnimation { step -= 1 } } label: { Image(systemName: "chevron.left") }
                            .tint(TFTheme.lavender)
                            .accessibilityLabel("Back")
                    }
                }
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraCaptureSheet(front: true) { img in
                    showCamera = false
                    if let img {
                        selfie = img
                        selfieChanged = true
                    }
                }
                .ignoresSafeArea()
            }
        }
        .preferredColorScheme(.dark)
        // Swiped down: what was typed so far is kept, as with Skip.
        .onDisappear(perform: save)
    }

    private var nextLabel: String {
        switch step {
        case 0: return storedAtOpen.isEmpty ? "Start" : "Change"
        case 1: return PersonalStart.cleanName(name).isEmpty && PersonalStart.cleanAgent(agent).isEmpty ? "Skip this" : "Next"
        case 2: return PersonalStart.cleanWork(work).isEmpty ? "Skip this" : "Next"
        case 3: return help.isEmpty ? "Skip this" : "Next"
        case 4: return style.isEmpty && PersonalStart.cleanLanguage(language).isEmpty ? "Skip this" : "Next"
        default: return selfie == nil ? "Skip this and finish" : "Done"
        }
    }

    @ViewBuilder private var stepContent: some View {
        switch step {
        case 0 where !storedAtOpen.isEmpty:
            // Opened again: what is stored comes first; Change goes through the questions with these filled in.
            VStack(alignment: .leading, spacing: 14) {
                question("What I know about you", note: "Stored only on this \(ThisDevice.name). Only the model here uses it.")
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(storedAtOpen, id: \.label) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.label)
                                .font(.caption)
                                .foregroundStyle(TFTheme.textMuted)
                            Text(row.value)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.white)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
            }
        case 0:
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "lock.iphone")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(TFTheme.hotpink)
                    .padding(.top, 20)
                Text("Hi! Everything stays here.")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                Text("Your chats, photos and files never leave this \(ThisDevice.name). No account, no cloud.")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(TFTheme.lavender)
                Text("A few quick questions so answers fit your work. Every one is optional.")
                    .font(.subheadline)
                    .foregroundStyle(TFTheme.textSoft)
            }
        case 1:
            VStack(alignment: .leading, spacing: 14) {
                question("What should I call you?", note: "Only the model on this phone uses it.")
                typed("Your name", text: $name, field: .name, limit: PersonalStart.nameLimit)
                    .textContentType(.givenName)
                Text("And what do you call me?")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.top, 8)
                typed("The assistant's name, e.g. Ada", text: $agent, field: .agent, limit: PersonalStart.agentLimit)
                    .textInputAutocapitalization(.words)
            }
        case 2:
            VStack(alignment: .leading, spacing: 14) {
                question("What do you work on?", note: "One line. Answers then use your stack and your terms.")
                typed("e.g. iOS apps in Swift, some robotics", text: $work, field: .work, limit: PersonalStart.workLimit)
                    .textInputAutocapitalization(.never)
            }
        case 3:
            VStack(alignment: .leading, spacing: 14) {
                question("What would you like help with?", note: "Pick any.")
                FlowRow(spacing: 8) {
                    ForEach(PersonalStart.helpChoices, id: \.self) { choice in
                        chip(choice, on: help.contains(choice)) {
                            if help.contains(choice) { help.remove(choice) } else { help.insert(choice) }
                        }
                    }
                }
            }
        case 4:
            VStack(alignment: .leading, spacing: 14) {
                question("How should answers be?", note: "Pick one, or none.")
                FlowRow(spacing: 8) {
                    ForEach(PersonalStart.styleChoices, id: \.self) { choice in
                        // One choice: picking one clears the others; picking it again clears it.
                        chip(choice, on: style == choice) { style = style == choice ? "" : choice }
                    }
                }
                Text("Answer in")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.top, 8)
                typed("Blank: the language you write in", text: $language, field: .language,
                      limit: PersonalStart.languageLimit)
                    .textInputAutocapitalization(.words)
            }
        default:
            VStack(alignment: .leading, spacing: 14) {
                question("Add a selfie?",
                         note: "Shown only to you, as your picture in the chat. It stays in the app on this \(ThisDevice.name) and is not given to the model.")
                HStack(spacing: 16) {
                    if let selfie {
                        PersonalAvatar(image: selfie, size: 76)
                    } else {
                        Circle().fill(TFTheme.surface)
                            .frame(width: 76, height: 76)
                            .overlay(Image(systemName: "person.crop.circle").font(.system(size: 34)).foregroundStyle(TFTheme.textDim))
                            .overlay(Circle().stroke(TFTheme.border, lineWidth: 1))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Button { showCamera = true } label: {
                            Label(selfie == nil ? "Take a selfie" : "Take another", systemImage: "camera")
                                .font(.subheadline.weight(.semibold))
                        }
                        .tint(TFTheme.lavender)
                        if selfie != nil {
                            Button(role: .destructive) {
                                selfie = nil
                                selfieChanged = true
                            } label: {
                                Label("Remove", systemImage: "trash").font(.subheadline)
                            }
                        }
                    }
                }
            }
        }
    }

    /// A text field for one answer: wraps instead of scrolling sideways, Return goes on, at most `limit` characters.
    private func typed(_ prompt: String, text: Binding<String>, field: Field, limit: Int) -> some View {
        TextField("", text: text, prompt: Text(prompt).foregroundStyle(TFTheme.textMuted), axis: .vertical)
            .lineLimit(1...4)
            .font(.title3)
            .foregroundStyle(.white)
            .tint(TFTheme.hotpink)
            .autocorrectionDisabled()
            .submitLabel(step == 4 ? .done : .next)
            .focused($focused, equals: field)
            .onChange(of: text.wrappedValue) { _, value in
                // Return in a wrapping field types a new line: take it as "go on" instead. Pasted lines become one.
                if value.contains("\n") {
                    let typedReturn = value.hasSuffix("\n")
                    text.wrappedValue = value.replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespaces)
                    if typedReturn { next() }
                } else if value.count > limit {
                    text.wrappedValue = String(value.prefix(limit))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(focused == field ? TFTheme.hotpink.opacity(0.55) : TFTheme.border, lineWidth: 1))
    }

    /// A choice chip, filled when picked.
    private func chip(_ choice: String, on: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            Text(choice)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(on ? .white : TFTheme.textSoft)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background {
                    if on { Capsule().fill(TFTheme.userBubbleGradient) } else { Capsule().fill(TFTheme.surface) }
                }
                .overlay(Capsule().stroke(on ? Color.white.opacity(0.2) : TFTheme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func question(_ title: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
            Text(note)
                .font(.footnote)
                .foregroundStyle(TFTheme.textMuted)
        }
        .padding(.top, 20)
    }

    private func next() {
        if step >= lastStep { return finish() }
        withAnimation { step += 1 }
        focused = step == 1 ? .name : step == 2 ? .work : nil
    }

    /// Keeps what was answered and closes.
    private func finish() {
        save()
        UserDefaults.standard.set(true, forKey: PersonalStore.shownKey)
        onDone()
    }

    /// Keeps what was answered (a cleared field clears it), when something changed.
    private func save() {
        let now = PersonalStart(name: name, work: work, help: Array(help), style: style, language: language, agent: agent).cleaned
        guard now != PersonalStore.answers || selfieChanged else { return }
        PersonalStore.answers = now
        if selfieChanged { PersonalStore.saveAvatar(selfie) }
        selfieChanged = false
        NotificationCenter.default.post(name: PersonalStore.changed, object: nil)
    }
}
