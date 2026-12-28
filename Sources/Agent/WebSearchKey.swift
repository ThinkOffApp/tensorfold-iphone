import Foundation
import Security

/// The user's own search keys, one for Brave and one for Tavily, in the iPhone's keychain, readable only on this
/// device while it is unlocked. While one is stored it does every web search; without one see BuiltInSearchStore.
enum WebSearchKey {
    private static let chosenKey = "web_search_service"

    private static func query(_ service: WebSearchService) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.localfrontier.websearch",
         kSecAttrAccount as String: service.rawValue]
    }

    static func load(_ service: WebSearchService) -> String? {
        var q = query(service)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }

    /// The service the user picked, if its key is still there; otherwise the one that has a key.
    static var service: WebSearchService? {
        if let picked = UserDefaults.standard.string(forKey: chosenKey).flatMap(WebSearchService.init(rawValue:)),
           load(picked) != nil { return picked }
        return WebSearchService.allCases.first { load($0) != nil }
    }

    static func choose(_ service: WebSearchService) { UserDefaults.standard.set(service.rawValue, forKey: chosenKey) }

    /// The key the next search uses.
    static func load() -> String? { service.flatMap { load($0) } }

    static var isSet: Bool { service != nil }

    /// There is no key at all. `load` also returns nil while the phone is locked. An unsigned copy in the Simulator has no
    /// keychain, so no key either.
    static var isMissing: Bool {
        WebSearchService.allCases.allSatisfy { [errSecItemNotFound, errSecMissingEntitlement].contains(SecItemCopyMatching(query($0) as CFDictionary, nil)) }
    }

    /// Stores the key with the service it belongs to and picks that service. Returns false when the keychain refused.
    @discardableResult
    static func save(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let service = WebSearchService(key: trimmed)
        remove(service)
        var q = query(service)
        q[kSecValueData as String] = Data(trimmed.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { return false }
        choose(service)
        return true
    }

    static func remove(_ service: WebSearchService) { SecItemDelete(query(service) as CFDictionary) }
}
