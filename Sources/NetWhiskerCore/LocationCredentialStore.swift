import Foundation
import Security
import LocalAuthentication

public enum LocationAccountProvider: String, Sendable, CaseIterable {
    case proxycheck, ipinfo
    public var displayName: String { self == .proxycheck ? "proxycheck.io" : "IPinfo Lite" }
    var environmentKey: String { self == .proxycheck ? "PROXYCHECK_API_KEY" : "IPINFO_TOKEN" }
    var account: String { self == .proxycheck ? "proxycheck-key" : "ipinfo-token" }
    var configurationKey: String { self == .proxycheck ? "proxycheckKey" : "ipinfoToken" }
}

public protocol LocationCredentialProviding: Sendable {
    func credential(for provider: LocationAccountProvider) throws -> String?
}

public struct LocationCredentialStore: LocationCredentialProviding {
    public static let service = "com.speshun.netwhisker.ip-location"
    static let legacyService = "com.speshun.dns-viewer.ip-location"
    public enum Presence: Sendable, Equatable { case present, missing, inaccessible(OSStatus) }
    public init() {}

    /// Called only during a user-triggered lookup, never when opening the panel.
    public func credential(for provider: LocationAccountProvider) throws -> String? {
        if let value = ProcessInfo.processInfo.environment[provider.environmentKey], !value.isEmpty {
            return try Self.validated(value, provider: provider)
        }
        return try Self.migratedCredential(for: provider, defaults: .standard,
            read: { try Self.storedCredential(for: provider, in: $0) },
            insert: { Self.add($0, for: provider) })
    }

    static func migratedCredential(for provider: LocationAccountProvider, defaults: UserDefaults,
                                   read: (String) throws -> String?, insert: (String) -> OSStatus) throws -> String? {
        let marker = migrationKey(provider)
        if let current = try read(service) {
            if !defaults.bool(forKey: marker) { defaults.set(true, forKey: marker) }
            return current
        }
        guard !defaults.bool(forKey: marker), let legacy = try read(legacyService) else { return nil }
        // A racing explicit import wins. An unavailable destination can be retried on the next lookup.
        let status = insert(legacy)
        if status == errSecSuccess || status == errSecDuplicateItem, let saved = try read(service) {
            defaults.set(true, forKey: marker)
            return saved
        }
        return legacy
    }

    private static func migrationKey(_ provider: LocationAccountProvider) -> String {
        "migration.dnsViewer.credential." + provider.rawValue
    }

    private static func add(_ value: String, for provider: LocationAccountProvider) -> OSStatus {
        var attributes = query(provider)
        attributes[kSecUseAuthenticationContext as String] = silentAuthenticationContext()
        attributes[kSecValueData as String] = Data(value.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil)
    }

    private static func storedCredential(for provider: LocationAccountProvider, in service: String) throws -> String? {
        var query = Self.query(provider, service: service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        // This non-sandboxed app uses the login keychain. Refuse an ACL authorization UI:
        // ad-hoc rebuilds must explicitly reimport from the newly signed application.
        query[kSecUseAuthenticationContext as String] = silentAuthenticationContext()
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw QueryFailure("\(provider.displayName) 钥匙串访问受限，请使用当前构建重新导入归属地账号（\(status)）")
        }
        return try Self.validated(value, provider: provider)
    }

    /// Imports only the two authorized location credentials; never returns or logs their contents.
    public static func importRuntimeConfiguration(at url: URL) throws -> [String] {
        let object: [String: Any]
        do {
            guard let parsed = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else { throw QueryFailure("配置格式无效") }
            object = parsed
        } catch { throw QueryFailure("无法读取归属地账号配置") }
        guard let configuration = object["mihomoProbe"] as? [String: Any] else { throw QueryFailure("配置中没有 mihomoProbe") }
        // Validate both before writing either, keeping malformed config from causing partial imports.
        let credentials = try LocationAccountProvider.allCases.compactMap { provider -> (LocationAccountProvider, String)? in
            guard let rawValue = configuration[provider.configurationKey] else { return nil }
            guard let value = rawValue as? String else { throw QueryFailure("\(provider.displayName) 凭据格式无效") }
            if value.isEmpty { return nil }
            return (provider, try validated(value, provider: provider))
        }
        guard !credentials.isEmpty else { throw QueryFailure("配置中没有可导入的 IP 归属地账号") }
        var imported: [String] = []
        for (provider, value) in credentials {
            if (try? storedCredential(for: provider, in: service)) == value {
                UserDefaults.standard.set(true, forKey: migrationKey(provider))
                imported.append(provider.displayName)
                continue
            }
            var status = add(value, for: provider)
            if status == errSecDuplicateItem {
                // This explicit command holds a validated source. Recreate only the new
                // service's named item so it receives an ACL for this signed executable.
                var existing = query(provider)
                existing[kSecUseAuthenticationContext as String] = silentAuthenticationContext()
                let deletion = SecItemDelete(existing as CFDictionary)
                guard deletion == errSecSuccess || deletion == errSecItemNotFound else {
                    throw QueryFailure("\(provider.displayName) 钥匙串条目更新失败（\(deletion)）")
                }
                status = add(value, for: provider)
            }
            guard status == errSecSuccess else { throw QueryFailure("\(provider.displayName) 钥匙串保存失败，请重新导入（\(status)）") }
            // Verify access from this signed executable before claiming the import succeeded.
            guard try storedCredential(for: provider, in: service) == value else {
                throw QueryFailure("\(provider.displayName) 钥匙串回读失败，请重新导入")
            }
            UserDefaults.standard.set(true, forKey: migrationKey(provider))
            imported.append(provider.displayName)
        }
        return imported
    }

    /// Checks item metadata without requesting a password or allowing an authorization prompt.
    public static func presence() -> [String: Presence] {
        Dictionary(uniqueKeysWithValues: LocationAccountProvider.allCases.map { provider in
            var query = query(provider)
            query[kSecReturnAttributes as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            query[kSecUseAuthenticationContext as String] = silentAuthenticationContext()
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            let presence: Presence = status == errSecSuccess ? .present : status == errSecItemNotFound ? .missing : .inaccessible(status)
            return (provider.displayName, presence)
        })
    }
    private static func silentAuthenticationContext() -> LAContext {
        let context = LAContext()
        context.interactionNotAllowed = true
        return context
    }

    private static func query(_ provider: LocationAccountProvider, service: String = Self.service) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: provider.account]
    }
    private static func validated(_ value: String, provider: LocationAccountProvider) throws -> String {
        guard !value.isEmpty, value.utf8.count <= 2_000, value.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw QueryFailure("\(provider.displayName) 凭据格式无效")
        }
        return value
    }
}
