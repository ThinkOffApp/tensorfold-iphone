import AuthenticationServices
import Security
import UIKit

enum SlackVault {
    static let client = Bundle.main.object(forInfoDictionaryKey: "SLACK_CLIENT_ID") as? String ?? ""
    private static var key: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:(Bundle.main.bundleIdentifier ?? "LocalFrontier") + ".slack",
         kSecAttrAccount as String:"session"]
    }
    static func read() -> SlackCore.Session? {
        var q = key
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&item) == errSecSuccess, let d = item as? Data else { return nil }
        return try? JSONDecoder().decode(SlackCore.Session.self, from:d)
    }
    /// There is no session at all. `read` also returns nil while the phone is locked.
    static var isMissing: Bool { SecItemCopyMatching(key as CFDictionary, nil) == errSecItemNotFound }
    static func store(_ session: SlackCore.Session) throws {
        let changes: [String:Any] = [kSecValueData as String:try JSONEncoder().encode(session),
            kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let result = SecItemUpdate(key as CFDictionary,changes as CFDictionary)
        if result == errSecItemNotFound {
            guard SecItemAdd(key.merging(changes) { _,v in v } as CFDictionary,nil) == errSecSuccess else { throw SlackCore.Failure.storage }
        } else if result != errSecSuccess { throw SlackCore.Failure.storage }
    }
    static func clear() throws {
        let r = SecItemDelete(key as CFDictionary)
        guard r == errSecSuccess || r == errSecItemNotFound else { throw SlackCore.Failure.storage }
    }
}

private final class SlackTransport: NSObject, URLSessionTaskDelegate {
    static let shared: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.timeoutIntervalForResource = 25
        return URLSession(configuration:c, delegate: SlackTransport(), delegateQueue:nil)
    }()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class SlackConnection: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = SlackConnection()
    private var login: ASWebAuthenticationSession?
    private var working = false
    private var hits: SlackCore.Hits?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }

    private func post(_ method: String, token: String? = nil, form: [String:String] = [:],
                      json: Data? = nil) async throws -> [String:Any] {
        var request = URLRequest(url:URL(string:"https://slack.com/api/" + method)!)
        request.httpMethod = "POST"
        if let token { request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization") }
        if let json {
            request.httpBody = json
            request.setValue("application/json; charset=utf-8",forHTTPHeaderField:"Content-Type")
        } else {
            var c = URLComponents()
            c.queryItems = form.map { URLQueryItem(name:$0.key,value:$0.value) }
            request.httpBody = Data((c.percentEncodedQuery ?? "").replacingOccurrences(of:"+",with:"%2B").utf8)
            request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        }
        let (data,reply) = try await SlackTransport.shared.data(for:request)
        let status = (reply as? HTTPURLResponse)?.statusCode
        if status == 429 { throw SlackCore.Failure.limited }
        guard status == 200, data.count <= 2_000_000,
              let obj = try JSONSerialization.jsonObject(with:data) as? [String:Any] else { throw SlackCore.Failure.offline }
        if obj["ok"] as? Bool != true {
            let name = (obj["error"] as? String ?? "").filter { $0.isASCII && ($0.isLetter || $0 == "_") }.prefix(60)
            EventLog.add("Slack \(method): refused, \(name.isEmpty ? "no reason given" : String(name))")
            switch obj["error"] as? String {
            case "invalid_auth","token_expired","token_revoked","invalid_refresh_token","invalid_grant": throw SlackCore.Failure.auth
            case "ratelimited": throw SlackCore.Failure.limited
            // Only for the sign-in: after a post, the message may have arrived although Slack says this.
            case let reason? where method == "oauth.v2.access" && SlackCore.isSlackTrouble(reason): throw SlackCore.Failure.offline
            case "missing_scope","not_allowed_token_type": throw SlackCore.Failure.scope
            case "channel_not_found","not_in_channel","is_archived","restricted_action": throw SlackCore.Failure.channel
            default: throw SlackCore.Failure.denied
            }
        }
        return obj
    }

    private func exchange(_ form: [String:String], client: String) async throws -> SlackCore.Session {
        let reply = try await post("oauth.v2.access",form: form.merging(["client_id":client]) { _,new in new })
        let next = try SlackCore.session(reply,client:client,refresh:form["refresh_token"] != nil)
        do { try SlackVault.store(next) }
        catch {
            _ = try? await post("auth.revoke",token:next.access)
            throw error
        }
        return next
    }

    func connect() async throws {
        guard Premium.bridgesOpen, !working, SlackVault.read() == nil else { throw SlackCore.Failure.disabled }
        working = true
        defer { working = false; login = nil }
        func nonce() throws -> String {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                throw SlackCore.Failure.callback
            }
            return Data(bytes).base64EncodedString().replacingOccurrences(of:"+",with:"-")
                .replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
        }
        let verifier = try nonce(), state = try nonce()
        let url = try SlackCore.authorization(client:SlackVault.client,state:state,verifier:verifier)
        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url:url,callbackURLScheme:"localfrontier") { url,error in
                if let url { continuation.resume(returning:url) }
                else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                    EventLog.add("Slack sign-in: the page was closed")
                    continuation.resume(throwing:SlackCore.Failure.closed)
                } else {
                    let e = error as NSError?
                    EventLog.add("Slack sign-in: no reply, \(e?.domain ?? "no error") \(e?.code ?? 0)")
                    continuation.resume(throwing:SlackCore.Failure.callback)
                }
            }
            session.presentationContextProvider = self
            login = session
            if !session.start() { continuation.resume(throwing:SlackCore.Failure.callback) }
        }
        EventLog.add("Slack sign-in: reply " + SlackCore.shape(callback))
        if let reason = SlackCore.refusal(callback) { throw SlackCore.Refused(reason:reason) }
        if SlackCore.isStale(callback,state:state) { throw SlackCore.Failure.stale }
        let code = try SlackCore.code(callback,state:state)
        guard Premium.bridgesOpen else { throw SlackCore.Failure.disabled }
        do {
            _ = try await exchange(["code":code,"code_verifier":verifier,"redirect_uri":SlackCore.redirect],client:SlackVault.client)
        } catch {
            EventLog.add("Slack sign-in: token step failed, \((error as? SlackCore.Failure).map { "\($0)" } ?? "\(type(of: error))")")
            throw error
        }
        hits = nil
        await Premium.shared.bridgeConnected()
    }

    /// One refresh at a time: Slack takes each refresh token once, and Disconnect must not be overtaken by one
    /// that still runs (it would store the connection again).
    private var refreshing: Task<SlackCore.Session, Error>?

    private func current() async throws -> SlackCore.Session {
        if let refreshing { return try await refreshing.value }
        guard let s = SlackVault.read() else { throw SlackCore.Failure.auth }
        if s.expires.timeIntervalSinceNow > 90 { return s }
        let task = Task { try await exchange(["grant_type":"refresh_token","refresh_token":s.refresh],client:s.client) }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    func disconnect() async throws -> Bool {
        guard !working else { throw SlackCore.Failure.offline }
        working = true
        defer { working = false }
        hits = nil
        SlackOutbox.shared.clear()
        let s = try? await current()
        try SlackVault.clear()
        guard let s, let response = try? await post("auth.revoke",token:s.access) else { return false }
        return response["revoked"] as? Bool == true
    }

    func clearSearch() { hits = nil }

    /// The sign-in for `send`, renewed when it has run out. Nothing is posted here: when it fails, the message never left
    /// the phone.
    func readyToSend() async throws -> SlackCore.Session {
        guard AgentToolsCore.isEnabled, SlackVault.read() != nil else { throw SlackCore.Failure.disabled }
        return try await current()
    }

    /// Sends one message as the user. Only called for a message confirmed on the card, never by the model directly.
    func send(channel: String, text: String, as s: SlackCore.Session) async throws {
        // Slack may have been disconnected while the sign-in was renewed.
        guard AgentToolsCore.isEnabled, SlackVault.read() != nil, Premium.bridgesOpen else { throw SlackCore.Failure.disabled }
        _ = try await post("chat.postMessage",token:s.access,json:try SlackCore.sendBody(channel:channel,text:text))
        EventLog.add("Slack send: sent")
    }

    func run(_ call: AgentToolsCore.Call) async -> AgentToolsCore.ToolOutcome {
        guard !working, AgentToolsCore.isEnabled, SlackVault.read() != nil, Premium.openOrAsk() else {
            return .refused(SlackCore.Failure.disabled.rawValue)
        }
        working = true
        defer { working = false }
        do {
            if call.name == "slack_read" {
                guard let hits else { throw SlackCore.Failure.expired }
                return .init(forModel:try hits.read(call.args["id"] ?? ""),shown:"Read a Slack message",needsAnswer:true)
            }
            // slack_send is not run here: iOSAgentRunner.slackSend shows the Send card.
            guard call.name == "slack_search" else { throw SlackCore.Failure.denied }
            hits = nil
            let body = try SlackCore.searchBody(call.args["query"] ?? "")
            let s = try await current()
            let reply = try await post("assistant.search.context",token:s.access,json:body)
            guard Premium.bridgesOpen, AgentToolsCore.isEnabled else { throw SlackCore.Failure.disabled }
            let matches: SlackCore.Hits
            do { matches = try SlackCore.Hits(reply) } catch {
                // Key names only, never content: says whether Slack answered in a shape this app doesn't read.
                let results = (reply["results"] as? [String:Any]).map { $0.keys.sorted().joined(separator:",") } ?? "none"
                EventLog.add("Slack search: reply not read, keys \(reply.keys.sorted().joined(separator:",")), results \(results)")
                throw error
            }
            EventLog.add("Slack search: \(matches.count) results")
            hits = matches
            return .init(forModel:matches.summary,shown:"Searched Slack",needsAnswer:true)
        } catch { return .refused(((error as? SlackCore.Failure) ?? .offline).rawValue) }
    }
}
