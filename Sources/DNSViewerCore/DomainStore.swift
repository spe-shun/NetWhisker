import Foundation

public struct DomainEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var domain: String
    public init(id: UUID = UUID(), domain: String) { self.id = id; self.domain = domain }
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
    case invalidDomain, duplicate, unreadable, missing
    public var errorDescription: String? {
        switch self {
        case .invalidDomain: "请输入有效域名，例如 example.com；国际化域名请使用 Punycode。"
        case .duplicate: "该域名已存在。"
        case .missing: "该域名已删除，请取消编辑后重新添加。"
        case .unreadable: "无法读取已保存的域名列表。原数据已保留，请检查本机偏好设置。"
        }
    }
}

@MainActor public final class DomainStore {
    public static let defaultDomains = ["www.google.com", "www.youtube.com", "github.com", "chatgpt.com", "www.baidu.com", "www.bilibili.com", "km.sankuai.com"]
    private let defaults: UserDefaults
    private let key: String
    public init(defaults: UserDefaults = .standard, key: String = "domains.v1") {
        self.defaults = defaults; self.key = key
    }
    public func load() throws -> [DomainEntry] {
        guard let stored = defaults.object(forKey: key) else {
            let entries = Self.defaultDomains.map { DomainEntry(domain: $0) }
            try save(entries)
            return entries
        }
        guard let data = stored as? Data,
              let entries = try? JSONDecoder().decode([DomainEntry].self, from: data),
              Set(entries.map(\.id)).count == entries.count,
              Set(entries.map(\.domain)).count == entries.count,
              entries.allSatisfy({ (try? DomainValidation.normalize($0.domain)) == $0.domain }) else {
            throw DomainStoreError.unreadable
        }
        return entries
    }
    public func save(_ entries: [DomainEntry]) throws {
        defaults.set(try JSONEncoder().encode(entries), forKey: key)
    }
}
