import Foundation

/// Formats a caller-supplied snapshot of time; never schedules refreshes or reads the clock.
public enum QueryAge {
    public static func label(for queriedAt: Date, relativeTo referenceDate: Date) -> String {
        let elapsed = referenceDate.timeIntervalSince(queriedAt)
        // A future or indeterminate timestamp cannot represent a positive elapsed age.
        guard !elapsed.isNaN, elapsed >= 60 else { return "刚刚" }
        if elapsed < 3_600 { return "\(wholeUnits(elapsed, unit: 60)) 分钟前" }
        if elapsed < 86_400 { return "\(wholeUnits(elapsed, unit: 3_600)) 小时前" }
        return "\(wholeUnits(elapsed, unit: 86_400)) 天前"
    }

    private static func wholeUnits(_ seconds: TimeInterval, unit: TimeInterval) -> Int {
        let count = seconds / unit
        // Double(Int.max) rounds upward on 64-bit systems, so test before converting.
        // This also saturates a positive infinity produced by subtracting extreme dates.
        guard count < Double(Int.max) else { return Int.max }
        return Int(count)
    }
}
