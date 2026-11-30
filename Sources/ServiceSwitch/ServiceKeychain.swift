import Foundation
import Security

enum ServiceKeychain {
    private static func query(_ id: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.serviceswitch.app.service",
            kSecAttrAccount as String: id.uuidString
        ]
    }

    static func get(_ id: UUID) throws -> String {
        guard let secret = try getIfPresent(id) else { throw KeychainError() }
        return secret
    }

    static func getIfPresent(_ id: UUID) throws -> String? {
        var request = query(id)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data, let secret = String(data: data, encoding: .utf8) else {
            throw KeychainError()
        }
        return secret
    }

    static func set(_ secret: String, for id: UUID) throws {
        let identity = query(id)
        let value = [kSecValueData as String: Data(secret.utf8)]
        let status = SecItemUpdate(identity as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            try check(SecItemAdd(identity.merging(value) { _, new in new } as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    static func remove(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw KeychainError() }
    }

    private struct KeychainError: LocalizedError {
        var errorDescription: String? { L10n.text("The service credential could not be accessed in Keychain.") }
    }
}
