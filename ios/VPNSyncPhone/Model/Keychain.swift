// The Keychain: each server's private key, the Lightsail key and the API tokens of Hetzner, DigitalOcean and Vultr.
import Foundation
import Security

/// Private keys live in the Keychain, readable only on this device while it's unlocked.
enum Keychain {
    private static let service = "local.vpnsync.phone.key"

    static func setKey(_ pem: String, for server: String) throws {
        deleteKey(for: server)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: server, kSecValueData as String: Data(pem.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let st = SecItemAdd(q as CFDictionary, nil)
        guard st == errSecSuccess else { throw StoreError.failed(String(localized: "Couldn't save the key for \(server) (\(st)).")) }
    }

    static func key(for server: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: server, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private static let awsService = "local.vpnsync.phone.aws"

    static func setAWS(_ k: AWSKey) throws {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: awsService,
                                   kSecAttrAccount as String: "lightsail"]
        SecItemDelete(base as CFDictionary)
        var q = base
        q[kSecValueData as String] = try JSONEncoder().encode(k)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let st = SecItemAdd(q as CFDictionary, nil)
        guard st == errSecSuccess else { throw StoreError.failed(String(localized: "Couldn't save the Lightsail key (\(st)).")) }
    }

    static func aws() -> AWSKey? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: awsService,
                                kSecAttrAccount as String: "lightsail", kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(AWSKey.self, from: d)
    }

    static func deleteAWS() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: awsService,
                                kSecAttrAccount as String: "lightsail"]
        SecItemDelete(q as CFDictionary)
    }

    // One API token per provider (account: the provider's name). It is never logged or shown.
    private static let cloudService = "local.vpnsync.phone.cloud"

    static func setToken(_ token: String, for p: CloudProvider) throws {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: cloudService,
                                   kSecAttrAccount as String: p.rawValue]
        SecItemDelete(base as CFDictionary)
        var q = base
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let st = SecItemAdd(q as CFDictionary, nil)
        guard st == errSecSuccess else { throw StoreError.failed(String(localized: "Couldn't save the \(p.label) token (\(st)).")) }
    }

    static func token(for p: CloudProvider) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: cloudService,
                                kSecAttrAccount as String: p.rawValue, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func deleteToken(for p: CloudProvider) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: cloudService,
                                kSecAttrAccount as String: p.rawValue]
        SecItemDelete(q as CFDictionary)
    }

    static func deleteKey(for server: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: server]
        SecItemDelete(q as CFDictionary)
    }
}
