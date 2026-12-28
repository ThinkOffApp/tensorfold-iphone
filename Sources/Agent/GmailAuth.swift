import AuthenticationServices
import Foundation
import Security
import UIKit

/// Keychain-only storage and ASWebAuthenticationSession PKCE OAuth flow for the one read-only Google connection:
/// Gmail, Google Calendar and Google Drive share one token, and the scopes Google granted are kept beside it.
/// (The names stay Gmail's: the Keychain items are the ones Gmail saved before Calendar and Drive.)
/// Tokens stay on this device (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`); no server sees them.
enum GmailKeychain {
    private static let service = "app.localfrontier.gmail"
    private static let accessKey = "access_token"
    private static let refreshKey = "refresh_token"
    private static let expiresKey = "expires_at"
    private static let emailKey = "email"
    private static let clientIdKey = "oauth_client_id"
    /// The scopes the token holds, space-separated (GoogleScopes). Missing in tokens saved when only Gmail existed.
    private static let scopesKey = "scopes"

    private static func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func read(_ account: String) -> String? {
        var q = baseQuery(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data,
              let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }

    @discardableResult
    private static func write(_ value: String, account: String) -> Bool {
        SecItemDelete(baseQuery(account) as CFDictionary)
        var q = baseQuery(account)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    private static func delete(_ account: String) {
        SecItemDelete(baseQuery(account) as CFDictionary)
    }

    static var isConnected: Bool { read(refreshKey) != nil || read(accessKey) != nil }
    static var email: String? { read(emailKey) }
    static var accessToken: String? { read(accessKey) }
    static var refreshToken: String? { read(refreshKey) }

    static var grantedScopes: Set<String> { GoogleScopes.granted(saved: read(scopesKey), hasToken: isConnected) }

    /// This service's scope is granted on the connected Google account.
    static func has(_ service: GoogleService) -> Bool { grantedScopes.contains(service.scope) }

    /// The model is offered this service's tools: connected. After the free day the call opens the Premium screen
    /// (Premium.openOrAsk in the runner), so asking for it is what asks to subscribe.
    static func offered(_ service: GoogleService) -> Bool { has(service) }

    /// The app's own OAuth Client ID from Info.plist (`GMAIL_OAUTH_CLIENT_ID`), set at build time; "" when none.
    private static var plistClientId: String {
        ((Bundle.main.object(forInfoDictionaryKey: "GMAIL_OAUTH_CLIENT_ID") as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when the build carries the app's client ID, so nobody has to type one.
    static var builtInClientId: Bool { !plistClientId.isEmpty }

    /// The built-in OAuth Client ID, else one saved from the Gmail sheet (builds without a built-in one).
    static var clientId: String {
        if builtInClientId { return plistClientId }
        if let saved = read(clientIdKey), !saved.isEmpty { return saved }
        return ""
    }

    static func saveClientId(_ id: String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { delete(clientIdKey) } else { write(trimmed, account: clientIdKey) }
    }

    /// `scopes`: what the connection holds after a sign-in; nil keeps the saved ones unless Google sent a list
    /// with this token (a refresh does).
    static func saveTokens(_ response: GmailCore.TokenResponse, email: String?, scopes: Set<String>? = nil) {
        write(response.accessToken, account: accessKey)
        let given = scopes ?? GoogleScopes.parse(response.scope)
        if !given.isEmpty { write(GoogleScopes.join(given), account: scopesKey) }
        if let rt = response.refreshToken, !rt.isEmpty { write(rt, account: refreshKey) }
        let exp = Date().timeIntervalSince1970 + Double(max(60, response.expiresIn - 60))
        write(String(exp), account: expiresKey)
        if let email, !email.isEmpty { write(email, account: emailKey) }
    }

    /// Bumped on every disconnect. A refresh or sign-in that started before a disconnect must not save its tokens
    /// afterwards, or Google would quietly connect again. Read and save under the same lock.
    private static let connectionEpoch = ConnectionEpoch()
    static var currentEpoch: Int { connectionEpoch.current }

    static func saveTokens(_ response: GmailCore.TokenResponse, email: String?, scopes: Set<String>? = nil, ifEpoch startEpoch: Int) -> Bool {
        connectionEpoch.save(ifCurrent: startEpoch) { saveTokens(response, email: email, scopes: scopes) }
    }

    static func clearTokensEndingEpoch() {
        connectionEpoch.end { clearTokens() }
    }

    static func clearTokens() {
        delete(accessKey)
        delete(refreshKey)
        delete(expiresKey)
        delete(emailKey)
        delete(scopesKey)
    }

    static var isAccessTokenFresh: Bool {
        guard let expStr = read(expiresKey), let exp = Double(expStr) else { return false }
        return Date().timeIntervalSince1970 < exp
    }
}

@MainActor
final class GmailAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GmailAuthSession()
    private var activeSession: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }

    /// Runs interactive PKCE OAuth for the read-only scopes of these services (gmail.readonly, calendar.readonly,
    /// drive.readonly) in one sign-in, added to the Google account already connected (include_granted_scopes,
    /// login_hint), and stores the token and the granted scopes in the Keychain. Google's page lets the user untick
    /// any of them: the ones left ticked connect, and it fails only when none of the asked ones was granted.
    func connect(clientId: String, services: [GoogleService] = [.gmail]) async throws -> String {
        // Noted before the browser opens, so a Disconnect while signing in also wins.
        let startEpoch = GmailKeychain.currentEpoch
        let asked = GoogleService.allCases.filter(services.contains)
        guard !asked.isEmpty else { throw GmailCore.Failure.invalidClientId }
        let trimmed = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let scheme = GmailCore.reversedClientScheme(clientId: trimmed) else {
            throw GmailCore.Failure.invalidClientId
        }
        let redirectURI = "\(scheme):/oauth2redirect"
        let verifier = GmailCore.randomBase64URL(byteCount: 32)
        let challenge = GmailCore.pkceChallenge(verifier: verifier)
        let state = GmailCore.randomBase64URL(byteCount: 16)
        guard let authURL = GmailCore.buildAuthURL(
            clientId: trimmed,
            redirectURI: redirectURI,
            state: state,
            codeChallenge: challenge,
            scope: GoogleScopes.request(asked),
            loginHint: GmailKeychain.email
        ) else {
            throw GmailCore.Failure.invalidClientId
        }

        let callbackURL: URL = try await withCheckedThrowingContinuation { cont in
            let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: scheme) { [weak self] url, err in
                self?.activeSession = nil
                if let url {
                    cont.resume(returning: url)
                } else if let err = err as? ASWebAuthenticationSessionError, err.code == .canceledLogin {
                    cont.resume(throwing: GmailCore.Failure.authCancelled)
                } else {
                    cont.resume(throwing: GmailCore.Failure.oauthError(err?.localizedDescription ?? "sign-in failed"))
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                cont.resume(throwing: GmailCore.Failure.oauthError("could not start browser sign-in"))
            }
        }

        let code = try GmailCore.parseCallbackURL(callbackURL, expectedState: state).get()
        let tokens = try await GmailCore.exchangeCode(
            clientId: trimmed,
            code: code,
            codeVerifier: verifier,
            redirectURI: redirectURI
        )
        // Google's screen lets the user untick the permission: then nothing changes here.
        let scopes = GoogleScopes.afterGrant(response: tokens.scope, previous: GmailKeychain.grantedScopes,
                                             requested: Set(asked.map(\.scope)))
        guard let service = asked.first(where: { scopes.contains($0.scope) }) else {
            throw GmailCore.Failure.notGranted(GoogleScopes.names(asked))
        }
        let fetched = try? await Self.accountEmail(service, accessToken: tokens.accessToken)
        let before = GmailKeychain.email, oldRefresh = GmailKeychain.refreshToken
        // Disconnected, and perhaps connected again, while this sign-in ran: it is out of date, so it changes nothing.
        // Its own grant goes, unless the connection there now may be the same account: Google would end that one too.
        guard GmailKeychain.currentEpoch == startEpoch else {
            var other = false
            if let fetched, let before, before.contains("@") { other = fetched.caseInsensitiveCompare(before) != .orderedSame }
            if oldRefresh == nil || other { await GmailCore.revokeToken(tokens.refreshToken ?? tokens.accessToken) }
            throw GmailCore.Failure.authCancelled
        }
        let email = fetched ?? before ?? "Google account"
        guard GmailKeychain.saveTokens(tokens, email: email, scopes: scopes, ifEpoch: startEpoch) else {
            throw GmailCore.Failure.authCancelled
        }
        GmailKeychain.saveClientId(trimmed)
        // Another account than the one connected before: its token would stay valid at Google, unused, so it goes.
        if let fetched, let before, before.contains("@"), fetched.caseInsensitiveCompare(before) != .orderedSame,
           let oldRefresh, oldRefresh != tokens.refreshToken {
            await GmailCore.revokeToken(oldRefresh)
        }
        return email
    }

    /// The account's address, read with the scope just granted (each API has its own way to say it).
    private static func accountEmail(_ service: GoogleService, accessToken: String) async throws -> String {
        switch service {
        case .gmail: return try await GmailCore.fetchProfileEmail(accessToken: accessToken)
        case .calendar: return try await CalendarCore.fetchAccountEmail(accessToken: accessToken)
        case .drive: return try await DriveCore.fetchAccountEmail(accessToken: accessToken)
        }
    }

    /// A fresh access token for a Calendar or Drive call, with that service's own failures.
    static func accessToken(for service: GoogleService) async throws -> String {
        guard GmailKeychain.has(service) else { throw GoogleFailure.notConnected(service) }
        do {
            return try await validAccessToken()
        } catch GmailCore.Failure.notConnected {
            throw GoogleFailure.notConnected(service)
        } catch GmailCore.Failure.network {
            throw GoogleFailure.network(service)
        } catch {
            throw GoogleFailure.unauthorized(service)
        }
    }

    /// Ends the whole Google connection: Google cannot take back one scope of a grant, so revoking the token ends
    /// Gmail, Calendar and Drive together (the sheet says so before).
    func disconnect() async {
        let tokenToRevoke = GmailKeychain.refreshToken ?? GmailKeychain.accessToken
        GmailKeychain.clearTokensEndingEpoch()
        if let t = tokenToRevoke {
            await GmailCore.revokeToken(t)
        }
    }

    /// Returns a fresh access token, refreshing via Keychain refresh_token if expired.
    static func validAccessToken() async throws -> String {
        if let token = GmailKeychain.accessToken, GmailKeychain.isAccessTokenFresh {
            return token
        }
        guard let rt = GmailKeychain.refreshToken, !GmailKeychain.clientId.isEmpty else {
            throw GmailCore.Failure.notConnected
        }
        let startEpoch = GmailKeychain.currentEpoch
        let refreshed = try await GmailCore.refreshAccessToken(clientId: GmailKeychain.clientId, refreshToken: rt)
        // Disconnected or another account connected while the refresh ran: its token is not for this connection.
        guard GmailKeychain.refreshToken == rt, GmailKeychain.saveTokens(refreshed, email: nil, ifEpoch: startEpoch) else {
            throw GmailCore.Failure.notConnected
        }
        return refreshed.accessToken
    }
}
