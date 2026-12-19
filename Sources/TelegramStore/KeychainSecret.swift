import Foundation
#if canImport(Security)
import Security
#else
public typealias OSStatus = Int32
#endif


/// A random secret in the Keychain, created on first use and shared by the menu bar app and the server.
///
/// Release builds keep it in the data protection Keychain under the team's access group, which both executables
/// claim (their provisioning profile allows it), so neither is ever asked for a key the other made. A key from an
/// earlier version, in the login Keychain, is copied over the first time and left in place. Builds without the
/// access group (development builds, the Claude extension's lone binary) use the login Keychain, where macOS asks
/// before another program reads the item.
public enum KeychainSecret {
    public enum Failure: Error, Sendable {
        case keychain(OSStatus)
        case malformed
    }

    #if canImport(Security)
    static let accessGroup = "4HWBUF2R8D.com.mpconsulting.TelegramMCP"

    /// Whether this build claims the team's access group (a release build with its provisioning profile), so its
    /// secrets are the ones the app and the server share. Reads nothing.
    public static var claimsSharedGroup: Bool {
        SecItemCopyMatching(query(service: "telegram-mcp.probe", account: "probe", protected: true) as CFDictionary, nil)
            != errSecMissingEntitlement
    }

    /// Whether the login Keychain holds the item; reads its attributes only, which macOS never asks about.
    public static func inLoginKeychain(service: String, account: String) -> Bool {
        var query = query(service: service, account: account, protected: false)
        query[kSecReturnAttributes as String] = true
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// The item in the data protection Keychain in the team's group, or in the login Keychain.
    static func query(service: String, account: String, protected: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if protected {
            query[kSecUseDataProtectionKeychain as String] = true
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    public static func random(_ length: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: length)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return bytes
    }

    public static func load(service: String, account: String, length: Int, label: String, description: String) throws -> [UInt8] {
        let item = Item(service: service, account: account, length: length, label: label, description: description)
        do {
            if let bytes = try item.read(protected: true) { return bytes }
            // First run of a version with the access group: keep the key an earlier version made.
            let bytes = try item.read(protected: false) ?? random(length)
            return try item.add(bytes, protected: true)
        } catch Failure.keychain(errSecMissingEntitlement) {
            if let bytes = try item.read(protected: false) { return bytes }
            return try item.add(random(length), protected: false)
        }
    }

    private struct Item {
        let service: String
        let account: String
        let length: Int
        let label: String
        let description: String

        private func query(protected: Bool) -> [String: Any] {
            KeychainSecret.query(service: service, account: account, protected: protected)
        }

        func read(protected: Bool) throws -> [UInt8]? {
            var query = query(protected: protected)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess else { throw Failure.keychain(status) }
            guard let data = result as? Data, data.count == length else { throw Failure.malformed }
            return [UInt8](data)
        }

        /// Adds `bytes`; when another process added the item first, returns what it stored instead.
        func add(_ bytes: [UInt8], protected: Bool) throws -> [UInt8] {
            var item = query(protected: protected)
            item[kSecAttrLabel as String] = label
            item[kSecAttrDescription as String] = description
            item[kSecValueData as String] = Data(bytes)
            // The server runs while the screen is locked (MCP clients, indexing), never on another Mac.
            if protected { item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }
            let status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem, let raced = try read(protected: protected) { return raced }
            guard status == errSecSuccess else { throw Failure.keychain(status) }
            return bytes
        }
    }
    #else
    // No Keychain on Linux (the container Glama reads the tools from): indexes there use the test key.
    public static var claimsSharedGroup: Bool { false }

    public static func inLoginKeychain(service: String, account: String) -> Bool { false }

    public static func random(_ length: Int) -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<length).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }

    public static func load(service: String, account: String, length: Int, label: String, description: String) throws -> [UInt8] {
        throw Failure.keychain(-25291)  // errSecNotAvailable
    }
    #endif
}
