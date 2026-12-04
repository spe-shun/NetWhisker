import CryptoKit
import Foundation

public struct DomainEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var domain: String
    public init(id: UUID = UUID(), domain: String) { self.id = id; self.domain = domain }
}

public struct SavedDomainQuery: Codable, Sendable {
    public let entry: DomainEntry
    public let phase: QueryPhase
    public let result: DomainQueryResult?
    public let queriedAt: Date?
    public let dnsServers: [String]
    public let configurationFingerprint: String?
    public let isStale: Bool

    public init(entry: DomainEntry, phase: QueryPhase, result: DomainQueryResult?, queriedAt: Date?,
                dnsServers: [String], configurationFingerprint: String?, isStale: Bool) {
        self.entry = entry
        self.phase = phase
        self.result = result
        self.queriedAt = queriedAt
        self.dnsServers = dnsServers
        self.configurationFingerprint = configurationFingerprint
        self.isStale = isStale
    }
}

public enum DomainValidation {
    public static func normalize(_ input: String) throws -> String {
        var domain = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if domain.hasSuffix(".") { domain.removeLast() }
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard domain.utf8.count <= 253, labels.count >= 2,
              labels.allSatisfy({ label in
                  !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
                  label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }), labels.last!.contains(where: { $0.isLetter }) else {
            throw DomainStoreError.invalidDomain
        }
        return domain
    }
}

public enum DomainStoreError: LocalizedError {
    case invalidDomain, duplicate, unreadable, missing, queryUnreadable, queryUnwritable
    public var errorDescription: String? {
        switch self {
        case .invalidDomain: NSLocalizedString("请输入有效域名，例如 example.com；国际化域名请使用 Punycode。", comment: "")
        case .duplicate: NSLocalizedString("该域名已存在。", comment: "")
        case .missing: NSLocalizedString("该域名已删除，请取消编辑后重新添加。", comment: "")
        case .unreadable: NSLocalizedString("无法读取已保存的域名列表。原数据已保留，请检查本机偏好设置。", comment: "")
        case .queryUnreadable: NSLocalizedString("无法读取已保存的查询结果。原数据已保留，请检查本机偏好设置。", comment: "")
        case .queryUnwritable: NSLocalizedString("无法保存查询结果，请检查查询数据和本机偏好设置。", comment: "")
        }
    }
}

@MainActor public final class DomainStore {
    private let defaults: UserDefaults
    private let key: String
    public init(defaults: UserDefaults = .standard, key: String = "domains.v1") {
        self.defaults = defaults; self.key = key
    }
    public func load() throws -> [DomainEntry] {
        guard let stored = defaults.object(forKey: key) else { return [] }
        guard let data = stored as? Data,
              let entries = try? JSONDecoder().decode([DomainEntry].self, from: data),
              Set(entries.map(\.id)).count == entries.count,
              Set(entries.map(\.domain)).count == entries.count,
              entries.allSatisfy({ (try? DomainValidation.normalize($0.domain)) == $0.domain }) else {
            throw DomainStoreError.unreadable
        }
        // Old versions seeded seven domains in a fixed order. Only remove the
        // retired entry when that original sequence identifies it as a preset.
        let migrationKey = key + ".retiredPresetRemoved"
        guard !defaults.bool(forKey: migrationKey) else { return entries }
        if entries.count >= 7 {
            // Match the original preset sequence without shipping the retired domain list.
            let names = entries.prefix(7).map(\.domain).joined(separator: "\n")
            let digest = SHA256.hash(data: Data(names.utf8)).map { String(format: "%02x", $0) }.joined()
            if digest == "f7840c8e14396f97fdf4c9436a502fe58b4bda028f08a08aaa943a29cab0577a" ||
                digest == "857d7db3bd3680c41db965a0d436e904ed44af0c81ed47b3195e664e4f741401" {
                var retained = entries
                let removed = retained.remove(at: 6)
                let queries = try loadQueries().filter { $0.entry.id != removed.id }
                try saveQueries(queries)
                try save(retained)
                defaults.set(true, forKey: migrationKey)
                return retained
            }
        }
        defaults.set(true, forKey: migrationKey)
        return entries
    }
    public func save(_ entries: [DomainEntry]) throws {
        defaults.set(try JSONEncoder().encode(entries), forKey: key)
    }

    public func loadQueries() throws -> [SavedDomainQuery] {
        guard let stored = defaults.object(forKey: queryKey) else { return [] }
        guard let data = stored as? Data,
              let queries = try? JSONDecoder().decode([SavedDomainQuery].self, from: data),
              Self.queriesAreValid(queries) else {
            throw DomainStoreError.queryUnreadable
        }
        return queries
    }

    public func saveQueries(_ queries: [SavedDomainQuery]) throws {
        // In-progress work belongs to the current process and must never resume on launch.
        let completed = queries.filter { Self.isTerminal($0.phase) }
        guard Self.queriesAreValid(completed), let data = try? JSONEncoder().encode(completed) else {
            throw DomainStoreError.queryUnwritable
        }
        defaults.set(data, forKey: queryKey)
        guard defaults.data(forKey: queryKey) == data else { throw DomainStoreError.queryUnwritable }
    }

    private var queryKey: String { key + ".queries.v1" }

    private static func isTerminal(_ phase: QueryPhase) -> Bool {
        switch phase {
        case .succeeded, .failed, .cancelled: true
        case .idle, .queued, .running: false
        }
    }

    private static func queriesAreValid(_ queries: [SavedDomainQuery]) -> Bool {
        guard Set(queries.map(\.entry.id)).count == queries.count,
              Set(queries.map(\.entry.domain)).count == queries.count else { return false }
        return queries.allSatisfy { query in
            guard isTerminal(query.phase),
                  (try? DomainValidation.normalize(query.entry.domain)) == query.entry.domain else { return false }
            if let date = query.queriedAt {
                let timestamp = date.timeIntervalSince1970
                // Calendar years 1970...9999; validity does not depend on the current clock.
                guard timestamp.isFinite, timestamp >= 0, timestamp < 253_402_300_800 else { return false }
            }
            if query.phase == .succeeded, query.result == nil || query.queriedAt == nil { return false }
            guard let result = query.result else { return true }
            return query.queriedAt != nil && result.domain == query.entry.domain &&
                result.elapsed.isFinite && result.elapsed >= 0
        }
    }
}
