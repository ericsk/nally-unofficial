import Foundation
import Security

@objc(YLKeychain)
@objcMembers
public class YLKeychain: NSObject {

    public enum KeychainError: LocalizedError, Equatable, Sendable {
        case emptyService
        case emptyAccount
        case invalidPasswordEncoding
        case unexpectedStatus(OSStatus)

        public var errorDescription: String? {
            switch self {
            case .emptyService:
                return "Keychain service must not be empty."
            case .emptyAccount:
                return "Keychain account must not be empty."
            case .invalidPasswordEncoding:
                return "Invalid UTF-8 password encoding."
            case .unexpectedStatus(let status):
                if let message = SecCopyErrorMessageString(status, nil) as String? {
                    return "Keychain operation failed (\(status)): \(message)"
                }
                return "Keychain operation failed with status: \(status)"
            }
        }
    }

    public static func accountNames(forService service: String) -> [String] {
        guard !service.isEmpty else { return [] }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            return []
        }

        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    public static func accounts(forService service: String) -> [[String: Any]]? {
        let names = accountNames(forService: service)
        guard !names.isEmpty else { return nil }
        // Preserve SSKeychain-compatible output format ("acct" -> account)
        return names.map { ["acct": $0] }
    }

    public static func password(forService service: String, account: String) -> String? {
        guard !service.isEmpty, !account.isEmpty else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecSuccess, let data = result as? Data {
            return String(data: data, encoding: .utf8)
        }

        return nil
    }

    public static func setPassword(_ password: String, forService service: String, account: String) throws {
        guard !service.isEmpty else {
            throw KeychainError.emptyService
        }
        guard !account.isEmpty else {
            throw KeychainError.emptyAccount
        }
        guard let data = password.data(using: .utf8) else {
            throw KeychainError.invalidPasswordEncoding
        }

        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        // Atomically update existing item in place so the old credential is never lost on failure
        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }

        if updateStatus == errSecItemNotFound {
            var addQuery = matchQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unexpectedStatus(addStatus)
            }
            return
        }

        throw KeychainError.unexpectedStatus(updateStatus)
    }

    public static func deletePassword(forService service: String, account: String) {
        guard !service.isEmpty, !account.isEmpty else { return }
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(deleteQuery as CFDictionary)
    }
}
