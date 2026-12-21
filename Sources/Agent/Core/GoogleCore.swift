import Foundation

/// The one Google connection behind Gmail, Google Calendar and Google Drive, all read-only. Connecting one asks
/// Google only for its own scope; `include_granted_scopes` keeps the ones given before, on the same account
/// (`login_hint`). The scopes Google granted come back with each token and are kept in the Keychain beside it
/// (GmailKeychain). Google cannot take back one scope of a grant: revoking ends all three, and the sheet says so.
/// Mirrors GoogleCalendar.java / GoogleDrive.java / GoogleAccess.java on Android.
public enum GoogleService: String, CaseIterable, Sendable, Identifiable {
    case gmail, calendar, drive

    public var id: String { rawValue }

    public var scope: String {
        switch self {
        case .gmail: return GmailCore.readOnlyScope
        case .calendar: return CalendarCore.scope
        case .drive: return DriveCore.scope
        }
    }

    /// The name the user and the model read.
    public var title: String {
        switch self {
        case .gmail: return "Gmail"
        case .calendar: return CalendarCore.title
        case .drive: return DriveCore.title
        }
    }

    /// The mark on its lines in chat.
    public var icon: String {
        switch self {
        case .gmail: return "✉️"
        case .calendar: return "📅"
        case .drive: return "📄"
        }
    }

    public var toolNames: Set<String> {
        switch self {
        case .gmail: return ["gmail_search", "gmail_read"]
        case .calendar: return CalendarCore.toolNames
        case .drive: return DriveCore.toolNames
        }
    }

    /// The service a tool belongs to, or nil for a tool that is not Google's.
    public static func forTool(_ name: String) -> GoogleService? {
        allCases.first { $0.toolNames.contains(name) }
    }
}

public enum GoogleScopes {
    /// Every Google tool: they go over the network, so the chat runs them after the turn, like web search.
    public static let toolNames: Set<String> = GoogleService.allCases.reduce(into: Set<String>()) { $0.formUnion($1.toolNames) }

    /// Google's space-separated scope list as a set.
    public static func parse(_ text: String?) -> Set<String> {
        Set((text ?? "").split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init))
    }

    /// The set as Google writes it (sorted, so the saved text does not change from one save to the next).
    public static func join(_ scopes: Set<String>) -> String {
        scopes.sorted().joined(separator: " ")
    }

    /// The scopes a saved connection holds: the saved list, else (tokens saved before Calendar and Drive, when
    /// only Gmail existed) Gmail alone. None without a token.
    public static func granted(saved: String?, hasToken: Bool) -> Set<String> {
        guard hasToken else { return [] }
        if let saved, !saved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return parse(saved) }
        return [GmailCore.readOnlyScope]
    }

    /// The scopes after a sign-in that asked for `requested`: Google's own list when the token came with one
    /// (it then holds the earlier ones too, include_granted_scopes), else the earlier ones plus the requested one.
    public static func afterGrant(response: String?, previous: Set<String>, requested: String) -> Set<String> {
        afterGrant(response: response, previous: previous, requested: [requested])
    }

    /// The same for one sign-in that asked for several services at once.
    public static func afterGrant(response: String?, previous: Set<String>, requested: Set<String>) -> Set<String> {
        let given = parse(response)
        return given.isEmpty ? previous.union(requested) : given
    }

    /// The scope text for one sign-in that asks for these services together, in the fixed Gmail, Calendar, Drive order.
    public static func request(_ services: [GoogleService]) -> String {
        GoogleService.allCases.filter(services.contains).map(\.scope).joined(separator: " ")
    }

    /// "Gmail", "Gmail and Google Calendar", "Gmail, Google Calendar and Google Drive".
    public static func names(_ services: [GoogleService]) -> String {
        let t = GoogleService.allCases.filter(services.contains).map(\.title)
        guard t.count > 1 else { return t.first ?? "" }
        return t.dropLast().joined(separator: ", ") + " and " + t[t.count - 1]
    }

    /// Query parameters percent-encoded strictly ('+', '&' and '=' too: URLComponents leaves '+' alone, and Google
    /// would read it as a space).
    public static func query(_ pairs: [(String, String)]) -> String {
        String(decoding: GmailCore.formBody(pairs), as: UTF8.self)
    }
}

/// Why a Calendar or Drive call did not work. The same words as GoogleText.java on Android.
public enum GoogleFailure: Error, Equatable, Sendable {
    case notConnected(GoogleService)
    case premium(GoogleService)
    case unauthorized(GoogleService)
    case denied(GoogleService)
    case notFound(GoogleService)
    case network(GoogleService)
    case badResponse(GoogleService)

    public var reason: String {
        switch self {
        case .notConnected(let s): return "\(s.title) is not connected. Connect it in Settings first"
        case .premium(let s): return "\(s.title) is part of Premium. It works again once Premium is active"
        case .unauthorized(let s): return "the \(s.title) session expired. Reconnect it in Settings"
        case .denied(let s): return "Google refused access to \(s.title). Reconnect it in Settings"
        case .notFound(let s): return s == .calendar ? "no calendar event has that id" : "no Drive file has that id"
        case .network(let s): return "could not reach \(s.title)"
        case .badResponse(let s): return "unexpected answer from \(s.title)"
        }
    }

    public var service: GoogleService {
        switch self {
        case .notConnected(let s), .premium(let s), .unauthorized(let s), .denied(let s), .notFound(let s),
             .network(let s), .badResponse(let s): return s
        }
    }

    /// What the model reads when a call did not work.
    public var forModel: String { "Not done: \(reason). Tell the user." }

    /// The line under the reply in chat.
    public var shown: String { "\(service.icon) Not done: \(reason)" }

    /// The HTTP status as a failure, nil for success.
    public static func from(status: Int, service: GoogleService) -> GoogleFailure? {
        switch status {
        case 200..<300: return nil
        case 401: return .unauthorized(service)
        case 403: return .denied(service)
        case 404, 410: return .notFound(service)
        default: return .badResponse(service)
        }
    }
}

enum GoogleHTTP {
    /// One authorised GET. Throws GoogleFailure for any status but 2xx.
    static func get(_ urlString: String, token: String, service: GoogleService, timeout: TimeInterval = 20) async throws -> Data {
        guard let url = URL(string: urlString) else { throw GoogleFailure.badResponse(service) }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw GoogleFailure.network(service)
        }
        guard let http = response as? HTTPURLResponse else { throw GoogleFailure.badResponse(service) }
        if let failure = GoogleFailure.from(status: http.statusCode, service: service) { throw failure }
        return data
    }

    /// An authorised GET that reads at most `limit + 1` bytes, so the caller can tell a cut text from a whole one
    /// without downloading a large file whole.
    static func getCapped(_ urlString: String, token: String, service: GoogleService, limit: Int) async throws -> [UInt8] {
        guard let url = URL(string: urlString) else { throw GoogleFailure.badResponse(service) }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        var out: [UInt8] = []
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: req)
            guard let http = response as? HTTPURLResponse else { throw GoogleFailure.badResponse(service) }
            if let failure = GoogleFailure.from(status: http.statusCode, service: service) { throw failure }
            out.reserveCapacity(min(limit + 1, 1 << 16))
            for try await b in bytes {
                out.append(b)
                if out.count > limit { break }
            }
        } catch let f as GoogleFailure {
            throw f
        } catch {
            throw GoogleFailure.network(service)
        }
        return out
    }
}
