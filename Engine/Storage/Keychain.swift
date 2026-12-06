import Foundation
import Security

/// The API key lives here and is never written to UserDefaults or the log.
struct Keychain: Sendable {
    let service: String

    init(service: String = "\(Bundle.main.bundleIdentifier ?? "com.dacbreakpoint.fastculli").immich") {
        self.service = service
    }

    private func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func set(_ value: String?, account: String) {
        guard let value, !value.isEmpty else {
            SecItemDelete(query(account) as CFDictionary)
            return
        }
        let data = Data(value.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query(account)
            insert.merge(attributes) { current, _ in current }
            SecItemAdd(insert as CFDictionary, nil)
        }
    }

    func get(account: String) -> String? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Show that a key exists without showing the key.
    static func mask(_ key: String) -> String {
        guard key.count > 4 else { return String(repeating: "•", count: max(key.count, 4)) }
        return String(repeating: "•", count: 8) + key.suffix(4)
    }
}
