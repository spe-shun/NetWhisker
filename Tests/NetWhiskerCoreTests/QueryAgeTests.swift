import Foundation
import Testing
@testable import NetWhiskerCore

struct QueryAgeTests {
    @Test(arguments: [
        (0.0, "刚刚"), (59.0, "刚刚"), (59.999, "刚刚"),
        (60.0, "1 分钟前"), (119.999, "1 分钟前"), (3_599.0, "59 分钟前"),
        (3_600.0, "1 小时前"), (7_199.0, "1 小时前"), (86_399.0, "23 小时前"),
        (86_400.0, "1 天前"), (2 * 86_400.0 + 12_345, "2 天前"), (30 * 86_400.0, "30 天前")
    ])
    func formatsElapsedBoundaries(_ example: (TimeInterval, String)) {
        let queriedAt = Date(timeIntervalSinceReferenceDate: 0)
        let referenceDate = Date(timeIntervalSinceReferenceDate: example.0)
        #expect(QueryAge.label(for: queriedAt, relativeTo: referenceDate) == example.1)
    }

    @Test(arguments: [1.0, 60.0, 86_400.0, Double.greatestFiniteMagnitude])
    func clampsFutureDatesToJustNow(_ seconds: TimeInterval) {
        #expect(QueryAge.label(for: Date(timeIntervalSinceReferenceDate: seconds),
                               relativeTo: Date(timeIntervalSinceReferenceDate: 0)) == "刚刚")
    }

    @Test func handlesNaNWithoutIntegerConversion() {
        let invalid = Date(timeIntervalSinceReferenceDate: .nan)
        let zero = Date(timeIntervalSinceReferenceDate: 0)
        #expect(QueryAge.label(for: invalid, relativeTo: zero) == "刚刚")
        #expect(QueryAge.label(for: zero, relativeTo: invalid) == "刚刚")
    }

    @Test func saturatesExtremePastDatesWithoutOverflow() {
        let maximum = Double.greatestFiniteMagnitude
        let zero = Date(timeIntervalSinceReferenceDate: 0)
        let remotePast = Date(timeIntervalSinceReferenceDate: -maximum)
        #expect(QueryAge.label(for: remotePast, relativeTo: zero) == "\(Int.max) 天前")
        #expect(QueryAge.label(for: remotePast, relativeTo: Date(timeIntervalSinceReferenceDate: maximum)) == "\(Int.max) 天前")
        #expect(QueryAge.label(for: Date(timeIntervalSinceReferenceDate: -.infinity), relativeTo: zero) == "\(Int.max) 天前")
        #expect(QueryAge.label(for: Date(timeIntervalSinceReferenceDate: .infinity), relativeTo: zero) == "刚刚")
    }

    @Test func usesOnlyTheExplicitReferenceDate() {
        let queriedAt = Date(timeIntervalSinceReferenceDate: 42)
        let referenceDate = queriedAt.addingTimeInterval(120)
        #expect(QueryAge.label(for: queriedAt, relativeTo: referenceDate) == "2 分钟前")
        #expect(QueryAge.label(for: queriedAt, relativeTo: referenceDate) == "2 分钟前")
    }
}
