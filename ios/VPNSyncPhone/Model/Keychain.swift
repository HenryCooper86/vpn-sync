// The Keychain: each server's private key, the Lightsail key and the API tokens of Hetzner, DigitalOcean and Vultr (and the key pairs of Tencent, Alibaba and Huawei, each as one string "KEYID:SECRET").
import Foundation
import Security

/// Private keys live in the Keychain, readable only on this device while it's unlocked.
enum Keychain {
    private static let service = "local.vpnsync.phone.key"

    /// Atomically updates an existing Keychain item in place, or inserts it when absent.
    private static func save(service: String, account: String, data: Data) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updated = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if updated != errSecItemNotFound { return updated }
        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(insert as CFDictionary, nil)
    }

    static func setKey(_ pem: String, for server: String) throws {
        let st = save(service: service, account: server, data: Data(pem.utf8))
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
        let st = save(service: awsService, account: "lightsail", data: try JSONEncoder().encode(k))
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
        let st = save(service: cloudService, account: p.rawValue, data: Data(token.utf8))
        guard st == errSecSuccess else { throw StoreError.failed(p.isKeyed ? String(localized: "Couldn't save the \(p.label) key (\(st)).") : String(localized: "Couldn't save the \(p.label) token (\(st)).")) }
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
