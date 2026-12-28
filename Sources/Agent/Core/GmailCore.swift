import CryptoKit
import Foundation

/// Pure, testable core for the opt-in read-only Gmail connector:
/// PKCE (RFC 7636 S256), Google OAuth URL/callback handling, Gmail REST v1 parsing,
/// MIME text extraction, and concise formatting for on-device models.
/// Strictly read-only (`gmail.readonly` scope, a RESTRICTED scope). Mirrors `GmailCore.java` on Android.
/// The sign-in here is the one Google connection that Calendar and Drive share (GoogleCore.swift).
public enum GmailCore {
    public static let readOnlyScope = "https://www.googleapis.com/auth/gmail.readonly"
    public static let authEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    public static let tokenEndpoint = "https://oauth2.googleapis.com/token"
    public static let revokeEndpoint = "https://oauth2.googleapis.com/revoke"
    public static let apiBase = "https://gmail.googleapis.com/gmail/v1/users/me"

    public static let longestQuery = 200
    public static let maxSearchResults = 5
    public static let maxBodyChars = 2400

    public struct MessageSummary: Equatable, Sendable {
        public let id: String
        public let from: String
        public let subject: String
        public let date: String
        public let snippet: String

        public init(id: String, from: String, subject: String, date: String, snippet: String) {
            self.id = id
            self.from = from
            self.subject = subject
            self.date = date
            self.snippet = snippet
        }
    }

    public struct MessageDetail: Equatable, Sendable {
        public let id: String
        public let from: String
        public let to: String
        public let subject: String
        public let date: String
        public let body: String

        public init(id: String, from: String, to: String, subject: String, date: String, body: String) {
            self.id = id
            self.from = from
            self.to = to
            self.subject = subject
            self.date = date
            self.body = body
        }
    }

    public struct TokenResponse: Equatable, Sendable {
        public let accessToken: String
        public let refreshToken: String?
        public let expiresIn: Int
        /// The scopes the token holds, space-separated, as Google sends them (nil when it sent none).
        public let scope: String?

        public init(accessToken: String, refreshToken: String?, expiresIn: Int, scope: String? = nil) {
            self.accessToken = accessToken
            self.refreshToken = refreshToken
            self.expiresIn = expiresIn
            self.scope = scope
        }
    }

    public enum Failure: Error, Equatable, CustomStringConvertible, Sendable {
        case notConnected
        case invalidClientId
        case stateMismatch
        case authCancelled
        case oauthError(String)
        case unauthorized
        case network(String)
        case badResponse
        /// The user unticked the permission on Google's screen (granular consent): the service it was for.
        case notGranted(String)

        public var description: String {
            switch self {
            case .notConnected: return "Gmail is not connected. Connect it in Settings first."
            case .invalidClientId: return "Invalid Google OAuth Client ID."
            case .stateMismatch: return "Sign-in security check failed (state mismatch). Try again."
            case .authCancelled: return "Google sign-in was cancelled."
            case .oauthError(let m): return "Google sign-in failed: \(m)"
            case .unauthorized: return "Gmail session expired. Reconnect Gmail in Settings."
            case .network(let m): return "Could not reach Gmail: \(m)"
            case .badResponse: return "Unexpected response from Gmail."
            case .notGranted(let what): return "Google did not give access to \(what). Connect again and leave its box ticked."
            }
        }
    }

    // MARK: - PKCE & OAuth URLs

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func base64URLDecode(_ input: String) -> Data? {
        var s = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem > 0 { s += String(repeating: "=", count: 4 - rem) }
        return Data(base64Encoded: s)
    }

    public static func randomBase64URL(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return base64URLEncode(Data(bytes))
    }

    public static func pkceChallenge(verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    /// Reversed Google OAuth iOS client ID scheme: `123-abc.apps.googleusercontent.com` -> `com.googleusercontent.apps.123-abc`.
    public static func reversedClientScheme(clientId: String) -> String? {
        let trimmed = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = ".apps.googleusercontent.com"
        guard trimmed.hasSuffix(suffix) else { return nil }
        let prefix = String(trimmed.dropLast(suffix.count))
        guard !prefix.isEmpty, !prefix.contains(" ") else { return nil }
        return "com.googleusercontent.apps.\(prefix)"
    }

    /// Google's sign-in page for one scope. `include_granted_scopes` keeps what the account gave before (Gmail,
    /// Calendar, Drive: one connection, asked for one scope at a time); `loginHint` proposes the account already
    /// connected, so a new scope lands on the same account.
    public static func buildAuthURL(clientId: String, redirectURI: String, state: String, codeChallenge: String,
                                    scope: String = readOnlyScope, loginHint: String? = nil) -> URL? {
        let trimmed = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var comps = URLComponents(string: authEndpoint) else { return nil }
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: trimmed),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "include_granted_scopes", value: "true"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        if let hint = loginHint?.trimmingCharacters(in: .whitespacesAndNewlines), hint.contains("@") {
            comps.queryItems?.append(URLQueryItem(name: "login_hint", value: hint))
        }
        return comps.url
    }

    public static func parseCallbackURL(_ url: URL, expectedState: String) -> Result<String, Failure> {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .failure(.badResponse)
        }
        let items = comps.queryItems ?? []
        if let err = items.first(where: { $0.name == "error" })?.value, !err.isEmpty {
            return .failure(err == "access_denied" ? .authCancelled : .oauthError(err))
        }
        let state = items.first(where: { $0.name == "state" })?.value ?? ""
        guard !expectedState.isEmpty, state == expectedState else {
            return .failure(.stateMismatch)
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            return .failure(.badResponse)
        }
        return .success(code)
    }

    public static func parseTokenResponse(_ data: Data) -> Result<TokenResponse, Failure> {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(.badResponse)
        }
        if let err = obj["error"] as? String {
            let desc = obj["error_description"] as? String ?? err
            return .failure(.oauthError(desc))
        }
        guard let token = obj["access_token"] as? String, !token.isEmpty else {
            return .failure(.badResponse)
        }
        let refresh = obj["refresh_token"] as? String
        let expiresIn = (obj["expires_in"] as? Int) ?? 3500
        return .success(TokenResponse(accessToken: token, refreshToken: refresh, expiresIn: expiresIn, scope: obj["scope"] as? String))
    }

    // MARK: - Gmail REST v1 JSON & MIME Parsing

    public static func parseMessageListIds(_ data: Data, limit: Int = maxSearchResults) -> [String] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msgs = obj["messages"] as? [[String: Any]] else { return [] }
        return msgs.prefix(limit).compactMap { $0["id"] as? String }.filter { !$0.isEmpty }
    }

    public static func parseMessageSummary(_ data: Data) -> MessageSummary? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? String, !id.isEmpty else { return nil }
        let payload = obj["payload"] as? [String: Any]
        let headers = headerMap(payload?["headers"] as? [[String: Any]] ?? [])
        let snippet = unescapeHTML(obj["snippet"] as? String ?? "")
        return MessageSummary(
            id: id,
            from: compact(headers["from"] ?? "(unknown)", limit: 80),
            subject: compact(headers["subject"] ?? "(no subject)", limit: 120),
            date: compact(headers["date"] ?? "", limit: 40),
            snippet: compact(snippet, limit: 180)
        )
    }

    public static func parseMessageDetail(_ data: Data, bodyLimit: Int = maxBodyChars) -> MessageDetail? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? String, !id.isEmpty else { return nil }
        let payload = obj["payload"] as? [String: Any] ?? [:]
        let headers = headerMap(payload["headers"] as? [[String: Any]] ?? [])
        let rawBody = extractText(from: payload) ?? unescapeHTML(obj["snippet"] as? String ?? "")
        return MessageDetail(
            id: id,
            from: compact(headers["from"] ?? "(unknown)", limit: 100),
            to: compact(headers["to"] ?? "", limit: 100),
            subject: compact(headers["subject"] ?? "(no subject)", limit: 140),
            date: compact(headers["date"] ?? "", limit: 48),
            body: compactMultiline(rawBody, limit: bodyLimit)
        )
    }

    private static func headerMap(_ headers: [[String: Any]]) -> [String: String] {
        var out: [String: String] = [:]
        for h in headers {
            if let k = h["name"] as? String, let v = h["value"] as? String {
                out[k.lowercased()] = v
            }
        }
        return out
    }

    private static func extractText(from part: [String: Any]) -> String? {
        let mime = (part["mimeType"] as? String ?? "").lowercased()
        if mime == "text/plain", let body = part["body"] as? [String: Any],
           let b64 = body["data"] as? String, let decoded = decodeBody(b64) {
            return cleanPlain(decoded)
        }
        if let parts = part["parts"] as? [[String: Any]] {
            // Prefer text/plain first across all sub-parts
            for p in parts {
                if (p["mimeType"] as? String ?? "").lowercased() == "text/plain",
                   let body = p["body"] as? [String: Any], let b64 = body["data"] as? String,
                   let decoded = decodeBody(b64), !decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return cleanPlain(decoded)
                }
            }
            for p in parts {
                if let nested = extractText(from: p), !nested.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return nested
                }
            }
        }
        if mime == "text/html", let body = part["body"] as? [String: Any],
           let b64 = body["data"] as? String, let decoded = decodeBody(b64) {
            return stripHTML(decoded)
        }
        if let body = part["body"] as? [String: Any], let b64 = body["data"] as? String,
           let decoded = decodeBody(b64), !decoded.isEmpty {
            return mime.contains("html") ? stripHTML(decoded) : decoded
        }
        return nil
    }

    private static func decodeBody(_ b64url: String) -> String? {
        guard let data = base64URLDecode(b64url) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    /// A text/plain body as text: some senders put HTML there too.
    static func cleanPlain(_ text: String) -> String { looksLikeHTML(text) ? stripHTML(text) : unescapeHTML(text) }

    /// A text/plain body that is really HTML: a document tag, or six or more tags near the start.
    public static func looksLikeHTML(_ text: String) -> Bool {
        let head = String(text.prefix(2000))
        if head.range(of: "(?is)<(!doctype|html|body|table|div)[\\s>]", options: .regularExpression) != nil { return true }
        let tags = (try? NSRegularExpression(pattern: "</?[a-zA-Z][a-zA-Z0-9]*[^<>]*>"))?
            .numberOfMatches(in: head, range: NSRange(head.startIndex..., in: head)) ?? 0
        return tags >= 6
    }

    public static func stripHTML(_ html: String) -> String {
        var s = html
        s = s.replacingOccurrences(of: "(?s)<!--.*?-->", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?is)<(script|style|head|title)[^>]*>.*?</\\1>", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>|</p>|</div>|</tr>|</li>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        return unescapeHTML(s)
    }

    private static let named: [String: String] = [
        "nbsp": " ", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "rsquo": "\u{2019}", "lsquo": "\u{2018}",
        "rdquo": "\u{201D}", "ldquo": "\u{201C}", "ndash": "\u{2013}", "mdash": "\u{2014}", "hellip": "\u{2026}",
        "euro": "\u{20AC}", "pound": "\u{00A3}", "copy": "\u{00A9}", "reg": "\u{00AE}", "trade": "\u{2122}",
        "middot": "\u{00B7}", "bull": "\u{2022}", "zwnj": "", "zwj": "", "shy": "", "amp": "&",
        // Letters: "3. M&auml;rz" has to be a date. Upper and lower case are two names.
        "Agrave": "À", "Aacute": "Á", "Acirc": "Â", "Atilde": "Ã", "Auml": "Ä", "Aring": "Å", "AElig": "Æ", "Ccedil": "Ç",
        "Egrave": "È", "Eacute": "É", "Ecirc": "Ê", "Euml": "Ë", "Igrave": "Ì", "Iacute": "Í", "Icirc": "Î", "Iuml": "Ï",
        "ETH": "Ð", "Ntilde": "Ñ", "Ograve": "Ò", "Oacute": "Ó", "Ocirc": "Ô", "Otilde": "Õ", "Ouml": "Ö", "Oslash": "Ø",
        "Ugrave": "Ù", "Uacute": "Ú", "Ucirc": "Û", "Uuml": "Ü", "Yacute": "Ý", "THORN": "Þ", "szlig": "ß",
        "agrave": "à", "aacute": "á", "acirc": "â", "atilde": "ã", "auml": "ä", "aring": "å", "aelig": "æ", "ccedil": "ç",
        "egrave": "è", "eacute": "é", "ecirc": "ê", "euml": "ë", "igrave": "ì", "iacute": "í", "icirc": "î", "iuml": "ï",
        "eth": "ð", "ntilde": "ñ", "ograve": "ò", "oacute": "ó", "ocirc": "ô", "otilde": "õ", "ouml": "ö", "oslash": "ø",
        "ugrave": "ù", "uacute": "ú", "ucirc": "û", "uuml": "ü", "yacute": "ý", "thorn": "þ", "yuml": "ÿ",
        "OElig": "Œ", "oelig": "œ", "Scaron": "Š", "scaron": "š", "Yuml": "Ÿ",
    ]

    /// HTML entities as text: the common named ones and every numeric one (&#8217; &#x2019;), then the invisible marks
    /// marketing mails pad their preview text with (U+034F, zero-width spaces and joiners, soft hyphens) are removed.
    /// The Android app's GmailCore.unescapeHtml, rule for rule.
    public static func unescapeHTML(_ text: String) -> String {
        guard let re = try? NSRegularExpression(pattern: "&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]{2,8});") else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let e = ns.substring(with: m.range(at: 1))
            var r: String?
            if e.hasPrefix("#") {
                let hex = e.dropFirst().first.map { $0 == "x" || $0 == "X" } ?? false
                let digits = hex ? String(e.dropFirst(2)) : String(e.dropFirst())
                if let v = UInt32(digits, radix: hex ? 16 : 10), let u = Unicode.Scalar(v) { r = String(Character(u)) }
            } else {
                r = named[e]
            }
            out += r ?? ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        let invisible: Set<Unicode.Scalar> = ["\u{034F}", "\u{00AD}", "\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}", "\u{FEFF}"]
        var scalars = String.UnicodeScalarView()
        for s in out.unicodeScalars where !invisible.contains(s) { scalars.append(s == "\u{00A0}" ? " " : s) }
        return String(scalars)
    }

    static func compact(_ text: String, limit: Int) -> String {
        let squashed = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if squashed.count <= limit { return squashed }
        return String(squashed.prefix(limit - 1)) + "…"
    }

    static func compactMultiline(_ text: String, limit: Int) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
        var out: [String] = []
        var prevBlank = true
        for line in lines {
            if line.isEmpty {
                if !prevBlank { out.append("") }
                prevBlank = true
            } else {
                out.append(line)
                prevBlank = false
            }
        }
        let joined = out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if joined.count <= limit { return joined }
        return String(joined.prefix(limit - 1)) + "…"
    }

    // MARK: - Formatting for Model & UI

    /// `missed`: how many of the found emails could not be read.
    public static func formatSearchForModel(query: String, results: [MessageSummary], missed: Int = 0, now: Date = Date()) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "EEEE d MMMM yyyy"
        if results.isEmpty {
            return "No Gmail messages matched \"\(query)\". Gmail needs every word to match: search again with one or two key words only."
        }
        var lines = ["Gmail search \"\(query)\" (\(results.count) results):"]
        for (i, m) in results.enumerated() {
            lines.append("\(i + 1). [id=\(m.id)] From: \(m.from) | Subject: \(m.subject) | Date: \(m.date)\n   Snippet: \(m.snippet)")
        }
        if missed > 0 { lines.append("\(missed) more \(missed == 1 ? "email" : "emails") matched but could not be read. Say so in a few words.") }
        lines.append("Call gmail_read with an id to read the full email body.")
        lines.append("Answer only what the user asked, in one or two short sentences, not the list. Today is \(day.string(from: now)). \"Next\" means the earliest one still ahead of today: go by the dates written in the subjects and snippets, not by the order here or the Date of the email. If those dates are not there, call gmail_read.")
        return lines.joined(separator: "\n")
    }

    /// The chat's line for a search: how many emails came, and how many did not.
    public static func searchShown(query: String, count: Int, missed: Int) -> String {
        "✉️ Gmail search \"\(query)\" (\(count) \(count == 1 ? "email" : "emails")\(missed > 0 ? ", \(missed) could not be read" : ""))"
    }

    /// The date of an email's Date header ("Mon, 14 Dec 2026 18:40:00 +0100").
    public static func headerDate(_ text: String) -> Date? {
        let plain = text.replacingOccurrences(of: "\\s*\\(.*\\)\\s*$", with: "", options: .regularExpression)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z"] {
            f.dateFormat = format
            if let d = f.date(from: plain) { return d }
        }
        return nil
    }

    /// For "my next …": the app has read the found emails and hands the model only the one that names the nearest day
    /// still ahead of today, with the part of it around that day. nil when no email names a day ahead (the caller
    /// then gives the plain result list). `withDates`: in how many emails a day ahead was found (for the log).
    /// `missed`: how many of the emails could not be read.
    public static func formatNextForModel(query: String, results: [MessageSummary], bodies: [String], missed: Int = 0, now: Date = Date(),
                                          calendar: Calendar = .current) -> (text: String, withDates: Int)? {
        guard !results.isEmpty, bodies.count == results.count else { return nil }
        let texts = zip(results, bodies).map { $0.subject + "\n" + ($1.isEmpty ? $0.snippet : $1) }
        let references = results.map { headerDate($0.date) ?? now }
        guard let pick = MailDates.nearestAhead(texts: texts, references: references, now: now, calendar: calendar) else { return nil }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        day.dateFormat = "EEEE d MMMM yyyy"
        let m = results[pick.index]
        var lines = [
            "Gmail search \"\(query)\" found \(results.count) \(results.count == 1 ? "email" : "emails"). The app read them and compared the days written in them with today, \(day.string(from: now)).",
            "The one that names the nearest day still ahead is this email. It names \(day.string(from: pick.found.day)).",
            "[id=\(m.id)] From: \(m.from) | Subject: \(m.subject) | Date sent: \(m.date)",
            "From the email:",
            MailDates.excerpt(texts[pick.index], around: pick.found.offset),
            "Answer from this email only, in one or two short sentences: what it is and when. Do not list other emails.",
        ]
        if missed > 0 { lines.append("The app could not read \(missed) of the emails that matched. Say so in a few words: a nearer date may be in there.") }
        return (lines.joined(separator: "\n"), pick.withDates)
    }

    public static func formatDetailForModel(_ m: MessageDetail) -> String {
        let lines = [
            "Email [id=\(m.id)]",
            "From: \(m.from)",
            m.to.isEmpty ? nil : "To: \(m.to)",
            "Date: \(m.date)",
            "Subject: \(m.subject)",
            "",
            m.body,
        ].compactMap { $0 }
        return lines.joined(separator: "\n")
    }

    // MARK: - Network Calls (URLSession)

    public static func formBody(_ pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")
        let encoded = pairs.map { k, v in
            "\(k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    public static func exchangeCode(clientId: String, code: String, codeVerifier: String, redirectURI: String) async throws -> TokenResponse {
        guard let url = URL(string: tokenEndpoint) else { throw Failure.badResponse }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody([
            ("client_id", clientId),
            ("code", code),
            ("code_verifier", codeVerifier),
            ("grant_type", "authorization_code"),
            ("redirect_uri", redirectURI),
        ])
        let (data, _) = try await perform(req)
        return try parseTokenResponse(data).get()
    }

    public static func refreshAccessToken(clientId: String, refreshToken: String) async throws -> TokenResponse {
        guard let url = URL(string: tokenEndpoint) else { throw Failure.badResponse }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody([
            ("client_id", clientId),
            ("refresh_token", refreshToken),
            ("grant_type", "refresh_token"),
        ])
        let (data, resp) = try await perform(req)
        if resp.statusCode == 400 || resp.statusCode == 401 { throw Failure.unauthorized }
        return try parseTokenResponse(data).get()
    }

    public static func revokeToken(_ token: String) async {
        guard let url = URL(string: revokeEndpoint) else { return }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody([("token", token)])
        _ = try? await URLSession.shared.data(for: req)
    }

    public static func fetchProfileEmail(accessToken: String) async throws -> String {
        guard let url = URL(string: "\(apiBase)/profile") else { throw Failure.badResponse }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await perform(req)
        if resp.statusCode == 401 { throw Failure.unauthorized }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let email = obj["emailAddress"] as? String, !email.isEmpty else {
            throw Failure.badResponse
        }
        return email
    }

    static func searchURL(_ query: String, limit: Int) -> URL? {
        var comps = URLComponents(string: "\(apiBase)/messages")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "maxResults", value: String(min(max(1, limit), 10))),
        ]
        // A plain "+" in an address reads as a space: anna+shop@example.com.
        let encoded = comps?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        comps?.percentEncodedQuery = encoded
        return comps?.url
    }

    /// The found emails, and how many of them could not be read.
    public static func searchMessages(accessToken: String, query: String, limit: Int = maxSearchResults) async throws -> (found: [MessageSummary], missed: Int) {
        guard let url = searchURL(query, limit: limit) else { throw Failure.badResponse }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await perform(req)
        if resp.statusCode == 401 { throw Failure.unauthorized }
        guard (200..<300).contains(resp.statusCode) else { throw Failure.badResponse }
        return try await readEach(parseMessageListIds(data, limit: limit)) { try await fetchSummary(accessToken: accessToken, id: $0) }
    }

    /// Reads the found emails one after the other, each at most twice. `fetch` gives nil for an email that is gone. An
    /// ended sign-in throws, and so does a search of which no email could be read: neither is "nothing found". After two
    /// emails in a row without a connection the rest is not tried: each try can take 15 seconds.
    static func readEach(_ ids: [String], fetch: (String) async throws -> MessageSummary?) async throws -> (found: [MessageSummary], missed: Int) {
        var found: [MessageSummary] = []
        var missed = 0
        var problem: Error?
        var offline = 0
        for (n, id) in ids.enumerated() {
            for last in [false, true] {
                do {
                    if let summary = try await fetch(id) { found.append(summary) }
                    offline = 0
                    break
                } catch Failure.unauthorized {
                    throw Failure.unauthorized
                } catch {
                    guard last else { continue }
                    missed += 1
                    problem = error
                    if case Failure.network = error { offline += 1 } else { offline = 0 }
                }
            }
            if offline == 2 {
                missed += ids.count - n - 1
                break
            }
        }
        if found.isEmpty, let problem { throw problem }
        return (found, missed)
    }

    /// nil: the email was deleted meanwhile.
    private static func fetchSummary(accessToken: String, id: String) async throws -> MessageSummary? {
        guard var comps = URLComponents(string: "\(apiBase)/messages/\(id)") else { throw Failure.badResponse }
        comps.queryItems = [
            URLQueryItem(name: "format", value: "metadata"),
            URLQueryItem(name: "metadataHeaders", value: "From"),
            URLQueryItem(name: "metadataHeaders", value: "Subject"),
            URLQueryItem(name: "metadataHeaders", value: "Date"),
        ]
        guard let url = comps.url else { throw Failure.badResponse }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await perform(req)
        if resp.statusCode == 401 { throw Failure.unauthorized }
        if resp.statusCode == 404 { return nil }
        guard (200..<300).contains(resp.statusCode), let s = parseMessageSummary(data) else {
            throw Failure.badResponse
        }
        return s
    }

    public static func readMessage(accessToken: String, id: String, bodyLimit: Int = maxBodyChars) async throws -> MessageDetail {
        let safeId = id.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !safeId.isEmpty, let url = URL(string: "\(apiBase)/messages/\(safeId)?format=full") else {
            throw Failure.badResponse
        }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await perform(req)
        if resp.statusCode == 401 { throw Failure.unauthorized }
        guard (200..<300).contains(resp.statusCode), let detail = parseMessageDetail(data, bodyLimit: bodyLimit) else {
            throw Failure.badResponse
        }
        return detail
    }

    private static func perform(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw Failure.badResponse }
            return (data, http)
        } catch let f as Failure {
            throw f
        } catch {
            throw Failure.network(error.localizedDescription)
        }
    }
}
