import Foundation
import Testing
@testable import WidgetShared

struct NetworkWidgetSnapshotTests {
    @Test func decodesPreviousSingleTargetSnapshot() throws {
        let data = Data("""
        {"environmentEnabled":false,"trafficEnabled":false,"qualityEnabled":true,"successfulProbes":9,"completedProbes":12,"qualitySampledAt":100,"updatedAt":100}
        """.utf8)
        let snapshot = try JSONDecoder().decode(NetworkWidgetSnapshot.self, from: data)
        #expect(snapshot.successfulProbes == 9 && snapshot.completedProbes == 12)
        #expect(snapshot.qualityTargetCount == nil && snapshot.qualityIntervalSeconds == nil)
        #expect(snapshot.showsQuality && snapshot.qualityFreshness == 900)
    }

    @Test func longProbeIntervalsDoNotExpireBeforeTheNextRound() throws {
        let data = Data("""
        {"environmentEnabled":false,"trafficEnabled":true,"qualityEnabled":true,"successfulProbes":71,"completedProbes":80,"qualityTargetCount":3,"qualityIntervalSeconds":900,"qualitySampledAt":100,"updatedAt":100}
        """.utf8)
        let snapshot = try JSONDecoder().decode(NetworkWidgetSnapshot.self, from: data)
        #expect(snapshot.qualityTargetCount == 3 && snapshot.qualityFreshness == 1_800)
        #expect(snapshot.snapshotFreshness == 1_800 && NetworkWidgetSnapshot.standardFreshness == 900)
    }

    @Test func showsManualResultsWhileScheduledChecksAreOff() throws {
        let data = Data("""
        {"environmentEnabled":false,"trafficEnabled":false,"qualityEnabled":false,"successfulProbes":0,"completedProbes":1,"qualityTargetCount":2,"qualitySampledAt":100,"updatedAt":100}
        """.utf8)
        let snapshot = try JSONDecoder().decode(NetworkWidgetSnapshot.self, from: data)
        #expect(snapshot.showsQuality && snapshot.qualityFreshness == 900)
    }
}
