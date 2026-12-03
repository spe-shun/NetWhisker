import Foundation

/// Shared only with the embedded widget, which has read-only access to this domain.
struct NetworkWidgetSnapshot: Codable, Equatable, Sendable {
    static let kind = "NetworkOverview"
    static let domain = "com.speshun.netwhisker.widget-snapshot"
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

    static func read() -> Self? {
        CFPreferencesAppSynchronize(domain as CFString)
        guard let data = CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
