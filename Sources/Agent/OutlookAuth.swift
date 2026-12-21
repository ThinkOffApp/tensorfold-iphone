import AuthenticationServices
import Foundation
import Security
import UIKit

/// Keychain-only storage and ASWebAuthenticationSession PKCE OAuth flow for read-only Microsoft Outlook
/// (Mail + Calendar via Microsoft Graph). Tokens stay on this device (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`);
/// no server sees them.
enum OutlookKeychain {
    private static let service = "app.localfrontier.outlook"
    private static let accessKey = "access_token"
    private static let refreshKey = "refresh_token"
    private static let expiresKey = "expires_at"
    private static let emailKey = "email"
    private static let clientIdKey = "oauth_client_id"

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

    /// The app's own Microsoft Entra Client ID from Info.plist (`OUTLOOK_OAUTH_CLIENT_ID`), set at build time; "" when none.
    private static var plistClientId: String {
        ((Bundle.main.object(forInfoDictionaryKey: "OUTLOOK_OAUTH_CLIENT_ID") as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when the build carries the app's client ID, so nobody has to type one.
    static var builtInClientId: Bool { !plistClientId.isEmpty }

    /// The built-in OAuth Client ID, else one saved from the Outlook sheet (builds without a built-in one).
    static var clientId: String {
        if builtInClientId { return plistClientId }
        if let saved = read(clientIdKey), !saved.isEmpty { return saved }
        return ""
    }

    static func saveClientId(_ id: String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { delete(clientIdKey) } else { write(trimmed, account: clientIdKey) }
    }

    static func saveTokens(_ response: OutlookCore.TokenResponse, email: String?) {
        write(response.accessToken, account: accessKey)
        if let rt = response.refreshToken, !rt.isEmpty { write(rt, account: refreshKey) }
        let exp = Date().timeIntervalSince1970 + Double(max(60, response.expiresIn - 60))
        write(String(exp), account: expiresKey)
        if let email, !email.isEmpty { write(email, account: emailKey) }
    }

    /// Bumped on every disconnect. A refresh or sign-in that started before a disconnect must not save its
    /// tokens afterwards, or Outlook would quietly connect again. Read and save under the same lock.
    private static let connectionEpoch = ConnectionEpoch()
    static var currentEpoch: Int { connectionEpoch.current }

    @discardableResult
    static func saveTokens(_ response: OutlookCore.TokenResponse, email: String?, ifEpoch startEpoch: Int) -> Bool {
        connectionEpoch.save(ifCurrent: startEpoch) { saveTokens(response, email: email) }
    }

    static func clearTokensEndingEpoch() {
        connectionEpoch.end { clearTokens() }
    }

    static func clearTokens() {
        delete(accessKey)
        delete(refreshKey)
        delete(expiresKey)
        delete(emailKey)
    }

    static var isAccessTokenFresh: Bool {
        guard let expStr = read(expiresKey), let exp = Double(expStr) else { return false }
        return Date().timeIntervalSince1970 < exp
    }
}

@MainActor
final class OutlookAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = OutlookAuthSession()
    private var activeSession: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }

    /// Runs interactive PKCE OAuth with strictly read-only `Mail.Read Calendars.Read User.Read` scopes
    /// and stores tokens in Keychain.
    func connect(clientId: String) async throws -> String {
        // Noted before the browser opens, so a Disconnect while signing in also wins.
        let startEpoch = OutlookKeychain.currentEpoch
        let trimmed = OutlookKeychain.builtInClientId
            ? OutlookKeychain.clientId
            : clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard OutlookCore.isValidClientId(trimmed) else {
            throw OutlookCore.Failure.invalidClientId
        }
        let verifier = OutlookCore.randomBase64URL(byteCount: 32)
        let challenge = OutlookCore.pkceChallenge(verifier: verifier)
        let state = OutlookCore.randomBase64URL(byteCount: 16)
        guard let authURL = OutlookCore.buildAuthURL(
            clientId: trimmed,
            redirectURI: OutlookCore.redirectURI,
            state: state,
            codeChallenge: challenge
        ) else {
            throw OutlookCore.Failure.invalidClientId
        }

        let callbackURL: URL = try await withCheckedThrowingContinuation { cont in
            let session = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: OutlookCore.redirectScheme
            ) { url, error in
                self.activeSession = nil
                if let url {
                    cont.resume(returning: url)
                } else if let err = error as? ASWebAuthenticationSessionError, err.code == .canceledLogin {
                    cont.resume(throwing: OutlookCore.Failure.cancelled)
                } else {
                    cont.resume(throwing: OutlookCore.Failure.unauthorized)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                cont.resume(throwing: OutlookCore.Failure.badResponse)
            }
        }

        let code: String
        switch OutlookCore.parseCallback(url: callbackURL, expectedState: state) {
        case .success(let c): code = c
        case .failure(let f): throw f
        }

        let tokens = try await OutlookCore.exchangeCode(
            code: code,
            clientId: trimmed,
            redirectURI: OutlookCore.redirectURI,
            codeVerifier: verifier
        )
        let email = (try? await OutlookCore.fetchUserEmail(accessToken: tokens.accessToken)) ?? "Microsoft account"
        if !OutlookKeychain.builtInClientId { OutlookKeychain.saveClientId(trimmed) }
        guard OutlookKeychain.saveTokens(tokens, email: email, ifEpoch: startEpoch) else {
            throw OutlookCore.Failure.unauthorized
        }
        return email
    }

    /// Returns a fresh access token, refreshing via Microsoft's token endpoint if expired.
    nonisolated static func validAccessToken() async throws -> String {
        if let access = OutlookKeychain.accessToken, OutlookKeychain.isAccessTokenFresh {
            return access
        }
        let startEpoch = OutlookKeychain.currentEpoch
        guard let refresh = OutlookKeychain.refreshToken, !refresh.isEmpty else {
            throw OutlookCore.Failure.unauthorized
        }
        let clientId = OutlookKeychain.clientId
        guard OutlookCore.isValidClientId(clientId) else {
            throw OutlookCore.Failure.invalidClientId
        }
        let refreshed = try await OutlookCore.refreshAccessToken(refreshToken: refresh, clientId: clientId)
        // Disconnected while the refresh ran: drop the new tokens instead of connecting again.
        guard OutlookKeychain.saveTokens(refreshed, email: nil, ifEpoch: startEpoch) else {
            throw OutlookCore.Failure.unauthorized
        }
        return refreshed.accessToken
    }

    /// Deletes all local Outlook tokens from this device's Keychain.
    /// Does not call `/me/revokeSignInSessions`, which would sign the user out of all Microsoft apps/browsers.
    func disconnect() async {
        OutlookKeychain.clearTokensEndingEpoch()
    }
}
