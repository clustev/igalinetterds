import Foundation
import Security

enum CredentialStoreError: LocalizedError {
    case keychainStatus(OSStatus)
    case invalidUTF8

    var errorDescription: String? {
        switch self {
        case .keychainStatus(let status):
            let detail = SecCopyErrorMessageString(status, nil) as String? ?? "Код \(status)"
            return "Связка ключей macOS: \(detail)"
        case .invalidUTF8:
            return "Пароль в Связке ключей не удалось прочитать как текст."
        }
    }
}

struct CredentialStore {
    private let service: String

    init(service: String = Bundle.main.bundleIdentifier ?? "local.rds-shadow-mac") {
        self.service = service
    }

    func password(for serverID: UUID) throws -> String? {
        var query = baseQuery(for: serverID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw CredentialStoreError.keychainStatus(status) }
        guard let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw CredentialStoreError.invalidUTF8
        }
        return value
    }

    func save(password: String, for serverID: UUID) throws {
        let data = Data(password.utf8)
        let query = baseQuery(for: serverID)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw CredentialStoreError.keychainStatus(updateStatus)
        }

        var addQuery = query
        attributes.forEach { addQuery[$0.key] = $0.value }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw CredentialStoreError.keychainStatus(addStatus) }
    }

    func deletePassword(for serverID: UUID) throws {
        let status = SecItemDelete(baseQuery(for: serverID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CredentialStoreError.keychainStatus(status)
        }
    }

    private func baseQuery(for serverID: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: serverID.uuidString
        ]
    }
}
