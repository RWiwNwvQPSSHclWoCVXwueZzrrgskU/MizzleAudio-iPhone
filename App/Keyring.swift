import Foundation
import Security

/// The pairing with the Mac, kept in the iPhone's keychain. It never leaves this iPhone.
enum Keyring {
    private static let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                              kSecAttrService as String: "Mizzle Remote", kSecAttrAccount as String: "Mac"]
    static func load() -> SavedMac? {
        var found: CFTypeRef?
        let ask = item.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(SavedMac.self, from: data)
    }
    static func save(_ mac: SavedMac) -> Bool {
        guard let data = try? JSONEncoder().encode(mac) else { return false }
        clear()
        let new = item.merging([kSecValueData as String: data,
                                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 }
        return SecItemAdd(new as CFDictionary, nil) == errSecSuccess
    }
    static func clear() { SecItemDelete(item as CFDictionary) }
}
