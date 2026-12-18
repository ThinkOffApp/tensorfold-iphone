#if os(iOS)
import EventKit
import EventKitUI
import Foundation
import MessageUI
import SwiftUI
import UIKit
import UserNotifications

#if canImport(AlarmKit)
import AlarmKit
#endif

#if canImport(AlarmKit)
@available(iOS 26.0, *)
private struct LocalFrontierAlarmMetadata: AlarmMetadata {}
#endif

/// Native iOS executor for `AgentToolsCore.ValidatedAction`.
/// Nothing external runs silently:
/// - `add_event` opens Apple's `EKEventEditViewController` pre-filled for the user to tap Add.
/// - `send_message` opens Apple's `MFMessageComposeViewController` pre-filled for the user to tap Send.
/// - `set_timer`, `set_alarm`, and `run_shortcut` present a confirmation prompt before scheduling or launching.
/// - `save_note` and `search_notes` stay inside the app's own `notes.json`.
@MainActor
final class iOSAgentRunner: ObservableObject {
    /// Today and now, with the zone, for the web search's tool message, so the model says how old the results are
    /// (the chat's system message holds the time the chat started).
    static func searchDay() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEEE yyyy-MM-dd, 'now' HH:mm zzz '(UTC'xxx')'"
        return f.string(from: Date())
    }

    struct ConfirmRequest: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let confirmLabel: String
        let onConfirm: () -> Void
    }

    struct EventDraft: Identifiable {
        let id = UUID()
        let title: String
        let startDate: Date
        let endDate: Date
        let formattedStart: String
    }

    struct MessageDraft: Identifiable {
        let id = UUID()
        let recipients: [String]
        let recipientHint: String
        let body: String
    }

    enum PendingSheet: Identifiable {
        case event(EventDraft)
        case message(MessageDraft)

        var id: UUID {
            switch self {
            case .event(let d): return d.id
            case .message(let d): return d.id
            }
        }
    }

    private enum QueuedRequest {
        case confirm(ConfirmRequest)
        case sheet(PendingSheet)
    }

    @Published var pendingConfirm: ConfirmRequest?
    @Published var pendingSheet: PendingSheet?

    private var queue: [QueuedRequest] = []
    private var isAdvancing = false
    private let notesStore: NotesStore
    var onStatusNote: ((String) -> Void)?

    init(notesStore: NotesStore = .defaultStore()) {
        self.notesStore = notesStore
    }

    private func enqueue(_ req: QueuedRequest) {
        if pendingConfirm == nil && pendingSheet == nil && !isAdvancing {
            present(req)
        } else {
            queue.append(req)
        }
    }

    private func present(_ req: QueuedRequest) {
        switch req {
        case .confirm(let c): pendingConfirm = c
        case .sheet(let s): pendingSheet = s
        }
    }

    func finishCurrent(id: UUID? = nil) {
        if let id {
            let matchesConfirm = pendingConfirm?.id == id
            let matchesSheet = pendingSheet?.id == id
            guard matchesConfirm || matchesSheet else { return }
        }
        pendingConfirm = nil
        pendingSheet = nil
        guard !queue.isEmpty else { return }
        isAdvancing = true
        let next = queue.removeFirst()
        // Wait one runloop tick so SwiftUI finishes dismissing the previous alert/sheet.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isAdvancing = false
            self.present(next)
        }
    }

    func execute(_ call: AgentToolsCore.Call) -> AgentToolsCore.ToolOutcome {
        switch AgentToolsCore.validate(call) {
        case .failure(let err):
            return .refused(err.message)
        case .success(let action):
            return executeValidated(action)
        }
    }

    private func executeValidated(_ action: AgentToolsCore.ValidatedAction) -> AgentToolsCore.ToolOutcome {
        switch action {
        case .saveNote(let text):
            do {
                let res = try notesStore.save(text)
                return AgentToolsCore.ToolOutcome(forModel: res.forModel, shown: "📝 \(res.shown)", needsAnswer: false)
            } catch {
                return .refused("could not save note: \(error.localizedDescription)")
            }

        case .searchNotes(let query):
            let res = notesStore.search(query)
            return AgentToolsCore.ToolOutcome(forModel: res.forModel, shown: "🔎 \(res.shown)", needsAnswer: res.needsAnswer)

        case .setTimer(let seconds, let label):
            enqueue(.confirm(ConfirmRequest(
                title: "Set \(label) timer?",
                message: "LocalFrontier will schedule a \(label) countdown timer on this \(ThisDevice.name).",
                confirmLabel: "Set Timer"
            ) { [weak self] in
                Task { @MainActor in
                    await self?.scheduleTimer(seconds: seconds, label: label)
                }
            }))
            return AgentToolsCore.ToolOutcome(
                forModel: "Asked the user to confirm a \(label) timer.",
                shown: "⏱ Timer \(label): waiting for confirmation",
                needsAnswer: false
            )

        case .setAlarm(let hour, let minute, let label):
            enqueue(.confirm(ConfirmRequest(
                title: "Set alarm for \(label)?",
                message: "LocalFrontier will schedule an alarm for \(label) on this \(ThisDevice.name).",
                confirmLabel: "Set Alarm"
            ) { [weak self] in
                Task { @MainActor in
                    await self?.scheduleAlarm(hour: hour, minute: minute, label: label)
                }
            }))
            return AgentToolsCore.ToolOutcome(
                forModel: "Asked the user to confirm an alarm at \(label).",
                shown: "⏰ Alarm \(label): waiting for confirmation",
                needsAnswer: false
            )

        case .addEvent(let title, let start, let durationMinutes, let formattedStart):
            let end = start.addingTimeInterval(TimeInterval(durationMinutes * 60))
            enqueue(.sheet(.event(EventDraft(title: title, startDate: start, endDate: end, formattedStart: formattedStart))))
            return AgentToolsCore.ToolOutcome(
                forModel: "NOT saved yet: the calendar editor is open with \"\(title)\" at \(formattedStart). The event exists only after the user taps Add there; do not say it was added.",
                shown: "📅 \(title), \(formattedStart): opened Calendar",
                needsAnswer: false
            )

        case .sendMessage(let to, let cleanedNumber, let text):
            guard MFMessageComposeViewController.canSendText() else {
                return .refused("Messages is not available on this device")
            }
            let recipients = cleanedNumber.map { [$0] } ?? []
            enqueue(.sheet(.message(MessageDraft(recipients: recipients, recipientHint: to, body: text))))
            let suffix = cleanedNumber != nil ? "" : ", pick the person there"
            let toLabel = to.isEmpty ? "" : " to \(to)"
            return AgentToolsCore.ToolOutcome(
                forModel: "Opened Messages with the text\(cleanedNumber != nil ? " to \(to)" : "; the user picks \(to)") and taps Send.",
                shown: "💬 Message\(toLabel): opened Messages\(suffix)",
                needsAnswer: false
            )

        case .runShortcut(let name, let input, let url):
            let detail = input.map { "Input: \($0)" } ?? "Opens Apple Shortcuts to run \"\(name)\"."
            enqueue(.confirm(ConfirmRequest(
                title: "Run Shortcut \"\(name)\"?",
                message: detail,
                confirmLabel: "Run Shortcut"
            ) { [weak self] in
                UIApplication.shared.open(url) { ok in
                    Task { @MainActor in
                        if ok {
                            self?.onStatusNote?("⚡️ Opened Shortcut \"\(name)\"")
                        } else {
                            self?.onStatusNote?("⚠️ Could not open Shortcuts app for \"\(name)\"")
                        }
                    }
                }
            }))
            return AgentToolsCore.ToolOutcome(
                forModel: "Asked the user to confirm running Shortcut \"\(name)\".",
                shown: "⚡️ Shortcut \"\(name)\": waiting for confirmation",
                needsAnswer: false
            )

        case .webSearch:
            // Runs over the network, so the chat turn calls `webSearch(_:)` itself and waits for it.
            return .refused("web search runs separately")
        case .marketQuote:
            return .refused("live quotes run separately")
        case .whereAmI, .savePlace, .findPlace, .remindAtPlace:
            return .refused("location tools run separately")
        case .changeSetting:
            // The chat session changes its own and the voice's settings (see ChatSession.changeSetting).
            return .refused("settings change in the chat")
        }
    }

    /// Runs one `market_quote` call: only the symbol leaves the phone.
    func marketQuote(_ call: AgentToolsCore.Call) async -> AgentToolsCore.ToolOutcome {
        guard case .success(.marketQuote(let asked)) = AgentToolsCore.validate(call) else { return .refused("the symbol is empty") }
        do {
            let q = try await MarketQuoteCore.quote(asked)
            return AgentToolsCore.ToolOutcome(forModel: MarketQuoteCore.forModel(q), shown: MarketQuoteCore.shown(q), needsAnswer: true)
        } catch MarketQuoteCore.Failure.offline {
            return AgentToolsCore.ToolOutcome(forModel: "Not done: the phone could not reach the market data (no connection). Tell the user.",
                                              shown: "📈 Quote failed: no connection", needsAnswer: true)
        } catch {
            return AgentToolsCore.ToolOutcome(forModel: "Not done: no live quote for \"\(asked)\". Tell the user, or try web_search.",
                                              shown: "📈 No quote for \"\(asked)\"", needsAnswer: true)
        }
    }

    /// Runs one `web_search` call with the user's key. Only the search words leave the phone.
    func webSearch(_ call: AgentToolsCore.Call) async -> AgentToolsCore.ToolOutcome {
        guard case .success(.webSearch(let query)) = AgentToolsCore.validate(call) else {
            return .refused("the search words are empty")
        }
        guard let key = WebSearchKey.load() else {
            return .refused(WebSearchCore.Failure.noKey.description)
        }
        do {
            let began = Date()
            let answer = try await WebSearchCore.search(query: query, key: key)
            let seconds = Date().timeIntervalSince(began), service = WebSearchService(key: key)
            EventLog.add(String(format: "web search %@ %.2f s", service.name, seconds))
            return AgentToolsCore.ToolOutcome(forModel: WebSearchCore.forModel(query: query, answer: answer, today: Self.searchDay()),
                                              shown: "🌐 " + WebSearchCore.shown(query: query, answer: answer, service: service, seconds: seconds),
                                              needsAnswer: true)
        } catch let failure as WebSearchCore.Failure {
            return AgentToolsCore.ToolOutcome(forModel: "Not done: \(failure.description). Tell the user.",
                                              shown: "🌐 Web search failed: \(failure.description)", needsAnswer: true)
        } catch {
            return AgentToolsCore.ToolOutcome(forModel: "Not done: the web search failed. Tell the user.",
                                              shown: "🌐 Web search failed", needsAnswer: true)
        }
    }

    // MARK: - AlarmKit (iOS 26+) with UNUserNotificationCenter fallback (iOS 17–25)

    private func scheduleTimer(seconds: Int, label: String) async {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            do {
                let state = try await AlarmManager.shared.requestAuthorization()
                guard state == .authorized else {
                    onStatusNote?("⚠️ Alarm permission not granted")
                    return
                }
                let title = LocalizedStringResource(stringLiteral: "Timer (\(label))")
                let alert: AlarmPresentation.Alert
                if #available(iOS 26.1, *) {
                    alert = AlarmPresentation.Alert(title: title)
                } else {
                    alert = AlarmPresentation.Alert(
                        title: title,
                        stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.circle")
                    )
                }
                let attrs = AlarmAttributes<LocalFrontierAlarmMetadata>(
                    presentation: AlarmPresentation(alert: alert),
                    tintColor: .orange
                )
                _ = try await AlarmManager.shared.schedule(
                    id: UUID(),
                    configuration: .timer(duration: TimeInterval(seconds), attributes: attrs)
                )
                onStatusNote?("⏱ Timer \(label) started")
                return
            } catch {
                onStatusNote?("⚠️ Timer failed: \(error.localizedDescription)")
                return
            }
        }
        #endif

        await scheduleNotificationFallback(
            title: "Timer done (\(label))",
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(max(1, seconds)), repeats: false),
            successNote: "⏱ Timer \(label) scheduled (notification)"
        )
    }

    private func scheduleAlarm(hour: Int, minute: Int, label: String) async {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            do {
                let state = try await AlarmManager.shared.requestAuthorization()
                guard state == .authorized else {
                    onStatusNote?("⚠️ Alarm permission not granted")
                    return
                }
                let title = LocalizedStringResource(stringLiteral: "Alarm \(label)")
                let alert: AlarmPresentation.Alert
                if #available(iOS 26.1, *) {
                    alert = AlarmPresentation.Alert(title: title)
                } else {
                    alert = AlarmPresentation.Alert(
                        title: title,
                        stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.circle")
                    )
                }
                let attrs = AlarmAttributes<LocalFrontierAlarmMetadata>(
                    presentation: AlarmPresentation(alert: alert),
                    tintColor: .orange
                )
                let schedule = Alarm.Schedule.relative(.init(time: .init(hour: hour, minute: minute), repeats: .never))
                _ = try await AlarmManager.shared.schedule(
                    id: UUID(),
                    configuration: .alarm(schedule: schedule, attributes: attrs)
                )
                onStatusNote?("⏰ Alarm set for \(label)")
                return
            } catch {
                onStatusNote?("⚠️ Alarm failed: \(error.localizedDescription)")
                return
            }
        }
        #endif

        var comps = DateComponents()
        comps.hour = hour
        comps.minute = minute
        await scheduleNotificationFallback(
            title: "Alarm (\(label))",
            trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false),
            successNote: "⏰ Alarm \(label) scheduled (notification)"
        )
    }

    private func scheduleNotificationFallback(title: String, trigger: UNNotificationTrigger, successNote: String) async {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            guard granted else {
                onStatusNote?("⚠️ Notification permission not granted")
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: trigger)
            try await center.add(req)
            onStatusNote?(successNote)
        } catch {
            onStatusNote?("⚠️ Could not schedule alert: \(error.localizedDescription)")
        }
    }
}

// MARK: - Native EventKitUI & MessageUI Sheets

struct CalendarEventEditorSheet: UIViewControllerRepresentable {
    let draft: iOSAgentRunner.EventDraft
    let onDismiss: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDismiss: onDismiss) }

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let store = EKEventStore()
        let event = EKEvent(eventStore: store)
        event.title = draft.title
        event.startDate = draft.startDate
        event.endDate = draft.endDate
        event.calendar = store.defaultCalendarForNewEvents

        let vc = EKEventEditViewController()
        vc.eventStore = store
        vc.event = event
        vc.editViewDelegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: EKEventEditViewController, context: Context) {}

    final class Coordinator: NSObject, EKEventEditViewDelegate {
        let onDismiss: (Bool) -> Void
        init(onDismiss: @escaping (Bool) -> Void) { self.onDismiss = onDismiss }
        func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
            onDismiss(action == .saved)
        }
    }
}

struct MessageComposerSheet: UIViewControllerRepresentable {
    let draft: iOSAgentRunner.MessageDraft
    let onDismiss: (MessageComposeResult) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDismiss: onDismiss) }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let vc = MFMessageComposeViewController()
        vc.recipients = draft.recipients
        vc.body = draft.body
        vc.messageComposeDelegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let onDismiss: (MessageComposeResult) -> Void
        init(onDismiss: @escaping (MessageComposeResult) -> Void) { self.onDismiss = onDismiss }
        func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            onDismiss(result)
        }
    }
}

/// ViewModifier that observes `iOSAgentRunner` and presents confirmation alerts,
/// Calendar's native event editor, and Messages' native compose sheet.
struct AgentToolSheets: ViewModifier {
    @ObservedObject var runner: iOSAgentRunner

    func body(content: Content) -> some View {
        content
            .alert(
                runner.pendingConfirm?.title ?? "",
                isPresented: Binding(
                    get: { runner.pendingConfirm != nil },
                    set: { if !$0, let id = runner.pendingConfirm?.id { runner.finishCurrent(id: id) } }
                ),
                presenting: runner.pendingConfirm
            ) { req in
                Button(req.confirmLabel) {
                    runner.finishCurrent(id: req.id)
                    req.onConfirm()
                }
                Button("Cancel", role: .cancel) {
                    runner.finishCurrent(id: req.id)
                    runner.onStatusNote?("Cancelled.")
                }
            } message: { req in
                Text(req.message)
            }
            .sheet(item: $runner.pendingSheet) { sheet in
                switch sheet {
                case .event(let draft):
                    CalendarEventEditorSheet(draft: draft) { saved in
                        runner.finishCurrent(id: sheet.id)
                        runner.onStatusNote?(saved ? "📅 Saved \"\(draft.title)\" to Calendar"
                                                   : "📅 Not saved: \"\(draft.title)\" (the editor was closed without Add)")
                    }
                    .ignoresSafeArea()
                    .onDisappear { runner.finishCurrent(id: sheet.id) }
                case .message(let draft):
                    MessageComposerSheet(draft: draft) { result in
                        runner.finishCurrent(id: sheet.id)
                        if result == .sent {
                            runner.onStatusNote?("💬 Message sent")
                        }
                    }
                    .ignoresSafeArea()
                    .onDisappear { runner.finishCurrent(id: sheet.id) }
                }
            }
    }
}
#endif
