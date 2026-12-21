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
        guard online else { return keep(channel: channel, text: text) }
        do {
            try await SlackConnection.shared.send(channel: channel, text: text)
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
        items.append(Item(id: UUID(), channel: channel, text: text, confirmed: Date()))
        save()
        EventLog.add("Slack outbox: 1 message stored, \(items.count) waiting")
        return .queued
    }

    /// Online again (or the app started with messages waiting): send what was stored, oldest first.
    func flush() async {
        guard !flushing, online, !items.isEmpty else { return }
        flushing = true
        defer { flushing = false }
        for item in items {
            guard SlackVault.read() != nil else { clear(); return }
            do {
                try await SlackConnection.shared.send(channel: item.channel, text: item.text)
                remove(item)
                EventLog.add("Slack outbox: stored message sent, \(items.count) waiting")
                onNote?("💬 Online again: the stored message to \(item.channel) was sent to Slack")
            } catch let e as URLError where SlackCore.notSent(e.code) {
                return   // still no connection: it stays stored
            } catch let f as SlackCore.Failure where f == .disabled || f == .limited {
                return   // not ready yet (the app is still starting, or Slack asks to wait): it stays stored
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
