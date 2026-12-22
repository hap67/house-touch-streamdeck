import Foundation
import Security
import IndigoHomeCore

/// The API key in this Mac's login keychain, under the plugin's own name: never the House Touch app's item, which this
/// neither reads nor changes. (The app's kind of keychain needs an app with a provisioning profile.) macOS lets only a
/// program with the same signature read it without asking, and an update signed the same way counts as the same program.
public enum PluginKeychain {
    static let service = "House Touch for Stream Deck"
    private static let account = "Indigo API key"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    @MainActor public static let place = APIKeyPlace(read: read, save: save, isReadable: { !isLocked })

    /// No questions on screen from a program without a window: a key that can't be read without asking is typed again.
    public static func neverAsk() { SecKeychainSetUserInteractionAllowed(false) }

    /// The login keychain is locked: nothing can be read or saved, and nothing may be concluded from that.
    static var isLocked: Bool {
        var keychain: SecKeychain?
        var status = SecKeychainStatus()
        guard SecKeychainCopyDefault(&keychain) == errSecSuccess, SecKeychainGetStatus(keychain, &status) == errSecSuccess else { return false }
        return status & UInt32(kSecUnlockStateStatus) == 0
    }

    static func read() -> String? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String) -> OSStatus {
        if key.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecItemNotFound ? errSecSuccess : status
        }
        let value = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status != errSecSuccess {
            // Only locked: the saved key stays as it is.
            if status != errSecItemNotFound, isLocked { return status }
            // Not there, or left by a copy signed another way, whose item this one can't change: replaced.
            if status != errSecItemNotFound { SecItemDelete(query as CFDictionary) }
            var item = query
            item.merge(value) { _, new in new }
            item[kSecAttrLabel as String] = service
            status = SecItemAdd(item as CFDictionary, nil)
        }
        return status
    }
}
