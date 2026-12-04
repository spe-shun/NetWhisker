import Charts
import NetWhiskerCore
import SwiftUI

struct MenuConsole: View {
    private static let connectionHeight: CGFloat = 92

    static func preferredSize(showsConnection: Bool) -> CGSize {
        CGSize(width: 360, height: showsConnection ? 113 + connectionHeight : 112)
    }

    let model: AppModel
    let dashboard: NetworkDashboardModel
    let size: CGSize
    let openMain: () -> Void
    let close: () -> Void

    var body: some View {
        Group {
            if size.height < Self.preferredSize(showsConnection: dashboard.environmentEnabled).height {
                ScrollView { rows }
            } else {
                rows
            }
        }
        .frame(width: size.width, height: size.height)
        .onExitCommand(perform: close)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            HStack(spacing: size.width < 300 ? 6 : 12) {
                rate("下载", symbol: "arrow.down.left", color: WhiskerPalette.accent, value: dashboard.traffic?.downloadBytesPerSecond)
                rate("上传", symbol: "arrow.up.right", color: .blue, value: dashboard.traffic?.uploadBytesPerSecond)
                if dashboard.trafficMode == .off {
                    Text("已关闭").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("实时网速已关闭")
                } else {
                    let history = dashboard.menuTrafficHistory
                    if history.count > 1 {
                        MenuTrafficChart(history: history)
                            .frame(width: min(70, max(24, (size.width - 220) / 2)))
                    }
                }
                Button(action: openMain) {
                    Image(systemName: "macwindow")
                        .frame(width: 24, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("打开 NetWhisker").accessibilityIdentifier("menu-open-app")
                .help("打开 NetWhisker")
            }
            .padding(.horizontal, size.width < 300 ? 10 : 14)
            .frame(height: 63)
            Divider()
            QuickDNSRow(model: model)
                .padding(.horizontal, 14)
                .frame(height: 48)
            if dashboard.environmentEnabled {
                Divider()
                MenuConnectionSummary(details: dashboard.menuConnectionDetails,
                                      isLoading: dashboard.isLoadingMenuConnection, width: size.width)
                    .frame(height: Self.connectionHeight)
            }
        }
    }

    private func rate(_ title: String, symbol: String, color: Color, value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(color)
            Text(value.map { MenuRate.format($0) } ?? "—")
                .font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.76)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct QuickDNSRow: View {
    let model: AppModel
    @State private var writeFeedback: String?
    @State private var showsFeedback = false

    private var addresses: [String] { model.configuration?.defaultDNSServers ?? [] }
    private var primaryService: NetworkServiceInfo? { model.configuration?.primaryService }

    var body: some View {
        HStack(spacing: 7) {
            Label("DNS", systemImage: "point.3.connected.trianglepath.dotted")
                .font(.callout.weight(.medium)).fixedSize()
            addressSummary
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("menu-dns-address")
            if model.dnsEnabled {
                if model.isWriting {
                    ProgressView().controlSize(.mini).accessibilityLabel("正在保存 DNS")
                } else if let feedback = writeFeedback {
                    Button { showsFeedback.toggle() } label: {
                        Image(systemName: "info.circle").frame(width: 20, height: 24)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(feedback).accessibilityLabel("DNS 操作结果，" + feedback)
                    .popover(isPresented: $showsFeedback) {
                        Text(feedback).font(.callout).textSelection(.enabled).padding(12).frame(maxWidth: 300)
                    }
                }
                NativeMenuButton(title: "切换", systemImage: "chevron.down", accessibilityLabel: "切换当前网络 DNS",
                                 items: menuItems)
                    .frame(width: 51, height: 26)
                    .padding(.leading, 5).padding(.trailing, 2)
                    .background(WhiskerPalette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                    .disabled(primaryService == nil || model.configurationError != nil || model.isWriting)
                    .help(primaryService.map { "切换 " + $0.name + " 的 DNS" } ?? "未能确认当前网络服务")
            }
        }
        .onChange(of: primaryService?.id) {
            writeFeedback = nil
            showsFeedback = false
        }
        .onChange(of: model.dnsEnabled) {
            writeFeedback = nil
            showsFeedback = false
        }
    }

    @ViewBuilder private var addressSummary: some View {
        if !model.dnsEnabled {
            Text("已关闭").font(.callout).foregroundStyle(.secondary)
        } else if let error = model.configurationError {
            Label("读取失败", systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(.orange).help(error).accessibilityLabel(error)
        } else if let first = addresses.first {
            let allAddresses = addresses.joined(separator: "、")
            ViewThatFits(in: .horizontal) {
                Text(verbatim: allAddresses).fixedSize()
                HStack(spacing: 4) {
                    Text(verbatim: first).lineLimit(1).truncationMode(.middle)
                    if addresses.count > 1 {
                        Text("+\(addresses.count - 1)").font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary).fixedSize()
                    }
                }
            }
            .font(.callout.monospaced()).textSelection(.enabled)
            .help("系统默认 DNS：\(allAddresses)\n特定域名或接口可能使用其他解析器。")
            .accessibilityElement(children: .ignore).accessibilityLabel(allAddresses)
            .accessibilityAddTraits(.isStaticText)
        } else {
            Text(model.isLoadingConfiguration ? "读取中…" : "未获取到地址")
                .font(.callout).foregroundStyle(.secondary)
                .help("系统当前未提供默认 DNS 地址")
        }
    }

    private var menuItems: [NativeMenuItem] {
        guard let service = primaryService else { return [] }
        let serviceName = service.interfaceName.isEmpty ? service.name : service.name + " · " + service.interfaceName
        var items: [NativeMenuItem] = [.label(title: serviceName)]
        for address in addresses { items.append(.label(title: "系统 DNS：" + address)) }
        items.append(.separator)
        return items + dnsPresetItems(for: service) { action in
            write(action, serviceID: service.id)
        }
    }

    private func write(_ action: DNSWriteAction, serviceID: String) {
        writeFeedback = nil
        Task {
            await model.writePrimaryDNS(action, expectedServiceID: serviceID)
            writeFeedback = model.writeMessage
        }
    }
}

struct MenuTrafficChart: View {
    let history: [NetworkTrafficRate]

    var body: some View {
        let peak = history.reduce(0.0) { max($0, $1.downloadBytesPerSecond, $1.uploadBytesPerSecond) }
        let halfPeak = max(1, peak / 2)
        let magnitude = pow(10.0, floor(log10(halfPeak)))
        let middle = ceil(halfPeak / magnitude) * magnitude
        let top = 2 * middle
        let topLabel = MenuRate.format(top)
        let end = history.last?.sampledAt ?? .now
        let start = end.addingTimeInterval(-NetworkDashboardModel.menuTrafficHistoryDuration)
        let legend = "参考线从下到上为 0 B/s、\(MenuRate.format(middle))、\(topLabel)"

        VStack(alignment: .trailing, spacing: 2) {
            ViewThatFits(in: .horizontal) {
                Text(topLabel).fixedSize()
                Text(MenuRate.format(top, compact: true))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .font(.system(size: 10, weight: .medium)).monospacedDigit()
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)

            TrafficHistoryPlot(history: history, window: start...end)
                .chartXAxis(.hidden)
                .chartYScale(domain: 0...top, range: .plotDimension(padding: 1))
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, middle, top]) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75))
                            .foregroundStyle(Color(nsColor: .labelColor).opacity(0.32))
                    }
                }
                .frame(height: 28)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel("最近 1 分钟网速趋势，\(history.count) 个样本。\(legend)")
        .help("最近 1 分钟\n" + legend)
    }
}

enum MenuRate {
    static func format(_ bytes: Double, compact: Bool = false) -> String {
        let divisor: Double
        let unit: String
        if bytes >= 1_000_000_000 { divisor = 1_000_000_000; unit = "GB/s" }
        else if bytes >= 1_000_000 { divisor = 1_000_000; unit = "MB/s" }
        else if bytes >= 1_000 { divisor = 1_000; unit = "KB/s" }
        else { divisor = 1; unit = "B/s" }
        let digits = divisor > 1 && bytes < divisor * 10 ? 1 : 0
        let scaled = bytes / divisor
        if compact {
            return scaled.formatted(.number.grouping(.never).precision(.fractionLength(0...digits))) + unit.prefix(1)
        }
        return scaled.formatted(.number.precision(.fractionLength(digits))) + " " + unit
    }
}
