import Foundation
import Security

/// Abstraction for secure host credential storage. Credentials remain in host Keychain
/// and are never copied into workspaces, recipes, checkpoints, logs, or guest environments.
public protocol KeychainVault: Sendable {
    func setSecret(_ data: Data, service: String, account: String) throws
    func getSecret(service: String, account: String) throws -> Data?
    func deleteSecret(service: String, account: String) throws
}

extension KeychainVault {
    /// Stores a UTF-8 string secret under `(service, account)`.
    public func setSecretString(_ value: String, service: String, account: String) throws {
        guard let data = value.data(using: .utf8) else {
            throw RivetCoreError.keychainEncodingError(account: account)
        }
        try setSecret(data, service: service, account: account)
    }

    /// Reads a UTF-8 string secret under `(service, account)`, or `nil` if absent.
    public func getSecretString(service: String, account: String) throws -> String? {
        guard let data = try getSecret(service: service, account: account) else {
            return nil
        }
        guard let string = String(data: data, encoding: .utf8) else {
            throw RivetCoreError.keychainEncodingError(account: account)
        }
        return string
    }
}

/// Production Apple Security-framework Keychain vault scoped to this device after first unlock.
public struct SystemKeychainVault: KeychainVault {
    public let accessGroup: String?

    public init(accessGroup: String? = nil) {
        self.accessGroup = accessGroup
    }

    public func setSecret(_ data: Data, service: String, account: String) throws {
        var addQuery = baseQuery(service: service, account: account)
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }

        if addStatus == errSecDuplicateItem {
            let matchQuery = baseQuery(service: service, account: account)
            let updates: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updates as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw RivetCoreError.keychainError(operation: "update", status: updateStatus)
            }
            return
        }

        throw RivetCoreError.keychainError(operation: "add", status: addStatus)
    }

    public func getSecret(service: String, account: String) throws -> Data? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw RivetCoreError.keychainError(operation: "get", status: status)
        }
        return item as? Data
    }

    public func deleteSecret(service: String, account: String) throws {
        let query = baseQuery(service: service, account: account)
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            return
        }
        throw RivetCoreError.keychainError(operation: "delete", status: status)
    }

    private func baseQuery(service: String, account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}

/// Thread-safe in-memory `KeychainVault` for deterministic unit tests without Keychain UI prompts.
public final class InMemoryKeychainVault: KeychainVault, @unchecked Sendable {
    private struct Key: Hashable {
        let service: String
        let account: String
    }

    private let lock = NSLock()
    private var storage: [Key: Data] = [:]

    public init() {}

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage.count
    }

    public func setSecret(_ data: Data, service: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage[Key(service: service, account: account)] = data
    }

    public func getSecret(service: String, account: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storage[Key(service: service, account: account)]
    }

    public func deleteSecret(service: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: Key(service: service, account: account))
    }
}
