import SwiftUI
import WidgetKit

private struct NetworkEntry: TimelineEntry {
    static let freshness: TimeInterval = 15 * 60
    let date: Date
    let snapshot: NetworkWidgetSnapshot?
}

private struct NetworkProvider: TimelineProvider {
    func placeholder(in context: Context) -> NetworkEntry {
        let date = Date()
        let example = NetworkWidgetSnapshot(environmentEnabled: true, trafficEnabled: true, qualityEnabled: true,
            environment: "Wi-Fi · en0", uploadBytesPerSecond: 20_000, downloadBytesPerSecond: 130_000,
            sampledAt: date, successfulProbes: 8, completedProbes: 8, qualitySampledAt: date, updatedAt: date)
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
            let samples = [snapshot.updatedAt, snapshot.sampledAt, snapshot.qualitySampledAt].compactMap { $0 }
            dates += Set(samples.map { $0.addingTimeInterval(NetworkEntry.freshness) }.filter { $0 > date }).sorted()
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
            .widgetURL(URL(string: "dnsviewer://network"))
    }
}

private struct NetworkWidgetContent: View {
    let entry: NetworkEntry
    let family: WidgetFamily
    @Environment(\.widgetRenderingMode) private var renderingMode
    private var small: Bool { family == .systemSmall }

    var body: some View {
        VStack(alignment: .leading, spacing: small ? 5 : 9) {
            header
            if let snapshot = entry.snapshot {
                if snapshot.trafficEnabled {
                    Spacer(minLength: 0)
                    traffic(snapshot)
                }
                if snapshot.qualityEnabled {
                    if snapshot.trafficEnabled { Divider() }
                    else { Spacer(minLength: 0) }
                    quality(snapshot)
                }
                if !snapshot.environmentEnabled && !snapshot.trafficEnabled && !snapshot.qualityEnabled {
                    Text("监控模块已关闭").font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if small { updatedTime(snapshot) }
            } else {
                Spacer(minLength: 0)
                Text("打开应用以查看网络").font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        let snapshot = entry.snapshot
        let environment = snapshot?.environmentEnabled == true ? snapshot?.environment : nil
        let wifi = environment?.localizedCaseInsensitiveContains("Wi-Fi") == true
        return HStack(spacing: 7) {
            Image(systemName: wifi ? "wifi" : "network")
                .font(.system(size: small ? 11 : 13, weight: .semibold))
                .foregroundStyle(ink(.teal))
                .frame(width: small ? 21 : 26, height: small ? 21 : 26)
                .background(ink(.teal).opacity(0.13), in: Circle())
                .widgetAccentable()
            Text(verbatim: environment ?? "网络")
                .font(.system(size: small ? 13 : 15, weight: .semibold))
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            if !small, let snapshot { updatedTime(snapshot) }
        }
    }

    private func updatedTime(_ snapshot: NetworkWidgetSnapshot) -> some View {
        let historical = isStale(snapshot.updatedAt)
        return HStack(spacing: 3) {
            Image(systemName: historical ? "clock.arrow.circlepath" : "clock")
            Text(historical ? "历史快照" : "快照")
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

    @ViewBuilder private func traffic(_ snapshot: NetworkWidgetSnapshot) -> some View {
        if let date = snapshot.sampledAt, let up = snapshot.uploadBytesPerSecond, let down = snapshot.downloadBytesPerSecond,
           up.isFinite, down.isFinite, up >= 0, down >= 0 {
            if isStale(date) { sampleState("网速样本已过期", symbol: "clock") }
            else if small {
                VStack(alignment: .leading, spacing: 3) {
                    metric(down, download: true)
                    metric(up, download: false)
                }
            } else {
                HStack(spacing: 15) {
                    metric(down, download: true)
                    Divider().padding(.vertical, 2)
                    metric(up, download: false)
                }.fixedSize(horizontal: false, vertical: true)
            }
        } else { sampleState("等待网速采样", symbol: "arrow.up.arrow.down") }
    }

    private func metric(_ value: Double, download: Bool) -> some View {
        let tint = ink(download ? .teal : .blue)
        let layout = small ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
                           : AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
        let (number, unit) = rate(value)
        return layout {
            HStack(spacing: 4) {
                Image(systemName: download ? "arrow.down.left" : "arrow.up.right")
                    .fontWeight(.bold)
                if !small { Text(download ? "下载" : "上传") }
            }.font(.caption.weight(.medium)).foregroundStyle(tint).widgetAccentable()
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: number)
                    .font(.system(size: small ? 19 : 29, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(verbatim: unit).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(download ? "下载" : "上传") \(number) \(unit)")
    }

    @ViewBuilder private func quality(_ snapshot: NetworkWidgetSnapshot) -> some View {
        if let date = snapshot.qualitySampledAt, let successes = snapshot.successfulProbes,
           let count = snapshot.completedProbes, count > 0, (0...count).contains(successes) {
            if isStale(date) { sampleState("探测样本已过期", symbol: "clock") }
            else {
                let fraction = Double(successes) / Double(count)
                let percent = fraction.formatted(.percent.precision(.fractionLength(0)))
                HStack(spacing: small ? 3 : 5) {
                    if !small {
                        Image(systemName: "waveform.path.ecg")
                            .foregroundStyle(ink(.teal)).widgetAccentable()
                    }
                    Text(small ? "1 小时成功率" : "近 1 小时成功率")
                    if !small { Text("\(successes)/\(count)").foregroundStyle(.secondary) }
                    Spacer(minLength: 1)
                    Text(verbatim: percent)
                        .font(.system(size: snapshot.trafficEnabled ? (small ? 14 : 17) : 24, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .font(small ? .caption2 : .caption)
                .lineLimit(1).minimumScaleFactor(0.8)
                .accessibilityElement(children: .combine)
            }
        } else { sampleState("等待探测样本", symbol: "waveform.path.ecg") }
    }

    private func sampleState(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
    }

    private func ink(_ color: Color) -> Color { renderingMode == .fullColor ? color : .primary }
    private func isStale(_ date: Date) -> Bool { entry.date.timeIntervalSince(date) >= NetworkEntry.freshness }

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
        .configurationDisplayName("网络概览")
        .description("查看最近的网络、上下行流量和探测成功率。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
