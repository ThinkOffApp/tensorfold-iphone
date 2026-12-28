import Foundation

/// The code "Add a phone" shows in LocalFrontier Rooms: `localfrontier-rooms://v1?base=<base>&room=<room>&key=<key>`,
/// each value percent-encoded (localfrontier-rooms, docs/localfrontier-qr-v1.md). The key is a credential: it is
/// never logged or shown, and `description` leaves it out.
struct RoomPhoneLink: Equatable, CustomStringConvertible {
    static let scheme = "localfrontier-rooms"

    let base: URL
    let room: String
    let key: String

    var description: String { "RoomPhoneLink(\(base.absoluteString), \(room))" }

    enum Problem: Error, Equatable {
        /// Not a Rooms code at all: a scanner keeps looking.
        case notALink
        case newerVersion
        case damaged
        case notLocal

        var text: String {
            switch self {
            case .notALink: return "That is not a LocalFrontier Rooms code."
            case .newerVersion: return "This code needs a newer LocalFrontier. Update the app and scan it again."
            case .damaged: return "This code is incomplete. Make a new one on the Add a phone page."
            case .notLocal: return RoomAPI.notLocalProblem
            }
        }
    }

    static func parse(_ raw: String) -> Result<RoomPhoneLink, Problem> {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = text.range(of: "://"), text[..<colon.lowerBound].lowercased() == scheme else { return .failure(.notALink) }
        let rest = text[colon.upperBound...]
        guard let mark = rest.firstIndex(of: "?") else { return .failure(.damaged) }
        var version = rest[..<mark].lowercased()
        if version.hasSuffix("/") { version.removeLast() }
        guard version == "v1" else { return .failure(version.isEmpty ? .damaged : .newerVersion) }

        var values: [String: String] = [:]
        for part in rest[rest.index(after: mark)...].split(separator: "&") {
            guard let eq = part.firstIndex(of: "="), let name = String(part[..<eq]).removingPercentEncoding,
                  let value = String(part[part.index(after: eq)...]).removingPercentEncoding else { return .failure(.damaged) }
            guard ["base", "room", "key"].contains(name) else { continue }   // later versions of v1 may add fields
            guard !value.isEmpty, values[name] == nil else { return .failure(.damaged) }
            values[name] = value
        }
        guard let base = values["base"], let room = values["room"], let key = values["key"],
              isRoom(room), isKey(key), let parsed = RoomAPI.parsedURL(base), parsed.path.isEmpty else { return .failure(.damaged) }
        guard let url = RoomAPI.baseURL(base), let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host,
              !pointsAtThisPhone(host) else { return .failure(.notLocal) }
        return .success(RoomPhoneLink(base: url, room: room, key: key))
    }

    /// What to do when Connect failed, in words for the person holding the phone. `error` is the request's own text.
    func advice(for error: String) -> String {
        if error.hasPrefix("HTTP 401") || error.hasPrefix("HTTP 403") || error.hasPrefix("HTTP 404") {
            return "The computer does not accept this code any more. Make a new one on the Add a phone page and scan it."
        }
        if let h = base.host, base.scheme?.lowercased() == "http", h.hasPrefix("100.") {
            return "An iPhone refuses the number \(h). On the Add a phone page, choose the address that ends in .ts.net and scan the new code."
        }
        if error == RoomAPI.notLocalProblem {   // the name in a code is local, so the look-up itself gave nothing
            return "This phone cannot find \(base.host ?? "the computer"). Switch Tailscale on, or join the computer's Wi-Fi, and press Connect again."
        }
        return error + " Is the computer on, and is this phone on the same Wi-Fi or on Tailscale?"
    }

    private static func isRoom(_ s: String) -> Bool {
        let u = Array(s.utf8)
        func plain(_ c: UInt8) -> Bool { (0x61...0x7A).contains(c) || (0x30...0x39).contains(c) }
        guard (1...100).contains(u.count), plain(u[0]), plain(u[u.count - 1]) else { return false }
        return u.allSatisfy { plain($0) || $0 == 0x2D }
    }

    private static func isKey(_ s: String) -> Bool {
        let u = Array(s.utf8)
        return (16...256).contains(u.count) && u.allSatisfy {
            (0x61...0x7A).contains($0) || (0x41...0x5A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D || $0 == 0x5F
        }
    }

    /// Loopback and link-local addresses: on a phone they never reach the server the code was made on.
    private static func pointsAtThisPhone(_ raw: String) -> Bool {
        var h = raw.lowercased()
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        while h.hasSuffix(".") { h.removeLast() }
        if h == "localhost" || h == "::1" { return true }
        if h.contains(":") { return Int(h.prefix(while: { $0 != ":" }), radix: 16).map { $0 & 0xffc0 == 0xfe80 } ?? true }
        return RoomAPI.isLocalHost(h) && (h.hasPrefix("127.") || h.hasPrefix("169.254."))
    }
}
