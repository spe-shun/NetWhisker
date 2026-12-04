import Foundation

/// Shared only with the embedded widget, which has read-only access to this domain.
struct NetworkWidgetSnapshot: Codable, Equatable, Sendable {
    static let kind = "NetworkOverview"
    static let domain = "com.speshun.netwhisker.widget-snapshot"
    static let languageKey = "displayLanguage"
    static let key = "snapshot.v1"

    let environmentEnabled: Bool
    let trafficEnabled: Bool
    let qualityEnabled: Bool
    let environment: String?
    let uploadBytesPerSecond: Double?
    let downloadBytesPerSecond: Double?
    let sampledAt: Date?
    let successfulProbes: Int?
    let completedProbes: Int?
    let qualitySampledAt: Date?
    let updatedAt: Date
    // Older snapshots omit these two fields and already contain the success/attempt counts.
    let qualityTargetCount: Int?
    let qualityIntervalSeconds: Int?

    var showsQuality: Bool { qualityEnabled || (completedProbes ?? 0) > 0 }

    static let standardFreshness: TimeInterval = 15 * 60
    var qualityFreshness: TimeInterval {
        // A 15-minute schedule must have a chance to complete its next round.
        let interval = min(900, max(0, qualityIntervalSeconds ?? 0))
        return max(Self.standardFreshness, 2 * TimeInterval(interval))
    }
    var snapshotFreshness: TimeInterval { qualityEnabled ? qualityFreshness : Self.standardFreshness }

    static func read() -> Self? {
        CFPreferencesAppSynchronize(domain as CFString)
        guard let data = CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
