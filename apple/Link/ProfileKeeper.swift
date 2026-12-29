// Where the tunnel's profile is kept, so that the system can connect without the app: after a restart, or by a rule.
//   iPhone: in a keychain group that the app and the extension share. The app writes it, the extension reads it.
//   Mac: in the System keychain. The extension runs outside the person's session and can't read theirs, so the app hands
//        it the profile when it starts it, and the extension keeps it. (Never tried: it needs a signed extension.)
import Foundation
import Security

struct ProfileKeeper {
    /// The shared keychain group (iPhone).
    var group: String?

    private static let service = "local.vpnsync.tunnel"

    func keep(_ profile: String, id: String) throws {
        // (after a restart the phone's keychain opens when it's unlocked the first time: the tunnel may come up from then on)
        var what: [String: Any] = [kSecValueData as String: Data(profile.utf8)]
        #if os(iOS)
        what[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        var st = SecItemUpdate(try query(id, finding: true) as CFDictionary, what as CFDictionary)
        if st == errSecItemNotFound { st = SecItemAdd(try query(id, finding: false).merging(what) { $1 } as CFDictionary, nil) }
        guard st == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(st)) }
    }

    /// nil: there is none, or it can't be read now.
    func read(id: String) -> String? {
        guard var q = try? query(id, finding: true) else { return nil }
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    #if os(macOS)
    /// (only the one: the System keychain is every person's on this Mac, and another's app may have its own in there)
    func forget(id: String) throws { try delete(try query(id, finding: true)) }
    #else
    /// Whatever it was kept under: what is in an iPhone's keychain stays when the app is deleted, and installed again it has another id.
    func forgetAll() throws {
        var q = try query("", finding: true)
        q[kSecAttrAccount as String] = nil
        try delete(q)
    }
    #endif

    private func delete(_ q: [String: Any]) throws {
        let st = SecItemDelete(q as CFDictionary)
        guard st == errSecSuccess || st == errSecItemNotFound else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(st)) }
    }

    private func query(_ id: String, finding: Bool) throws -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: id]
        #if os(macOS)
        // (a program outside a person's session has only the keychains that are files, and there is no newer way to name one)
        var system: SecKeychain?
        let st = SecKeychainCopyDomainDefault(.system, &system)
        guard st == errSecSuccess, let system else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(st)) }
        if finding { q[kSecMatchSearchList as String] = [system] } else { q[kSecUseKeychain as String] = system }
        #else
        if let group { q[kSecAttrAccessGroup as String] = group }
        #endif
        return q
    }
}
