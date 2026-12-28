import Foundation
import Security

/// Session cookie z claude.ai je tajomstvo – drží sa iba v Keychaine, nikdy v UserDefaults ani v snapshot.json.
enum Keychain {
    private static let service = "sk.bart.claudecost"
    private static let account = "claude.ai-sessionKey"

    /// Hodnota sa z Keychainu číta iba raz za beh appky. Každé čítanie môže vyvolať systémový dialóg
    /// (napr. po novom builde z Xcode), preto ho nechceme pri každej obnove limitov.
    private static var loaded = false
    private static var cache: String?

    static func load() -> String? {
        if loaded { return cache }
        cache = readFromKeychain()
        loaded = true
        return cache
    }

    /// Cookie zmenil iný proces (rozšírenie v prehliadači), pri ďalšom čítaní sa načíta nanovo.
    static func invalidateCache() {
        cache = nil
        loaded = false
    }

    private static func readFromKeychain() -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    @discardableResult
    static func save(_ value: String) -> Bool {
        delete()
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(value.utf8),
        ]
        let ok = SecItemAdd(q as CFDictionary, nil) == errSecSuccess
        cache = value
        loaded = true
        return ok
    }

    static func delete() {
        cache = nil
        loaded = true
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(q as CFDictionary)
    }
}
