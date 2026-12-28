import Foundation
import Network
import UIKit

/// Slack messages the user confirmed while the phone had no connection (20 Dec 2026: "I'll be offline, it
/// should say 'message will be sent when online'"). What is stored is the exact channel and text the user confirmed,
/// never a request for the model to write something later. It goes out when the phone is online again and the app is
/// running, and is dropped when Slack is disconnected. Kept in the app's own folder on this phone.
@MainActor
final class SlackOutbox {
    static let shared = SlackOutbox()

    struct Item: Codable, Equatable {
        let id: UUID
        let channel: String
        let text: String
        let confirmed: Date
    }
    enum Delivery { case sent, queued, uncertain, failed(String) }

    /// A line for the chat (and the voice): sent, stored, or why not.
    var onNote: ((String) -> Void)?
    private(set) var items: [Item] = []
    private var flushing = false
    private var retry: Task<Void, Never>?
    private var online = true
    private let monitor = NWPathMonitor()

    private static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("slack-outbox.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.url), let saved = try? JSONDecoder().decode([Item].self, from: data) {
            items = saved
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let nowOnline = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                self.online = nowOnline
                if nowOnline { await self.flush() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "tensorfold.slackoutbox", qos: .utility))
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.flush() }
        }
    }

    private func save() {
        do {
            if items.isEmpty {
                if FileManager.default.fileExists(atPath: Self.url.path) { try FileManager.default.removeItem(at: Self.url) }
            } else {
                try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(items).write(to: Self.url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        } catch {
            EventLog.add("Slack outbox: could not be saved")
        }
    }

    /// The user confirmed this message: send it now, or keep it for when the phone is online.
    func deliver(channel: String, text: String) async -> Delivery {
        // The user just tapped Send: after the free day this opens the Premium screen, and nothing is stored.
        guard Premium.openOrAsk() else { return .failed(SlackCore.Failure.disabled.rawValue) }
        guard online else { return keep(channel: channel, text: text) }
        let session: SlackCore.Session
        do {
            session = try await SlackConnection.shared.readyToSend()
        } catch {
            // Nothing was posted yet: keep it, unless Slack is off or wants a new sign-in.
            if SlackCore.canRenewLater(error) { return keep(channel: channel, text: text) }
            return .failed(((error as? SlackCore.Failure) == .disabled ? SlackCore.Failure.disabled : .auth).rawValue)
        }
        do {
            try await SlackConnection.shared.send(channel: channel, text: text, as: session)
            return .sent
        } catch let e as URLError {
            // Never left the phone: keep it. Anything else may have reached Slack, so it is not sent twice.
            return SlackCore.notSent(e.code) ? keep(channel: channel, text: text) : .uncertain
        } catch let f as SlackCore.Failure {
            return .failed(f.rawValue)
        } catch {
            return .uncertain
        }
    }

    private func keep(channel: String, text: String) -> Delivery {
        // Disconnected meanwhile: what was stored for that account is dropped, so nothing is added.
        guard !SlackVault.isMissing else { return .failed(SlackCore.Failure.disabled.rawValue) }
        items.append(Item(id: UUID(), channel: channel, text: text, confirmed: Date()))
        save()
        EventLog.add("Slack outbox: 1 message stored, \(items.count) waiting")
        if online { retryLater() }
        return .queued
    }

    /// Slack could not be reached though the phone is online: nothing else would start another try while the app stays open.
    private func retryLater() {
        guard retry == nil else { return }
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard let self else { return }
            self.retry = nil
            await self.flush()
        }
    }

    /// Online again (or the app started with messages waiting): send what was stored, oldest first.
    func flush() async {
        guard !flushing, online, !items.isEmpty else { return }
        flushing = true
        defer { flushing = false }
        for item in items {
            guard SlackVault.read() != nil else {
                if SlackVault.isMissing { clear() }   // while the phone is locked the session only can't be read
                return
            }
            guard items.contains(item) else { return }   // dropped by a disconnect while the one before was sent
            // The free day or Premium is over: no Premium screen by itself, and nothing that goes out weeks later.
            if !Premium.bridgesOpen { await Premium.shared.refresh() }   // a renewal the phone has not seen yet
            guard Premium.bridgesOpen else {
                guard items.contains(item) else { return }
                remove(item)
                EventLog.add("Slack outbox: no Premium, 1 stored message dropped")
                onNote?("⚠️ The stored message to \(item.channel) was not sent: Slack needs Premium.")
                continue
            }
            let session: SlackCore.Session
            do {
                session = try await SlackConnection.shared.readyToSend()
            } catch let f as SlackCore.Failure where f == .disabled {
                return   // Phone tools are off: it stays stored
            } catch {
                guard items.contains(item) else { return }
                if SlackCore.canRenewLater(error) {   // nothing was posted: it stays stored
                    retryLater()
                    return
                }
                remove(item)
                onNote?("⚠️ The stored message to \(item.channel) was not sent: \(SlackCore.Failure.auth.rawValue)")
                continue
            }
            guard items.contains(item) else { return }   // dropped by a disconnect during the renewal
            do {
                try await SlackConnection.shared.send(channel: item.channel, text: item.text, as: session)
                remove(item)
                EventLog.add("Slack outbox: stored message sent, \(items.count) waiting")
                onNote?("💬 Online again: the stored message to \(item.channel) was sent to Slack")
            } catch let e as URLError where SlackCore.notSent(e.code) {
                retryLater()
                return   // still no connection: it stays stored
            } catch let f as SlackCore.Failure where f == .disabled || f == .limited {
                if f == .limited { retryLater() }
                return   // not ready yet (Phone tools are off, or Slack asks to wait): it stays stored
            } catch let f as SlackCore.Failure {
                remove(item)
                onNote?("⚠️ The stored message to \(item.channel) was not sent: \(f.rawValue)")
            } catch {
                remove(item)
                onNote?("⚠️ Slack did not answer: the stored message to \(item.channel) may or may not have arrived. Check Slack before sending it again.")
            }
        }
    }

    private func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
        save()
    }

    /// Slack was disconnected: what was stored for that account is dropped.
    func clear() {
        guard !items.isEmpty else { return }
        EventLog.add("Slack outbox: \(items.count) stored messages dropped")
        items = []
        save()
    }
}
