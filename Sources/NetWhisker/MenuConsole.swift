import Charts
import NetWhiskerCore
import SwiftUI

struct MenuConsole: View {
    private static let trafficHeight: CGFloat = 63
    private static let connectionHeight: CGFloat = 110
    private static let dnsHeight: CGFloat = 48

    static func preferredSize(showsConnection: Bool) -> CGSize {
        CGSize(width: 360, height: trafficHeight + 1 + (showsConnection ? connectionHeight : dnsHeight))
    }

    let model: AppModel
    let dashboard: NetworkDashboardModel
    let size: CGSize
    let openMain: () -> Void
    let openDNSSettings: () -> Void
    let close: () -> Void

    private var horizontalInset: CGFloat { size.width < 300 ? 10 : 14 }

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
                rate(NSLocalizedString("下载", comment: ""), symbol: "arrow.down.left", color: WhiskerPalette.accent, value: dashboard.traffic?.downloadBytesPerSecond)
                rate(NSLocalizedString("上传", comment: ""), symbol: "arrow.up.right", color: .blue, value: dashboard.traffic?.uploadBytesPerSecond)
                if dashboard.trafficMode == .off {
                    Text(NSLocalizedString("已关闭", comment: "")).font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel(NSLocalizedString("实时网速已关闭", comment: ""))
                } else {
                    let history = dashboard.menuTrafficHistory
                    if history.count > 1 {
                        MenuTrafficChart(history: history)
                            .frame(width: min(88, max(24, (size.width - 188) / 2)))
                    }
                }
            }
            .padding(.horizontal, horizontalInset)
            .frame(height: Self.trafficHeight)
            Divider().padding(.horizontal, horizontalInset)
            if dashboard.environmentEnabled {
                VStack(alignment: .leading, spacing: MenuConnectionRow.spacing) {
                    MenuConnectionSummary(details: dashboard.menuConnectionDetails,
                                          isLoading: dashboard.isLoadingMenuConnection, width: size.width,
                                          openMain: openMain)
                    dnsControls.frame(height: MenuConnectionRow.height)
                }
                .padding(.horizontal, horizontalInset)
                .frame(height: Self.connectionHeight)
            } else {
                dnsControls
                    .padding(.horizontal, horizontalInset)
                    .frame(height: Self.dnsHeight)
            }
        }
    }

    private var dnsControls: some View {
        HStack(spacing: 7) {
            QuickDNSRow(model: model, dashboard: dashboard, openSettings: openDNSSettings)
            if !dashboard.environmentEnabled {
                Divider().frame(height: 14).accessibilityHidden(true)
                MenuOpenWindowButton(action: openMain)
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

enum MenuConnectionRow {
    static let height: CGFloat = 24
    static let spacing: CGFloat = 3
}

struct MenuAddressLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(width: 33, alignment: .leading)
    }
}

private struct QuickDNSRow: View {
    let model: AppModel
    let dashboard: NetworkDashboardModel
    let openSettings: () -> Void
    @State private var writeFeedback: String?
    @State private var showsFeedback = false

    private var addresses: [String] { model.configuration?.defaultDNSServers ?? [] }

    private var currentAdapter: NetworkServiceInfo? {
        guard model.configurationError == nil, let service = model.configuration?.currentAdapterService else { return nil }
        if dashboard.environmentEnabled, let connection = dashboard.menuConnectionDetails,
           connection.interfaceName != service.interfaceName { return nil }
        return service
    }

    var body: some View {
        HStack(spacing: 8) {
            if dashboard.environmentEnabled {
                MenuAddressLabel(title: "DNS")
            } else {
                Label("DNS", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.callout.weight(.medium)).fixedSize()
            }
            addressSummary
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("menu-dns-address")
            if model.dnsEnabled {
                if model.isWriting {
                    ProgressView().controlSize(.mini).accessibilityLabel(NSLocalizedString("正在保存 DNS", comment: ""))
                } else if let feedback = writeFeedback {
                    Button { showsFeedback.toggle() } label: {
                        Image(systemName: "info.circle").frame(width: 20, height: 24)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(feedback).accessibilityLabel(NSLocalizedString("DNS 操作结果，", comment: "") + feedback)
                    .popover(isPresented: $showsFeedback) {
                        Text(feedback).font(.callout).textSelection(.enabled).padding(12).frame(maxWidth: 300)
                    }
                }
                NativeMenuButton(systemImage: "arrow.left.arrow.right", accessibilityLabel: NSLocalizedString("切换当前网卡的 DNS", comment: ""),
                                 items: menuItems)
                    .frame(width: MenuConnectionRow.height, height: MenuConnectionRow.height)
                    .accessibilityIdentifier("menu-dns-switch")
                    .disabled(model.isWriting)
                    .help(NSLocalizedString("切换当前网卡的 DNS", comment: ""))
            }
        }
        .onChange(of: currentAdapter?.id) {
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
            Text(NSLocalizedString("已关闭", comment: "")).font(.callout).foregroundStyle(.secondary)
        } else if let error = model.configurationError {
            Label(NSLocalizedString("读取失败", comment: ""), systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(.orange).help(error).accessibilityLabel(error)
        } else if let first = addresses.first {
            let allAddresses = addresses.joined(separator: "、")
            ViewThatFits(in: .horizontal) {
                Text(verbatim: allAddresses).fixedSize()
                HStack(spacing: 4) {
                    Text(verbatim: first).lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.82)
                    if addresses.count > 1 {
                        Text("+\(addresses.count - 1)").font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary).fixedSize()
                    }
                }
            }
            .font(.callout.monospaced()).textSelection(.enabled)
            .help(String(format: NSLocalizedString("系统默认 DNS：%1$@\n特定域名或接口可能使用其他解析器。", comment: ""), "\(allAddresses)"))
            .accessibilityElement(children: .ignore).accessibilityLabel(allAddresses)
            .accessibilityAddTraits(.isStaticText)
        } else {
            Text(model.isLoadingConfiguration ? NSLocalizedString("读取中…", comment: "") : NSLocalizedString("未获取到地址", comment: ""))
                .font(.callout).foregroundStyle(.secondary)
                .help(NSLocalizedString("系统当前未提供默认 DNS 地址", comment: ""))
        }
    }

    private var menuItems: [NativeMenuItem] {
        var items: [NativeMenuItem]
        if let service = currentAdapter {
            let selected = DNSWriteAction.allCases.first { $0.manualServers == service.manualServers }
            items = dnsPresetItems(selectedAction: selected) { action in
                write(action, serviceID: service.id)
            }
        } else {
            items = [.label(title: model.isLoadingConfiguration ? NSLocalizedString("正在读取网卡…", comment: "") : NSLocalizedString("未识别到可配置的当前网卡", comment: ""))]
        }
        return items + [
            .separator,
            .action(title: NSLocalizedString("DNS 配置…", comment: ""), systemImage: "slider.horizontal.3") { openSettings() }
        ]
    }

    private func write(_ action: DNSWriteAction, serviceID: String) {
        writeFeedback = nil
        showsFeedback = false
        Task {
            guard currentAdapter?.id == serviceID else {
                writeFeedback = DNSConfigurationError.adapterChanged.localizedDescription
                return
            }
            await model.writeCurrentAdapterDNS(action, expectedServiceID: serviceID)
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
        let legend = String(format: NSLocalizedString("参考线从下到上为 0 B/s、%1$@、%2$@", comment: ""), "\(MenuRate.format(middle))", "\(topLabel)")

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
        .accessibilityLabel(String(format: NSLocalizedString("最近 1 分钟网速趋势，%1$@ 个样本。%2$@", comment: ""), "\(history.count)", "\(legend)"))
        .help(NSLocalizedString("最近 1 分钟\n", comment: "") + legend)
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
