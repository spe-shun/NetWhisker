import Foundation

/// Formats a caller-supplied snapshot of time; never schedules refreshes or reads the clock.
public enum QueryAge {
    public static func label(for queriedAt: Date, relativeTo referenceDate: Date) -> String {
        let elapsed = referenceDate.timeIntervalSince(queriedAt)
        // A future or indeterminate timestamp cannot represent a positive elapsed age.
        guard !elapsed.isNaN, elapsed >= 60 else { return NSLocalizedString("刚刚", comment: "") }
        if elapsed < 3_600 { return String(format: NSLocalizedString("%1$@ 分钟前", comment: ""), "\(wholeUnits(elapsed, unit: 60))") }
        if elapsed < 86_400 { return String(format: NSLocalizedString("%1$@ 小时前", comment: ""), "\(wholeUnits(elapsed, unit: 3_600))") }
        return String(format: NSLocalizedString("%1$@ 天前", comment: ""), "\(wholeUnits(elapsed, unit: 86_400))")
    }

    private static func wholeUnits(_ seconds: TimeInterval, unit: TimeInterval) -> Int {
        let count = seconds / unit
        // Double(Int.max) rounds upward on 64-bit systems, so test before converting.
        // This also saturates a positive infinity produced by subtracting extreme dates.
        guard count < Double(Int.max) else { return Int.max }
        return Int(count)
    }
}
