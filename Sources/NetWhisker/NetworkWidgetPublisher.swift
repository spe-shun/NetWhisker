import Foundation
import WidgetKit

@MainActor
final class NetworkWidgetPublisher {
    private var previous: NetworkWidgetSnapshot?
    private var previousQualityConfiguration: Int?
    private var wasSamplingTraffic = false
    private var lastWrite: ContinuousClock.Instant?
    private let interval: Duration = .seconds(5 * 60)

    func syncLanguage() {
        let domain = NetworkWidgetSnapshot.domain as CFString
        let key = NetworkWidgetSnapshot.languageKey as CFString
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        guard CFPreferencesCopyAppValue(key, domain) as? String != language else { return }
        CFPreferencesSetAppValue(key, language as CFString, domain)
        if CFPreferencesAppSynchronize(domain) {
            WidgetCenter.shared.reloadTimelines(ofKind: NetworkWidgetSnapshot.kind)
        }
    }

    func publish(_ snapshot: NetworkWidgetSnapshot, isSamplingTraffic: Bool, qualityConfiguration: Int?) {
        // Let a settings change, a new network, or a first/missing sample through immediately.
        // Periodic samples drive subsequent writes; the publisher never starts a timer.
        if let previous, let lastWrite,
           wasSamplingTraffic == isSamplingTraffic,
           previous.environmentEnabled == snapshot.environmentEnabled,
           previous.trafficEnabled == snapshot.trafficEnabled,
           previous.qualityEnabled == snapshot.qualityEnabled,
           previousQualityConfiguration == qualityConfiguration,
           previous.qualityIntervalSeconds == snapshot.qualityIntervalSeconds,
           previous.environment == snapshot.environment,
           (previous.sampledAt == nil) == (snapshot.sampledAt == nil),
           (previous.qualitySampledAt == nil) == (snapshot.qualitySampledAt == nil) {
            if previous == snapshot || lastWrite.duration(to: .now) < interval { return }
        }
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        let domain = NetworkWidgetSnapshot.domain as CFString
        CFPreferencesSetAppValue(NetworkWidgetSnapshot.key as CFString, data as CFData, domain)
        guard CFPreferencesAppSynchronize(domain) else { return }
        previous = snapshot
        previousQualityConfiguration = qualityConfiguration
        wasSamplingTraffic = isSamplingTraffic
        lastWrite = .now
        WidgetCenter.shared.reloadTimelines(ofKind: NetworkWidgetSnapshot.kind)
    }
}
