import Foundation

public struct NetworkQualitySummary: Equatable, Sendable {
    public let attempts: Int
    public let successes: Int
    public let lastLatencyMilliseconds: Double?
    public let lastCheckedAt: Date?
    public let lastSucceeded: Bool?
    public var successRate: Double? { attempts == 0 ? nil : Double(successes) / Double(attempts) }

    static let empty = Self(attempts: 0, successes: 0, lastLatencyMilliseconds: nil, lastCheckedAt: nil, lastSucceeded: nil)
}

public struct NetworkQualityTarget: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let url: URL
    public internal(set) var summary: NetworkQualitySummary = .empty
    public internal(set) var failedOnCurrentPath = false
    public internal(set) var isChecking = false
}

public enum NetworkQualityTargetError: LocalizedError {
    case invalidURL, duplicateURL, missingTarget

    public var errorDescription: String? {
        switch self {
        case .invalidURL: NSLocalizedString("请输入完整域名或有效的 HTTPS 网址，移除网址中的账号、密码或片段。", comment: "")
        case .duplicateURL: NSLocalizedString("这个网址已在检测列表中。", comment: "")
        case .missingTarget: NSLocalizedString("此检测目标已被移除。", comment: "")
        }
    }
}

struct QualityMeasurement {
    let date: Date
    let succeeded: Bool
    let latency: Double
}

struct QualityWindow {
    private var samples: [QualityMeasurement] = []
    var nextExpiry: Date? { samples.first?.date.addingTimeInterval(3600) }

    mutating func update(at now: Date, adding sample: QualityMeasurement? = nil) -> NetworkQualitySummary {
        if let sample { samples.append(sample) }
        let cutoff = now.addingTimeInterval(-3600)
        samples.removeAll { $0.date <= cutoff || $0.date > now }
        let last = samples.last
        return NetworkQualitySummary(attempts: samples.count, successes: samples.count(where: \.succeeded),
                                     lastLatencyMilliseconds: last.flatMap { $0.succeeded ? $0.latency : nil },
                                     lastCheckedAt: last?.date, lastSucceeded: last?.succeeded)
    }
}

enum QualityTargetPreferences {
    static let listKey = "networkDashboard.qualityTargets"
    static let legacyKey = "networkDashboard.qualityTarget"

    static func load(from defaults: UserDefaults) -> [NetworkQualityTarget] {
        if let entries = defaults.array(forKey: listKey) {
            var ids = Set<UUID>()
            var urls = Set<URL>()
            return entries.compactMap { entry in
                guard let fields = entry as? [String: String], let url = fields["url"].flatMap({ canonicalURL($0) }),
                      let id = fields["id"].flatMap(UUID.init(uuidString:)),
                      !ids.contains(id), urls.insert(url).inserted else { return nil }
                ids.insert(id)
                return NetworkQualityTarget(id: id, url: url)
            }
        }
        guard let old = defaults.string(forKey: legacyKey) else { return [] }
        let targets = canonicalURL(old).map { [NetworkQualityTarget(id: UUID(), url: $0)] } ?? []
        save(targets, to: defaults)
        return targets
    }

    static func save(_ targets: [NetworkQualityTarget], to defaults: UserDefaults) {
        defaults.set(targets.map { ["id": $0.id.uuidString, "url": $0.url.absoluteString] }, forKey: listKey)
        defaults.removeObject(forKey: legacyKey)
    }

    static func canonicalURL(_ text: String, allowsBareDomain: Bool = false) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasScheme = value.lowercased().hasPrefix("https://")
        guard hasScheme || allowsBareDomain, !value.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "\\" }) else {
            return nil
        }
        let address = hasScheme ? value.dropFirst("https://".count) : value[...]
        let authority = address.prefix { !"/?#".contains($0) }
        guard !authority.isEmpty, !authority.hasSuffix(":"),
              var parts = URLComponents(string: "https://" + address),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.rangeOfPort == nil || (1...65535).contains(parts.port ?? 0) else { return nil }

        let domain = parts.encodedHost.flatMap { try? DomainValidation.normalize($0) }
        guard hasScheme || domain != nil else { return nil }
        parts.host = domain ?? host.lowercased()
        if parts.port == 443 { parts.port = nil }
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        return parts.url?.standardized
    }
}
