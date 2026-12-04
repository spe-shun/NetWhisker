import SwiftUI
import WidgetKit

private struct NetworkEntry: TimelineEntry {
    let date: Date
    let snapshot: NetworkWidgetSnapshot?
    var language = CFPreferencesCopyAppValue(NetworkWidgetSnapshot.languageKey as CFString,
                                              NetworkWidgetSnapshot.domain as CFString) as? String
}

private struct NetworkProvider: TimelineProvider {
    func placeholder(in context: Context) -> NetworkEntry {
        let date = Date()
        let example = NetworkWidgetSnapshot(environmentEnabled: true, trafficEnabled: true, qualityEnabled: true,
            environment: "Wi-Fi · en0", uploadBytesPerSecond: 20_000, downloadBytesPerSecond: 130_000,
            sampledAt: date, successfulProbes: 8, completedProbes: 8, qualitySampledAt: date, updatedAt: date,
            qualityTargetCount: 3, qualityIntervalSeconds: 60)
        return NetworkEntry(date: date, snapshot: example)
    }

    func getSnapshot(in context: Context, completion: @escaping (NetworkEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
        } else {
            completion(NetworkEntry(date: Date(), snapshot: NetworkWidgetSnapshot.read()))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NetworkEntry>) -> Void) {
        let date = Date()
        let snapshot = NetworkWidgetSnapshot.read()
        var dates = [date]
        // Schedule the transition even if the host exits before sending another snapshot.
        if let snapshot {
            let expirations = [
                snapshot.updatedAt.addingTimeInterval(snapshot.snapshotFreshness),
                snapshot.sampledAt?.addingTimeInterval(NetworkWidgetSnapshot.standardFreshness),
                snapshot.qualitySampledAt?.addingTimeInterval(snapshot.qualityFreshness)
            ]
            dates += Set(expirations.compactMap { $0 }.filter { $0 > date }).sorted()
        }
        let entries = dates.map { NetworkEntry(date: $0, snapshot: snapshot) }
        completion(Timeline(entries: entries, policy: .never))
    }
}

private struct NetworkWidgetView: View {
    let entry: NetworkEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        NetworkWidgetContent(entry: entry, family: family)
            .containerBackground(.background, for: .widget)
            .widgetURL(URL(string: "netwhisker://network"))
    }
}

private struct NetworkWidgetContent: View {
    let entry: NetworkEntry
    let family: WidgetFamily
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.colorScheme) private var colorScheme
    private var small: Bool { family == .systemSmall }
    private var accent: Color {
        ink(colorScheme == .dark ? Color(red: 0.663, green: 0.957, blue: 0.784) : Color(red: 0.075, green: 0.360, blue: 0.300))
    }

    private func translated(_ key: String) -> String {
        guard let language = entry.language,
              let url = Bundle.main.url(forResource: language, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return NSLocalizedString(key, comment: "") }
        return bundle.localizedString(forKey: key, value: nil, table: nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: small ? 5 : 9) {
            header
            if let snapshot = entry.snapshot {
                Spacer(minLength: 0)
                if !small && snapshot.showsQuality {
                    HStack(spacing: 12) {
                        if snapshot.trafficEnabled {
                            traffic(snapshot, stacked: true)
                            Divider()
                        }
                        quality(snapshot)
                    }
                } else {
                    if snapshot.trafficEnabled { traffic(snapshot, stacked: small) }
                    if snapshot.showsQuality {
                        if snapshot.trafficEnabled { Divider() }
                        quality(snapshot)
                    }
                }
                if !snapshot.environmentEnabled && !snapshot.trafficEnabled && !snapshot.showsQuality {
                    Text(translated("监控模块已关闭")).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if small { updatedTime(snapshot) }
            } else {
                Spacer(minLength: 0)
                Text(translated("打开应用以查看网络")).font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        let snapshot = entry.snapshot
        let environment = snapshot?.environmentEnabled == true ? snapshot?.environment : nil
        return HStack(spacing: 7) {
            WhiskerMark().fill(accent)
                .frame(width: small ? 19 : 23, height: small ? 19 : 23)
                .widgetAccentable().accessibilityHidden(true)
            Text(verbatim: environment ?? translated("巡网猫"))
                .font(.system(size: small ? 13 : 15, weight: .semibold))
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            if !small, let snapshot { updatedTime(snapshot) }
        }
    }

    private func updatedTime(_ snapshot: NetworkWidgetSnapshot) -> some View {
        let historical = isStale(snapshot.updatedAt, after: snapshot.snapshotFreshness)
        return HStack(spacing: 3) {
            Image(systemName: historical ? "clock.arrow.circlepath" : "clock")
            Text(historical ? translated("历史快照") : translated("快照"))
            if historical {
                Text(snapshot.updatedAt, format: .dateTime.month().day().hour().minute())
            } else {
                Text(snapshot.updatedAt, format: .dateTime.hour().minute())
            }
        }
        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        .lineLimit(1).minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func traffic(_ snapshot: NetworkWidgetSnapshot, stacked: Bool) -> some View {
        if let date = snapshot.sampledAt, let up = snapshot.uploadBytesPerSecond, let down = snapshot.downloadBytesPerSecond,
           up.isFinite, down.isFinite, up >= 0, down >= 0 {
            if isStale(date) { sampleState(translated("网速样本已过期"), symbol: "clock") }
            else if stacked {
                VStack(alignment: .leading, spacing: small ? 3 : 7) {
                    metric(down, download: true, stacked: stacked)
                    metric(up, download: false, stacked: stacked)
                }
            } else {
                HStack(spacing: 15) {
                    metric(down, download: true, stacked: stacked)
                    Divider().padding(.vertical, 2)
                    metric(up, download: false, stacked: stacked)
                }.fixedSize(horizontal: false, vertical: true)
            }
        } else { sampleState(translated("等待网速采样"), symbol: "arrow.up.arrow.down") }
    }

    private func metric(_ value: Double, download: Bool, stacked: Bool) -> some View {
        let tint = download ? accent : ink(.blue)
        let layout = stacked ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
                           : AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
        let (number, unit) = rate(value)
        return layout {
            HStack(spacing: 4) {
                Image(systemName: download ? "arrow.down.left" : "arrow.up.right")
                    .fontWeight(.bold)
                if !small { Text(download ? translated("下载") : translated("上传")) }
            }.font(.caption.weight(.medium)).foregroundStyle(tint).widgetAccentable()
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: number)
                    .font(.system(size: small ? 19 : (stacked ? 21 : 29), weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(verbatim: unit).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(download ? translated("下载") : translated("上传")) \(number) \(unit)")
    }

    @ViewBuilder private func quality(_ snapshot: NetworkWidgetSnapshot) -> some View {
        if let date = snapshot.qualitySampledAt, let successes = snapshot.successfulProbes,
           let count = snapshot.completedProbes, count > 0, (0...count).contains(successes) {
            if isStale(date, after: snapshot.qualityFreshness) { sampleState(translated("探测样本已过期"), symbol: "clock") }
            else {
                let fraction = Double(successes) / Double(count)
                let percent = fraction.formatted(.percent.precision(.fractionLength(0)))
                if small {
                    HStack {
                        Text(translated("1 小时成功率")).font(.caption2)
                        Spacer(minLength: 2)
                        Text(verbatim: percent).font(.system(.subheadline, design: .rounded, weight: .semibold)).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    HStack(spacing: 8) {
                        ZStack {
                            Circle().stroke(accent.opacity(0.15), lineWidth: 3)
                            Circle().trim(from: 0, to: fraction)
                                .stroke(accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Image(systemName: "waveform.path.ecg").font(.callout).foregroundStyle(accent)
                        }.frame(width: 30, height: 30).padding(2).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: percent).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                            Text(translated("1 小时成功率")).font(.caption2).foregroundStyle(.secondary)
                            HStack(spacing: 4) {
                                if let targets = snapshot.qualityTargetCount, targets > 0 {
                                    Text(String(format: translated("%1$@ 个网址 ·"), "\(targets)"))
                                }
                                Text(String(format: translated("%1$@/%2$@ 次"), "\(successes)", "\(count)"))
                            }
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
        } else { sampleState(translated("等待探测样本"), symbol: "waveform.path.ecg") }
    }

    private func sampleState(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
    }

    private func ink(_ color: Color) -> Color { renderingMode == .fullColor ? color : .primary }
    private func isStale(_ date: Date, after freshness: TimeInterval = NetworkWidgetSnapshot.standardFreshness) -> Bool {
        entry.date.timeIntervalSince(date) >= freshness
    }

    private func rate(_ value: Double) -> (String, String) {
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var scaled = value
        var index = 0
        while scaled >= 1000 && index < units.count - 1 { scaled /= 1000; index += 1 }
        let digits = scaled < 10 && index > 0 ? 1 : 0
        return (scaled.formatted(.number.precision(.fractionLength(digits))), units[index])
    }
}

@main
struct NetworkWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: NetworkWidgetSnapshot.kind, provider: NetworkProvider()) { entry in
            NetworkWidgetView(entry: entry)
        }
        .configurationDisplayName(NSLocalizedString("巡网猫 · 网络监控", comment: ""))
        .description(NSLocalizedString("查看最近的网络、上下行流量和探测成功率。", comment: ""))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
