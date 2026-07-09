import Foundation
import Security

/// Keychain-segéd App Group-os megosztással (iOS: fő app ↔ billentyűzet).
///
/// macOS-en az App Groups capability OPCIONÁLIS: ha az access group-os
/// művelet errSecMissingEntitlement (-34018) hibával elhasal, a kód
/// automatikusan access group nélkül próbálkozik újra. iOS-en viszont a
/// megosztáshoz (párosítási kód, API-kulcs) az App Groups kötelező.
struct KeychainHelper {
    /// FIGYELEM: egyezzen a TalkodeSettings.appGroup-pal és az entitlementekkel
    static let accessGroup = "group.com.istvan.Talkode"

    private static func baseQuery(for key: String, useAccessGroup: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.istvan.Talkode",
            kSecAttrAccount as String: key,
            // macOS-en az App Group-alapú access grouphoz kötelező
            kSecUseDataProtectionKeychain as String: true
        ]
        if useAccessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    // MARK: Mentés

    @discardableResult
    static func save(key: String, data: String) -> Bool {
        guard let value = data.data(using: .utf8) else { return false }
        if save(key: key, value: value, useAccessGroup: true) { return true }
        // Fallback: Mac App Groups nélkül (-34018) → sima app-keychain
        return save(key: key, value: value, useAccessGroup: false)
    }

    private static func save(key: String, value: Data, useAccessGroup: Bool) -> Bool {
        var query = baseQuery(for: key, useAccessGroup: useAccessGroup)
        let update: [String: Any] = [kSecValueData as String: value]

        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecValueData as String] = value
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(query as CFDictionary, nil)
        }
        if status != errSecSuccess {
            if status != errSecMissingEntitlement {
                print("⚠️ Keychain mentési hiba (\(key)): \(status)")
            }
            return false
        }
        return true
    }

    // MARK: Olvasás

    static func load(key: String) -> String? {
        if let value = load(key: key, useAccessGroup: true) { return value }
        return load(key: key, useAccessGroup: false)
    }

    private static func load(key: String, useAccessGroup: Bool) -> String? {
        var query = baseQuery(for: key, useAccessGroup: useAccessGroup)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: Törlés

    @discardableResult
    static func delete(key: String) -> Bool {
        let withGroup = SecItemDelete(baseQuery(for: key, useAccessGroup: true) as CFDictionary)
        let withoutGroup = SecItemDelete(baseQuery(for: key, useAccessGroup: false) as CFDictionary)
        return [withGroup, withoutGroup].contains { $0 == errSecSuccess || $0 == errSecItemNotFound }
    }
}
