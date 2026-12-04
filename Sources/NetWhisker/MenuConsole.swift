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
                rate("下载", symbol: "arrow.down.left", color: WhiskerPalette.accent, value: dashboard.traffic?.downloadBytesPerSecond)
                rate("上传", symbol: "arrow.up.right", color: .blue, value: dashboard.traffic?.uploadBytesPerSecond)
                if dashboard.trafficMode == .off {
                    Text("已关闭").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("实时网速已关闭")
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
                VStack(alignment: .leading, spacing: 3) {
                    MenuConnectionSummary(details: dashboard.menuConnectionDetails,
                                          isLoading: dashboard.isLoadingMenuConnection, width: size.width)
                    dnsControls.frame(height: 26)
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
            QuickDNSRow(model: model, alignsWithAddresses: dashboard.environmentEnabled, openSettings: openDNSSettings)
            Divider().frame(height: 14).accessibilityHidden(true)
            Button(action: openMain) {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 24, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("打开主窗口")
            .accessibilityIdentifier("menu-open-app")
            .help("打开 NetWhisker 主窗口")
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
    let alignsWithAddresses: Bool
    let openSettings: () -> Void
    @State private var writeFeedback: String?
    @State private var showsFeedback = false

    private var addresses: [String] { model.configuration?.defaultDNSServers ?? [] }

    var body: some View {
        HStack(spacing: 8) {
            if alignsWithAddresses {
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
                NativeMenuButton(systemImage: "arrow.left.arrow.right", accessibilityLabel: "切换当前网络 DNS",
                                 items: menuItems)
                    .frame(width: 26, height: 26)
                    .background(WhiskerPalette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityIdentifier("menu-dns-switch")
                    .disabled(model.isWriting)
                    .help("切换当前网卡或系统 DNS")
            }
        }
        .onChange(of: model.configuration?.currentAdapterService?.id) {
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
                    Text(verbatim: first).lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.82)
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
        let adapter = model.configuration?.currentAdapterService
        let services = model.configuration?.systemServices ?? []
        let serviceIDs = services.map(\.id)
        let adapterItems = adapter.map { service in
            dnsPresetItems(for: [service]) { action in
                write { await model.writeCurrentAdapterDNS(action, expectedServiceID: service.id) }
            }
        } ?? []
        let systemItems = dnsPresetItems(for: services) { action in
            write { await model.writeSystemDNS(action, expectedServiceIDs: serviceIDs) }
        }
        return [
            .submenu(title: "当前网卡", subtitle: adapter == nil ? "未确定可配置的网卡" : "仅应用到当前网卡",
                     isEnabled: adapter != nil, items: adapterItems),
            .submenu(title: "系统 DNS", subtitle: services.isEmpty ? "没有可配置的网络服务" : "当前网络位置 · \(services.count) 个服务",
                     isEnabled: !services.isEmpty, items: systemItems),
            .separator,
            .action(title: "DNS 配置…", systemImage: "slider.horizontal.3") { openSettings() }
        ]
    }

    private func write(_ apply: @escaping @MainActor () async -> Void) {
        writeFeedback = nil
        showsFeedback = false
        Task {
            await apply()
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
