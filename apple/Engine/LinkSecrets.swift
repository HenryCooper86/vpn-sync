// The app's own copy of a device's profile, one for each server, in its Keychain: what it connects with again without asking
// the server. (What the system connects with while the app is closed is ProfileKeeper's.) Only in builds with VPNSYNC_TUNNEL.
import Foundation
import Security

struct LinkKeychain: LinkSecrets {
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.vpnsync.this", kSecAttrAccount as String: account]
    }

    func get(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    func set(_ profile: String, for account: String) throws {
        var what: [String: Any] = [kSecValueData as String: Data(profile.utf8)]
        #if os(iOS)
        what[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        var st = SecItemUpdate(query(account) as CFDictionary, what as CFDictionary)
        if st == errSecItemNotFound { st = SecItemAdd(query(account).merging(what) { $1 } as CFDictionary, nil) }
        guard st == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(st)) }
    }

    func remove(_ account: String) { SecItemDelete(query(account) as CFDictionary) }
}
