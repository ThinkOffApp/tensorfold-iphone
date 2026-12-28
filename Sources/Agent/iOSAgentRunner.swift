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
/// - `add_event` saves directly to the default calendar via `requestWriteOnlyAccessToEvents` (falling back to Apple's `EKEventEditViewController` if access is denied).
/// - `send_message` opens Apple's `MFMessageComposeViewController` pre-filled for the user to tap Send.
///   Where the user asked for an email, it opens a draft in the mail app instead.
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
        /// What the voice asks in a hands-free conversation; nil: the title. No word that itself means yes.
        var spoken: String? = nil
        /// "Call Matti" with two Mattis: one button each instead of the confirm button.
        var callChoices: [CallCore.Entry] = []
        /// "…and tell her I'm late": what to do in the call.
        var callWords: String? = nil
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
    /// One of Apple's own sheets (Messages, the calendar editor) is on screen: the voice waits for it to close.
    var showingSheet: Bool { pendingSheet != nil }
    /// Told a card's question when it comes up, for the voice to ask it.
    var onAsk: ((String) -> Void)?

    /// The user said yes to the card on screen.
    func confirmCurrent() {
        guard let req = pendingConfirm else { return }
        finishCurrent(id: req.id)
        req.onConfirm()
    }

    /// A phone call starts: the microphone is the call's now.
    var onCallStart: (() -> Void)?
    /// "Call Margit and tell her…": the words are written first, then `placeCall` is called with them.
    var onCallWords: ((CallCore.Entry, String) -> Void)?

    /// Asks which person, or whether this one is meant.
    func askCall(_ choices: [CallCore.Entry], words: String? = nil) {
        guard let first = choices.first else { return }
        enqueue(.confirm(ConfirmRequest(
            title: choices.count == 1 ? "Call \(first.label)?" : "Who should I call?",
            message: choices.count == 1 ? first.number : choices.map { "\($0.label): \($0.number)" }.joined(separator: "\n"),
            confirmLabel: "Call", spoken: CallCore.spoken(choices), callChoices: choices, callWords: words
        ) { [weak self] in
            if choices.count == 1 { self?.startCall(first, words: words) }
        }))
    }

    /// The person picked on the card, by tap or by voice.
    func callCurrent(_ e: CallCore.Entry) {
        guard let req = pendingConfirm else { return }
        if CallCore.url(e.number) != nil { onCallStart?() }
        finishCurrent(id: req.id)
        startCall(e, words: req.callWords)
    }

    func startCall(_ e: CallCore.Entry, words: String?) {
        if let words, CallWords.mayTalk(e.number), let write = onCallWords { write(e, words) } else { placeCall(e) }
    }

    /// Hands the number to iOS, which shows its own Call button; an app cannot skip that. `say`: what Qwen can say then.
    func placeCall(_ e: CallCore.Entry, say: String = "") {
        guard let url = CallCore.url(e.number) else {
            onStatusNote?("⚠️ iPhone lets no app call this kind of number. Dial it in the Phone app.")
            return
        }
        onCallStart?()
        EventLog.add("call: handed to iOS")
        onStatusNote?("📞 \(e.label): tap Call")
        if !CallWords.mayTalk(e.number) { CallTalk.shared.close() }
        else if !CallTalk.shared.open(e.name, words: say) { onStatusNote?("⚠️ Another call is on: Qwen can't speak in a second one.") }
        UIApplication.shared.open(url, options: [:]) { [weak self] ok in
            EventLog.add("call: iOS \(ok ? "took it" : "did not take it")")
            #if targetEnvironment(simulator)
            let ok = ok || ProcessInfo.processInfo.environment["TF_SIM_CALL"] == "1"
            #endif
            if !ok { CallTalk.shared.closeIfNoCall(); self?.onStatusNote?("⚠️ No call was made.") }
        }
    }

    /// True while iOS asks for the contacts: its question takes the front, and a spoken conversation waits for it.
    var onSystemQuestion: ((Bool) -> Void)?

    func contactsAccess() async -> PhoneBook.Access {
        guard PhoneBook.access == .notAsked else { return PhoneBook.access }
        onSystemQuestion?(true)
        let access = await PhoneBook.ask()
        for _ in 0..<30 where UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .milliseconds(100)) }
        onSystemQuestion?(false)
        return access
    }

    /// The model asked for a call. Always a card: a mail or web page it read must never phone anyone.
    func proposeCall(_ call: AgentToolsCore.Call, userText: String) -> AgentToolsCore.ToolOutcome {
        guard PhoneBook.canCall else { return .refused("this device cannot make phone calls") }
        let who = call.arg("name")
        guard let ask = CallCore.asked("call " + who) else { return .refused("give the name of one person in the user's contacts") }
        if let number = ask.number {
            guard CallCore.userSaid(number, userText) else { return .refused("only a number the user gave can be called; use the person's name") }
            askCall([CallCore.Entry(id: "", name: number, number: number)])
        } else {
            Task { @MainActor in
                let access = await self.contactsAccess()
                let found = access == .open || access == .some ? CallCore.find(ask, in: await PhoneBook.entries()) : .nobody
                EventLog.add("call: the model asked, \(found.count) found")
                switch found {
                case .call(let e): self.askCall([e])
                case .ask(let l): self.askCall(l)
                case .nobody: self.onStatusNote?("📞 " + PhoneBook.nobody(who, access))
                }
            }
        }
        return AgentToolsCore.ToolOutcome(
            forModel: "NOT called yet: the app looks in the contacts and asks the user first. Do not say that the call was made.",
            shown: "📞 Looking for \(who) in your contacts", needsAnswer: false)
    }

    /// The user said no to the card on screen, or asked for something else instead.
    func cancelCurrent() {
        guard let req = pendingConfirm else { return }
        finishCurrent(id: req.id)
        onStatusNote?("Cancelled.")
    }
    /// Told when the last such sheet or question has closed (the voice then listens again).
    var onAllClosed: (() -> Void)?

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
        case .confirm(let c):
            pendingConfirm = c
            onAsk?(c.spoken ?? c.title)
        case .sheet(let s):
            pendingSheet = s
            openSheet = s.id
        }
    }

    /// The message or event on screen, until it is known how it ended.
    private var openSheet: UUID?

    /// Apple's sheet was closed: with its buttons, or by a swipe, which tells Apple's delegate nothing.
    func sheetClosed(_ id: UUID, note: String) {
        guard openSheet == id else { return }
        openSheet = nil
        // A swipe has already emptied `pendingSheet`: the next request and the voice wait for this all the same.
        if pendingSheet?.id == id || pendingSheet == nil && pendingConfirm == nil { finishCurrent() }
        onStatusNote?(note)
    }

    func finishCurrent(id: UUID? = nil) {
        if let id {
            let matchesConfirm = pendingConfirm?.id == id
            let matchesSheet = pendingSheet?.id == id
            guard matchesConfirm || matchesSheet else { return }
        }
        pendingConfirm = nil
        pendingSheet = nil
        guard !queue.isEmpty else { onAllClosed?(); return }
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

    /// The user asked for an email: a draft in the mail app; the user picks the person and taps Send.
    func email(_ call: AgentToolsCore.Call) -> AgentToolsCore.ToolOutcome {
        let to = call.arg("to"), text = call.arg("text")
        guard !text.isEmpty else { return .refused("the email is empty") }
        guard let url = MessageCore.mailURL(to: to, text: text) else { return .refused("the email could not be written") }
        UIApplication.shared.open(url, options: [:]) { [weak self] ok in
            EventLog.add("email: iOS \(ok ? "opened the mail app" : "found no mail app")")
            if !ok { self?.onStatusNote?("⚠️ No mail app was found. No email was written.") }
        }
        let known = MessageCore.isAddress(to)
        return AgentToolsCore.ToolOutcome(
            forModel: "Opened a mail draft with the text\(known ? " to \(to); the user" : "; the user picks \(to.isEmpty ? "the person" : to) and") taps Send.",
            shown: "✉️ Email\(to.isEmpty ? "" : " to \(to)"): opened your mail app\(known ? "" : ", pick the person there")",
            needsAnswer: false
        )
    }

    /// Confirmation-gated executor for `phone_control`: untrusted web/mail/Slack text can never
    /// silently move the cursor, tap, or type. Shows an Allow / Cancel card first.
    func pendantControl(_ call: AgentToolsCore.Call) -> AgentToolsCore.ToolOutcome {
        switch PendantHIDCore.wireCommand(for: call) {
        case .failure(let err):
            return .refused(err.message)
        case .success(let cmd):
            enqueue(.confirm(ConfirmRequest(
                title: "Allow pendant action?",
                message: "\(cmd.summary)\n\nCommand: \(cmd.wire)",
                confirmLabel: "Allow",
                spoken: "\(cmd.summary). Shall I?"
            ) { [weak self] in
                Task { @MainActor in
                    let res = await PendantHIDBridge.shared.run(call)
                    self?.onStatusNote?(res.shown)
                }
            }))
            return AgentToolsCore.ToolOutcome(
                forModel: "Asked the user to confirm pendant action: \(cmd.summary).",
                shown: "🖱 \(cmd.summary): waiting for Allow",
                needsAnswer: false
            )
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
            let draft = EventDraft(title: title, startDate: start, endDate: end, formattedStart: formattedStart)
            // Save directly into defaultCalendarForNewEvents (falling back to Apple's editor if access is denied).
            Task { @MainActor [weak self] in await self?.saveEvent(draft) }
            return AgentToolsCore.ToolOutcome(
                forModel: "Adding \"\(title)\" (\(formattedStart)) to Calendar.",
                shown: "📅 \(title), \(formattedStart): adding to Calendar…",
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
        case .gmailSearch, .gmailRead:
            return .refused("gmail runs separately")
        case .calendarEvents, .calendarRead, .driveSearch, .driveRead:
            return .refused("Google Calendar and Drive run separately")
        case .outlookSearch, .outlookRead, .outlookCalendar:
            return .refused("outlook runs separately")
        case .marketQuote:
            return .refused("live quotes run separately")
        case .whereAmI, .savePlace, .findPlace, .remindAtPlace:
            return .refused("location tools run separately")
        case .changeSetting:
            // The chat session changes its own and the voice's settings (see ChatSession.changeSetting).
            return .refused("settings change in the chat")
        }
    }

    /// Saves the event at once, without a card, with add-only calendar access (iOS asks once). Without it Apple's editor opens instead.
    private func saveEvent(_ draft: EventDraft) async {
        let store = EKEventStore()
        do {
            guard try await store.requestWriteOnlyAccessToEvents(), let calendar = store.defaultCalendarForNewEvents else {
                EventLog.add("calendar: adding not allowed, editor opened")
                enqueue(.sheet(.event(draft)))
                onStatusNote?("📅 \(draft.title), \(draft.formattedStart): opened Calendar, tap Add")
                return
            }
            let event = EKEvent(eventStore: store)
            event.title = draft.title
            event.startDate = draft.startDate
            event.endDate = draft.endDate
            event.calendar = calendar
            try store.save(event, span: .thisEvent)
            EventLog.add("calendar: event saved")
            onStatusNote?("📅 \(draft.title), \(draft.formattedStart): added to Calendar")
        } catch {
            EventLog.add("calendar: save failed, editor opened")
            enqueue(.sheet(.event(draft)))
            onStatusNote?("📅 \(draft.title), \(draft.formattedStart): opened Calendar, tap Add")
        }
    }

    /// `slack_send`: shows the message on a card. Nothing goes to Slack until the user taps Send there.
    func slackSend(_ call: AgentToolsCore.Call) -> AgentToolsCore.ToolOutcome {
        guard let channel = SlackCore.channel(call.arg("channel")) else { return .refused(SlackCore.Failure.channel.rawValue) }
        guard let text = SlackCore.sendText(call.arg("text")) else { return .refused(SlackCore.Failure.message.rawValue) }
        enqueue(.confirm(ConfirmRequest(
            title: "Send to \(channel) in Slack?",
            message: text,
            confirmLabel: "Send",
            spoken: "The message to \(channel) is ready: \(text) Shall I?"
        ) { [weak self] in
            Task { @MainActor in
                switch await SlackOutbox.shared.deliver(channel: channel, text: text) {
                case .sent: self?.onStatusNote?("💬 Sent to \(channel) in Slack")
                case .queued: self?.onStatusNote?("💬 No connection: the message to \(channel) will be sent when online")
                case .uncertain: self?.onStatusNote?("⚠️ Slack did not answer: the message to \(channel) may or may not have arrived. Check Slack before sending it again.")
                case .failed(let why): self?.onStatusNote?("⚠️ Not sent to Slack: " + why)
                }
            }
        }))
        return AgentToolsCore.ToolOutcome(
            forModel: "NOT sent yet: the message to \(channel) is on a card; it goes to Slack only if the user taps Send. Do not say it was sent.",
            shown: "💬 Slack message to \(channel): say \"send\" or tap Send",
            needsAnswer: false
        )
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
        } catch MarketQuoteCore.Failure.noAnswer {
            return AgentToolsCore.ToolOutcome(forModel: "Not done: the market data service did not answer. Tell the user to try again in a moment.",
                                              shown: "📈 Quote failed: the market data service did not answer", needsAnswer: true)
        } catch {
            return AgentToolsCore.ToolOutcome(forModel: "Not done: no live quote for \"\(asked)\". Tell the user, or try web_search.",
                                              shown: "📈 No quote for \"\(asked)\"", needsAnswer: true)
        }
    }

    /// Runs one `web_search` call with the user's key. Only the search words leave the phone. Without a key the private chat
    /// (`privateChat`, never a room or another phone) may use the built-in search.
    func webSearch(_ call: AgentToolsCore.Call, privateChat: Bool = false) async -> AgentToolsCore.ToolOutcome {
        guard case .success(.webSearch(let query)) = AgentToolsCore.validate(call) else {
            return .refused("the search words are empty")
        }
        if BuiltInSearchStore.source(privateChat: privateChat) == .builtIn { return await builtInSearch(query) }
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

    /// One search through our server to Brave: the words and the App Store's proof leave the phone. The first one that finds
    /// its way starts the free day; one that fails costs nothing.
    private func builtInSearch(_ query: String) async -> AgentToolsCore.ToolOutcome {
        let plan: BuiltInSearch.Plan = Premium.cachedActive ? .premium : .day
        let failure: BuiltInSearch.Failure
        do {
            guard Premium.bridgesOpen else { throw BuiltInSearch.Failure.ended }
            if let spent = BuiltInSearch.spent(BuiltInSearchStore.count, plan: plan, paidUntil: Premium.paidUntil) { throw spent }
            guard let proof = await Premium.searchProof(plan) else { throw BuiltInSearch.Failure.proof }
            let began = Date()
            let (answer, count) = try await BuiltInSearch.search(query: query, plan: plan, proof: proof, base: BuiltInSearchStore.base)
            let seconds = Date().timeIntervalSince(began)
            if plan == .day { Premium.shared.bridgeConnected() }
            if let count { BuiltInSearchStore.count = count }
            EventLog.add(String(format: "web search built in %.2f s", seconds) + (count.map { ", \($0.used) of \($0.limit) used" } ?? ""))
            return AgentToolsCore.ToolOutcome(forModel: WebSearchCore.forModel(query: query, answer: answer, today: Self.searchDay()),
                                              shown: "🌐 " + BuiltInSearch.shown(query: query, answer: answer, count: count, seconds: seconds),
                                              needsAnswer: true)
        } catch {
            failure = error as? BuiltInSearch.Failure ?? .noAnswer
        }
        EventLog.add("web search built in: no answer, \(failure)")
        // Both are remembered, so the next search does not send the words for the same no.
        if case .usedUp(let count) = failure, let known = count ?? (plan == .day ? .init(plan: .day, used: BuiltInSearch.dayLimit, limit: BuiltInSearch.dayLimit) : nil) {
            BuiltInSearchStore.count = known
        }
        if failure == .ended, plan == .day { Premium.shared.dayUsed() }
        if plan == .premium, failure == .ended || failure == .proof { await Premium.shared.refresh() }
        if BuiltInSearch.asksForPremium(failure, plan: plan) { Premium.shared.ask() }
        return BuiltInSearch.outcome(failure, plan: plan)
    }

    /// Runs one `gmail_search` call (read-only). Only the search query leaves the phone.
    func gmailSearch(_ call: AgentToolsCore.Call) async -> AgentToolsCore.ToolOutcome {
        guard case .success(.gmailSearch(let query)) = AgentToolsCore.validate(call) else {
            return .refused("invalid Gmail search query")
        }
        guard Premium.openOrAsk(builtIn: GmailKeychain.builtInClientId) else { return .refused("Gmail is part of Premium. It works again once Premium is active") }
        do {
            let token = try await GmailAuthSession.validAccessToken()
            let (results, missed) = try await GmailCore.searchMessages(accessToken: token, query: query)
            EventLog.add("gmail search: \(results.count) results, \(missed) not read")
            return AgentToolsCore.ToolOutcome(
                forModel: GmailCore.formatSearchForModel(query: query, results: results, missed: missed),
                shown: GmailCore.searchShown(query: query, count: results.count, missed: missed),
                needsAnswer: true
            )
        } catch let failure as GmailCore.Failure {
            return AgentToolsCore.ToolOutcome(
                forModel: "Not done: \(failure.description). Tell the user.",
                shown: "✉️ Gmail failed: \(failure.description)",
                needsAnswer: true
            )
        } catch {
            return AgentToolsCore.ToolOutcome(
                forModel: "Not done: Gmail search failed. Tell the user.",
                shown: "✉️ Gmail search failed",
                needsAnswer: true
            )
        }
    }

    /// "My next …": searches Gmail, reads the found emails and gives the model only the one that names the nearest
    /// day still ahead (read-only; only the query and the ids leave the phone). Without any day ahead in them: the
    /// plain result list. The log gets counts only.
    func gmailNext(query: String) async -> AgentToolsCore.ToolOutcome {
        guard Premium.openOrAsk(builtIn: GmailKeychain.builtInClientId) else { return .refused("Gmail is part of Premium. It works again once Premium is active") }
        do {
            let token = try await GmailAuthSession.validAccessToken()
            let (results, missed) = try await GmailCore.searchMessages(accessToken: token, query: query)
            EventLog.add("gmail search: \(results.count) results, \(missed) not read")
            // nil: the email could not be read, also not the second time.
            let read: [String?] = await withTaskGroup(of: (Int, String?).self) { group in
                for (i, m) in results.enumerated() {
                    group.addTask {
                        for _ in 0..<2 {
                            if let d = try? await GmailCore.readMessage(accessToken: token, id: m.id, bodyLimit: 60_000) { return (i, d.body) }
                        }
                        return (i, nil)
                    }
                }
                var out = [String?](repeating: nil, count: results.count)
                for await (i, body) in group { out[i] = body }
                return out
            }
            let bodies = read.map { $0 ?? "" }
            let shown = GmailCore.searchShown(query: query, count: results.count, missed: missed)
            if let next = GmailCore.formatNextForModel(query: query, results: results, bodies: bodies, missed: missed + read.filter { $0 == nil }.count) {
                EventLog.add("gmail next: a day ahead in \(next.withDates) of \(results.count) emails, \(bodies.filter { !$0.isEmpty }.count) read, one picked")
                return AgentToolsCore.ToolOutcome(forModel: next.text, shown: shown + ", nearest date picked", needsAnswer: true)
            }
            EventLog.add("gmail next: no day ahead in \(results.count) emails, \(bodies.filter { !$0.isEmpty }.count) read")
            var list = GmailCore.formatSearchForModel(query: query, results: results, missed: missed)
            let unread = read.filter { $0 == nil }.count
            if unread > 0 { list += "\nThe app looked for a day ahead in these emails but could not read \(unread) of them. Say so in a few words." }
            return AgentToolsCore.ToolOutcome(forModel: list, shown: shown, needsAnswer: true)
        } catch let failure as GmailCore.Failure {
            return AgentToolsCore.ToolOutcome(forModel: "Not done: \(failure.description). Tell the user.",
                                              shown: "✉️ Gmail failed: \(failure.description)", needsAnswer: true)
        } catch {
            return AgentToolsCore.ToolOutcome(forModel: "Not done: Gmail search failed. Tell the user.",
                                              shown: "✉️ Gmail search failed", needsAnswer: true)
        }
    }

    /// Runs one `gmail_read` call (read-only). Only the message id leaves the phone.
    func gmailRead(_ call: AgentToolsCore.Call) async -> AgentToolsCore.ToolOutcome {
        guard case .success(.gmailRead(let id)) = AgentToolsCore.validate(call) else {
            return .refused("the email id is empty")
        }
        guard Premium.openOrAsk(builtIn: GmailKeychain.builtInClientId) else { return .refused("Gmail is part of Premium. It works again once Premium is active") }
        do {
            let token = try await GmailAuthSession.validAccessToken()
            let detail = try await GmailCore.readMessage(accessToken: token, id: id)
            EventLog.add("gmail read")
            return AgentToolsCore.ToolOutcome(
                forModel: GmailCore.formatDetailForModel(detail),
                shown: "✉️ Read email: \(detail.subject)",
                needsAnswer: true
            )
        } catch let failure as GmailCore.Failure {
            return AgentToolsCore.ToolOutcome(
                forModel: "Not done: \(failure.description). Tell the user.",
                shown: "✉️ Gmail failed: \(failure.description)",
                needsAnswer: true
            )
        } catch {
            return AgentToolsCore.ToolOutcome(
                forModel: "Not done: could not read email. Tell the user.",
                shown: "✉️ Gmail read failed",
                needsAnswer: true
            )
        }
    }

    /// Runs any Google tool (Gmail, Calendar, Drive; all read-only). Calendar and Drive, like Gmail, only with
    /// Premium and only when their scope is connected. Only the dates, the search words or an id leave the phone.
    /// The log gets counts and outcomes only: never a title, a file name, words or an address.
    func google(_ call: AgentToolsCore.Call) async -> AgentToolsCore.ToolOutcome {
        guard let service = GoogleService.forTool(call.name) else { return .refused("there is no tool \(call.name)") }
        if service == .gmail { return call.name == "gmail_read" ? await gmailRead(call) : await gmailSearch(call) }
        let action: AgentToolsCore.ValidatedAction
        switch AgentToolsCore.validate(call) {
        case .failure(let err): return .refused(err.message)
        case .success(let a): action = a
        }
        guard Premium.openOrAsk(builtIn: GmailKeychain.builtInClientId) else { return Self.outcome(GoogleFailure.premium(service)) }
        do {
            let token = try await GmailAuthSession.accessToken(for: service)
            switch action {
            case .calendarEvents(let request):
                let events = try await CalendarCore.listEvents(accessToken: token, request: request)
                EventLog.add("calendar events: \(events.count) results")
                return AgentToolsCore.ToolOutcome(forModel: CalendarCore.formatEvents(request, events),
                                                  shown: CalendarCore.shownEvents(count: events.count, query: request.query),
                                                  needsAnswer: true)
            case .calendarRead(let id):
                let detail = try await CalendarCore.readEvent(accessToken: token, id: id)
                EventLog.add("calendar read")
                return AgentToolsCore.ToolOutcome(forModel: CalendarCore.formatDetail(detail),
                                                  shown: CalendarCore.shownRead(title: detail.event.title), needsAnswer: true)
            case .driveSearch(let query):
                let files = try await DriveCore.search(accessToken: token, query: query)
                EventLog.add("drive search: \(files.count) results")
                return AgentToolsCore.ToolOutcome(forModel: DriveCore.formatSearch(query: query, files: files),
                                                  shown: DriveCore.shownSearch(count: files.count, query: query), needsAnswer: true)
            case .driveRead(let id):
                let file = try await DriveCore.metadata(accessToken: token, id: id)
                guard let read = try await DriveCore.readText(accessToken: token, file: file) else {
                    EventLog.add("drive read: not text")
                    return AgentToolsCore.ToolOutcome(forModel: DriveCore.cannotRead(file),
                                                      shown: DriveCore.shownRead(name: file.name, readable: false), needsAnswer: true)
                }
                EventLog.add("drive read: \(read.text.utf8.count / 1024) KB" + (read.cut ? ", cut at the cap" : ""))
                return AgentToolsCore.ToolOutcome(forModel: DriveCore.formatRead(file, text: read.text, cut: read.cut),
                                                  shown: DriveCore.shownRead(name: file.name, readable: true), needsAnswer: true)
            default:
                return .refused("\(call.name) runs elsewhere")
            }
        } catch let failure as GoogleFailure {
            EventLog.add("\(call.name): \(failure.reason)")
            return Self.outcome(failure)
        } catch {
            EventLog.add("\(call.name): failed")
            return Self.outcome(GoogleFailure.network(service))
        }
    }

    private static func outcome(_ failure: GoogleFailure) -> AgentToolsCore.ToolOutcome {
        AgentToolsCore.ToolOutcome(forModel: failure.forModel, shown: failure.shown, needsAnswer: true)
    }

    /// Runs one `outlook_search` call (read-only). Only the search query leaves the phone.
    func outlookSearch(_ call: AgentToolsCore.Call) async -> AgentToolsCore.ToolOutcome {
        guard case .success(.outlookSearch(let query)) = AgentToolsCore.validate(call) else {
            return .refused("invalid Outlook search query")
        }
        guard Premium.openOrAsk(builtIn: OutlookKeychain.builtInClientId) else { return .refused("Outlook is part of Premium. It works again once Premium is active") }
        do {
            let token = try await OutlookAuthSession.validAccessToken()
            let results = try await OutlookCore.searchMessages(accessToken: token, query: query)
            EventLog.add("outlook search: \(results.count) results")
            return AgentToolsCore.ToolOutcome(
                forModel: OutlookCore.formatSearchForModel(query: query, results: results),
                shown: query.isEmpty
                    ? "✉️ Outlook: \(results.count) recent message\(results.count == 1 ? "" : "s")"
                    : "✉️ Outlook search \"\(query)\": \(results.count) result\(results.count == 1 ? "" : "s")",
                needsAnswer: true
            )
        } catch let failure as OutlookCore.Failure {
            return AgentToolsCore.ToolOutcome(
                forModel: "Not done: \(failure.description). Tell the user.",
                shown: "✉️ Outlook failed: \(failure.description)",
                needsAnswer: true
            )
        } catch {
            return AgentToolsCore.ToolOutcome(
                forModel: "Not done: could not search Outlook mail. Tell the user.",
                shown: "✉️ Outlook search failed",
                needsAnswer: true
            )
        }
    }

    /// Runs one `outlook_read` call (read-only). Only the message id leaves the phone.
    func outlookRead(_ call: AgentToolsCore.Call) async -> AgentToolsCore.ToolOutcome {
        guard case .success(.outlookRead(let id)) = AgentToolsCore.validate(call) else {
            return .refused("the email id is empty")
        }
        guard Premium.openOrAsk(builtIn: OutlookKeychain.builtInClientId) else { return .refused("Outlook is part of Premium. It works again once Premium is active") }
        do {
            let token = try await OutlookAuthSession.validAccessToken()
            let detail = try await OutlookCore.readMessage(accessToken: token, id: id)
            EventLog.add("outlook read")
            return AgentToolsCore.ToolOutcome(
                forModel: OutlookCore.formatMessageForModel(detail),
                shown: "✉️ Read Outlook email: \(detail.subject)",
                needsAnswer: true
            )
        } catch let failure as OutlookCore.Failure {
            return AgentToolsCore.ToolOutcome(
                forModel: "Not done: \(failure.description). Tell the user.",
                shown: "✉️ Outlook failed: \(failure.description)",
                needsAnswer: true
            )
        } catch {
            return AgentToolsCore.ToolOutcome(
                forModel: "Not done: could not read Outlook email. Tell the user.",
                shown: "✉️ Outlook read failed",
                needsAnswer: true
            )
        }
    }

    /// Runs one `outlook_calendar` call (read-only). Only the date window leaves the phone.
    func outlookCalendar(_ call: AgentToolsCore.Call) async -> AgentToolsCore.ToolOutcome {
        guard case .success(.outlookCalendar(let days)) = AgentToolsCore.validate(call) else {
            return .refused("invalid calendar days")
        }
        guard Premium.openOrAsk(builtIn: OutlookKeychain.builtInClientId) else { return .refused("Outlook is part of Premium. It works again once Premium is active") }
        do {
            let token = try await OutlookAuthSession.validAccessToken()
            let events = try await OutlookCore.upcomingEvents(accessToken: token, days: days)
            EventLog.add("outlook calendar: \(events.count) events")
            return AgentToolsCore.ToolOutcome(
                forModel: OutlookCore.formatCalendarForModel(days: days, events: events),
                shown: "📅 Outlook calendar: \(events.count) event\(events.count == 1 ? "" : "s") (next \(days)d)",
                needsAnswer: true
            )
        } catch let failure as OutlookCore.Failure {
            return AgentToolsCore.ToolOutcome(
                forModel: "Not done: \(failure.description). Tell the user.",
                shown: "📅 Outlook calendar failed: \(failure.description)",
                needsAnswer: true
            )
        } catch {
            return AgentToolsCore.ToolOutcome(
                forModel: "Not done: could not read Outlook calendar. Tell the user.",
                shown: "📅 Outlook calendar failed",
                needsAnswer: true
            )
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
                if req.callChoices.count > 1 {
                    ForEach(Array(req.callChoices.enumerated()), id: \.offset) { _, e in
                        Button(CallCore.label(e, in: req.callChoices)) { runner.callCurrent(e) }
                    }
                } else {
                    Button(req.confirmLabel) {
                        runner.finishCurrent(id: req.id)
                        req.onConfirm()
                    }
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
                    let notSaved = "📅 Not saved: \"\(draft.title)\" (the editor was closed without Add)"
                    CalendarEventEditorSheet(draft: draft) { saved in
                        runner.sheetClosed(sheet.id, note: saved ? "📅 Saved \"\(draft.title)\" to Calendar" : notSaved)
                    }
                    .ignoresSafeArea()
                    .onDisappear { runner.sheetClosed(sheet.id, note: notSaved) }
                case .message(let draft):
                    MessageComposerSheet(draft: draft) { runner.sheetClosed(sheet.id, note: $0 == .sent ? "💬 Message sent" : "💬 Message not sent") }
                    .ignoresSafeArea()
                    .onDisappear { runner.sheetClosed(sheet.id, note: "💬 Message not sent") }
                }
            }
    }
}
#endif
