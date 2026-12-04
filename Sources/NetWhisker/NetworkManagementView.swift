import Charts
import NetWhiskerCore
import SwiftUI

@MainActor @Observable final class ManagementNavigation {
    var selection: ManagementPage = .overview
}

enum ManagementPage: String, CaseIterable, Identifiable {
    case overview, environment, traffic, quality, dns, dnsSettings, modules, settings

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: NSLocalizedString("监控概览", comment: "")
        case .environment: NSLocalizedString("网络环境", comment: "")
        case .traffic: NSLocalizedString("实时网速", comment: "")
        case .quality: NSLocalizedString("目标可用性", comment: "")
        case .dns: NSLocalizedString("DNS 工具", comment: "")
        case .dnsSettings: NSLocalizedString("DNS 配置", comment: "")
        case .modules: NSLocalizedString("模块管理", comment: "")
        case .settings: NSLocalizedString("通用设置", comment: "")
        }
    }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2.fill"
        case .environment: "network"
        case .traffic: "arrow.up.arrow.down"
        case .quality: "waveform.path.ecg"
        case .dns: "point.3.connected.trianglepath.dotted"
        case .dnsSettings: "slider.horizontal.3"
        case .modules: "square.stack.3d.up.fill"
        case .settings: "gearshape.fill"
        }
    }

    var tint: Color {
        switch self {
        case .overview: WhiskerPalette.accent
        case .environment: WhiskerPalette.accent
        case .traffic: WhiskerPalette.accent
        case .quality: WhiskerPalette.accent
        case .dns, .dnsSettings: .secondary
        case .modules: .secondary
        case .settings: .gray
        }
    }
}

struct NetworkManagementView: View {
    @Bindable var model: AppModel
    @Bindable var dashboard: NetworkDashboardModel
    let loginItemSettings: LoginItemSettings
    @Bindable var navigation: ManagementNavigation
    let locationCredentials: LocationCredentialSettings

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(navigation.selection.title)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) { toolbarAction }
                }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 680, minHeight: 460)
    }

    private var sidebar: some View {
        List(selection: $navigation.selection) {
            HStack(spacing: 8) {
                WhiskerBadge(size: 28)
                Text("NetWhisker").font(.system(size: 16, weight: .semibold, design: .rounded))
            }
            .accessibilityLabel(NSLocalizedString("NetWhisker 巡网猫", comment: ""))
            .selectionDisabled()
            .padding(.vertical, 5)
            Section(NSLocalizedString("监控", comment: "")) {
                ForEach([ManagementPage.overview, .traffic, .environment]) { sidebarItem($0) }
            }
            Section(NSLocalizedString("工具", comment: "")) {
                sidebarItem(.quality)
                sidebarItem(.dns)
                sidebarItem(.dnsSettings)
            }
            Section(NSLocalizedString("设置", comment: "")) {
                sidebarItem(.modules)
                sidebarItem(.settings)
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 164, ideal: 195, max: 245)
    }

    @ViewBuilder private var toolbarAction: some View {
        switch navigation.selection {
        case .overview:
            Button(NSLocalizedString("管理模块", comment: ""), systemImage: "slider.horizontal.3") { navigation.selection = .modules }
                .help(NSLocalizedString("管理网络模块", comment: ""))
        case .environment where dashboard.environmentEnabled:
            Button(NSLocalizedString("刷新网络环境", comment: ""), systemImage: "arrow.clockwise") { dashboard.refreshEnvironment() }
                .disabled(dashboard.environmentInspector.isLoading)
                .help(NSLocalizedString("重新读取本机网络环境", comment: "")).accessibilityIdentifier("environment-refresh")
        case .dns:
            Button(NSLocalizedString("IP 归属地设置", comment: ""), systemImage: "key") { navigation.selection = .settings }
                .help(NSLocalizedString("配置 IP 归属地账号", comment: "")).accessibilityIdentifier("location-settings")
        case .dnsSettings where model.dnsEnabled:
            Button(NSLocalizedString("刷新配置", comment: ""), systemImage: "arrow.clockwise") {
                Task { await model.refreshConfiguration() }
            }
            .disabled(model.isLoadingConfiguration || model.isWriting)
            .help(NSLocalizedString("重新读取网络服务的 DNS 配置", comment: ""))
        default:
            EmptyView()
        }
    }

    private func sidebarItem(_ page: ManagementPage) -> some View {
        Label {
            Text(page.title)
        } icon: {
            PageIcon(page: page, size: 22)
        }
        .tag(page)
    }

    @ViewBuilder private var detail: some View {
        switch navigation.selection {
        case .overview:
            OverviewView(dashboard: dashboard, navigation: navigation)
        case .environment:
            if dashboard.environmentEnabled { environmentPage }
            else { disabledPage(.environment) { dashboard.environmentEnabled = true } }
        case .traffic:
            if dashboard.trafficMode != .off { TrafficPage(dashboard: dashboard) }
            else { disabledPage(.traffic) { dashboard.trafficMode = .always } }
        case .quality:
            QualityPage(dashboard: dashboard)
        case .dns:
            if model.dnsEnabled {
                DNSPanel(model: model)
                    .onAppear { model.refreshPresentationDate() }
            } else { disabledPage(.dns) { model.dnsEnabled = true } }
        case .dnsSettings:
            if model.dnsEnabled { DNSSettingsPage(model: model) }
            else { disabledPage(.dnsSettings) { model.dnsEnabled = true } }
        case .modules:
            modulesPage
        case .settings:
            SettingsView(settings: loginItemSettings, credentials: locationCredentials)
                .task { await loginItemSettings.refresh() }
        }
    }

    private func disabledPage(_ page: ManagementPage, enable: @escaping () -> Void) -> some View {
        ContentUnavailableView {
            Label(String(format: NSLocalizedString("%1$@已关闭", comment: ""), "\(page.title)"), systemImage: page.symbol)
        } actions: {
            Button(String(format: NSLocalizedString("启用%1$@", comment: ""), "\(page.title)"), action: enable).buttonStyle(.borderedProminent)
        }
    }

    private var environmentPage: some View {
        NetworkEnvironmentPage(environment: dashboard.environment,
                               details: dashboard.environmentInspector.details,
                               isLoading: dashboard.environmentInspector.isLoading,
                               onWiFiAccessChange: dashboard.refreshEnvironment)
            .onAppear { dashboard.setEnvironmentPageOpen(true) }
            .onDisappear { dashboard.setEnvironmentPageOpen(false) }
    }

    private var modulesPage: some View {
        Form {
            Section {
                Toggle(isOn: $dashboard.environmentEnabled) { moduleLabel(.environment) }
                Picker(selection: $dashboard.trafficMode) { TrafficModeOptions() } label: { moduleLabel(.traffic) }
                LabeledContent {
                    if dashboard.qualityTargets.isEmpty {
                        Button(NSLocalizedString("添加网址…", comment: "")) { navigation.selection = .quality }
                    } else {
                        Toggle(NSLocalizedString("启用连接质量", comment: ""), isOn: $dashboard.qualityEnabled).labelsHidden()
                    }
                } label: { moduleLabel(.quality) }
                Toggle(isOn: $model.dnsEnabled) { moduleLabel(.dns) }.disabled(model.isWriting)
            }
        }
        .toggleStyle(.switch)
        .formStyle(.grouped)
    }

    private func moduleLabel(_ page: ManagementPage) -> some View {
        Label { Text(page.title) } icon: { PageIcon(page: page, size: 26) }
    }
}

private struct PageIcon: View {
    let page: ManagementPage
    let size: CGFloat

    var body: some View {
        Image(systemName: page.symbol)
            .font(.system(size: size * 0.58, weight: .semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(page.tint)
            .frame(width: size, height: size)
            .background(page.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: size * 0.25))
            .accessibilityHidden(true)
    }
}

private struct OverviewView: View {
    let dashboard: NetworkDashboardModel
    let navigation: ManagementNavigation

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                trafficCard
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], alignment: .leading, spacing: 14) {
                    pathCard
                    qualityCard
                }
            }
            .padding(22)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private var trafficCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(NSLocalizedString("流速趋势", comment: ""), systemImage: "chart.xyaxis.line").font(.headline)
                Spacer()
                if let name = dashboard.traffic?.interfaceName {
                    Label(name, systemImage: "cable.connector").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                detailButton(.traffic)
            }
            if dashboard.trafficMode == .off {
                statusLabel(NSLocalizedString("网速采集已关闭", comment: ""), symbol: "pause.circle").frame(minHeight: 110)
            } else {
                HStack(spacing: 16) {
                    RateMetric(direction: .download, value: dashboard.traffic?.downloadBytesPerSecond)
                    RateMetric(direction: .upload, value: dashboard.traffic?.uploadBytesPerSecond)
                }
                if dashboard.trafficHistory.count > 1 {
                    TrafficHistoryChart(history: dashboard.trafficHistory, shadeDownload: true)
                        .frame(height: 121)
                } else {
                    statusLabel(NSLocalizedString("等待网速样本", comment: ""), symbol: "clock").frame(height: 84)
                }
            }
        }
        .padding(20)
        .background { MonitorSurface(accent: WhiskerPalette.accent) }
    }

    private var pathCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(NSLocalizedString("当前网络路径", comment: ""), systemImage: "point.topleft.down.to.point.bottomright.curvepath").font(.headline)
                Spacer(minLength: 0)
                detailButton(.environment)
            }
            if !dashboard.environmentEnabled {
                statusLabel(NSLocalizedString("网络环境已关闭", comment: ""), symbol: "pause.circle")
            } else if let environment = dashboard.environment {
                if let interface = environment.interfaceName {
                    VStack(alignment: .leading, spacing: 0) {
                        pathNode(icon: "laptopcomputer", name: environment.serviceName ?? NSLocalizedString("本机", comment: ""),
                                 value: [interface, environment.addresses.first].compactMap { $0 }.joined(separator: " · "))
                        Rectangle().fill(.quaternary).frame(width: 1, height: 10).padding(.leading, 13)
                        pathNode(icon: "network", name: NSLocalizedString("默认网关", comment: ""), value: environment.gateways.first ?? NSLocalizedString("无网关地址", comment: ""))
                    }
                } else { statusLabel(NSLocalizedString("无活动网络接口", comment: ""), symbol: "network.slash") }
            } else { statusLabel(NSLocalizedString("正在读取网络", comment: ""), symbol: "clock") }
            Spacer(minLength: 0)
        }
        .padding(16).frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
        .background { MonitorSurface() }
    }

    private func pathNode(icon: String, name: String, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 13, weight: .medium))
                .foregroundStyle(WhiskerPalette.accent).frame(width: 27, height: 27)
                .background(WhiskerPalette.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.callout.weight(.medium))
                Text(value).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(value)
            }
        }
    }

    private var qualityCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(NSLocalizedString("目标可用性", comment: ""), systemImage: "waveform.path.ecg").font(.headline)
                Spacer(minLength: 0)
                detailButton(.quality)
            }
            Text(String(format: NSLocalizedString("%1$@ 个网址", comment: ""), "\(dashboard.qualityTargets.count)"))
                .font(.callout).foregroundStyle(.secondary)
            if let rate = dashboard.quality.successRate {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(rate.formatted(.percent.precision(.fractionLength(0...1))))
                        .font(.system(size: 27, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(NSLocalizedString("成功率", comment: "")).font(.caption).foregroundStyle(.secondary)
                }
                ProgressView(value: rate).progressViewStyle(.linear).tint(.teal)
                Text(String(format: NSLocalizedString("近 1 小时 · %1$@/%2$@ 次成功", comment: ""), "\(dashboard.quality.successes)", "\(dashboard.quality.attempts)"))
                    .font(.caption).foregroundStyle(.secondary)
            } else if dashboard.qualityEnabled {
                statusLabel(NSLocalizedString("等待检测样本", comment: ""), symbol: "clock")
            } else {
                statusLabel(NSLocalizedString("定时检测已关闭", comment: ""), symbol: "pause.circle")
                Button(dashboard.qualityTargets.isEmpty ? NSLocalizedString("添加网址…", comment: "") : NSLocalizedString("管理网址", comment: "")) { navigation.selection = .quality }
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .padding(16).frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
        .background { MonitorSurface() }
    }

    private func detailButton(_ page: ManagementPage) -> some View {
        Button { navigation.selection = page } label: {
            Image(systemName: "chevron.forward").font(.caption.bold()).frame(width: 21, height: 21)
        }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(NSLocalizedString("查看", comment: "") + page.title).help(NSLocalizedString("查看", comment: "") + page.title)
    }

    private func statusLabel(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private enum TransferDirection: String, CaseIterable {
    case download = "下载", upload = "上传"
    var tint: Color { self == .download ? WhiskerPalette.accent : .blue }
    var symbol: String { self == .download ? "arrow.down.left" : "arrow.up.right" }
}

private struct RateMetric: View {
    let direction: TransferDirection
    let value: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(NSLocalizedString(direction.rawValue, comment: ""), systemImage: direction.symbol)
                .foregroundStyle(direction.tint).font(.callout.weight(.medium))
            Text(value.map { MenuRate.format($0) } ?? "—")
                .font(.system(size: 29, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TrafficModeOptions: View {
    var body: some View {
        Text(NSLocalizedString("关闭", comment: "")).tag(TrafficSamplingMode.off)
        Text(NSLocalizedString("仅窗口可见时", comment: "")).tag(TrafficSamplingMode.whileVisible)
        Text(NSLocalizedString("持续采集", comment: "")).tag(TrafficSamplingMode.always)
    }
}

private struct TrafficPage: View {
    @Bindable var dashboard: NetworkDashboardModel

    var body: some View {
        Form {
            Section {
                HStack(spacing: 20) {
                    RateMetric(direction: .download, value: dashboard.traffic?.downloadBytesPerSecond)
                    RateMetric(direction: .upload, value: dashboard.traffic?.uploadBytesPerSecond)
                }.padding(.vertical, 7)
                if dashboard.trafficHistory.count > 1 {
                    TrafficHistoryChart(history: dashboard.trafficHistory, shadeDownload: true)
                        .frame(height: 150).padding(.vertical, 10)
                } else {
                    Text(NSLocalizedString("等待网速样本", comment: "")).font(.callout).foregroundStyle(.secondary)
                }
            }
            if let first = dashboard.trafficHistory.first, let last = dashboard.trafficHistory.last {
                Section(NSLocalizedString("当前采样窗口", comment: "")) {
                    FactRow(NSLocalizedString("时段", comment: ""), value: first.sampledAt.formatted(date: .omitted, time: .standard) + " – " + last.sampledAt.formatted(date: .omitted, time: .standard))
                    if let peakDown = dashboard.trafficHistory.map(\.downloadBytesPerSecond).max(),
                       let peakUp = dashboard.trafficHistory.map(\.uploadBytesPerSecond).max() {
                        FactRow(NSLocalizedString("下载峰值", comment: ""), value: MenuRate.format(peakDown))
                        FactRow(NSLocalizedString("上传峰值", comment: ""), value: MenuRate.format(peakUp))
                    }
                }
            }
            Section {
                FactRow(NSLocalizedString("采样接口", comment: ""), value: dashboard.traffic?.interfaceName ?? "—")
                Picker(NSLocalizedString("采集方式", comment: ""), selection: $dashboard.trafficMode) { TrafficModeOptions() }
            }
        }.formStyle(.grouped)
    }
}

struct TrafficHistoryChart: View {
    let history: [NetworkTrafficRate]
    var shadeDownload = false

    var body: some View {
        let end = history.last?.sampledAt ?? .now
        let duration = NetworkDashboardModel.trafficHistoryDuration
        let start = end.addingTimeInterval(-duration)
        let midpoint = end.addingTimeInterval(-duration / 2)
        TrafficHistoryPlot(history: history, window: start...end, shadeDownload: shadeDownload)
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine()
                if let rate = value.as(Double.self) { AxisValueLabel { Text(MenuRate.format(rate)) } }
            } }
            .chartXAxis {
                AxisMarks(values: [start, midpoint, end]) { value in
                    if let date = value.as(Date.self) {
                        let minutes = Int((end.timeIntervalSince(date) / 60).rounded())
                        let anchor: UnitPoint = date == start ? .topLeading : date == end ? .topTrailing : .top
                        AxisValueLabel(anchor: anchor) {
                            Text(minutes == 0 ? NSLocalizedString("现在", comment: "") : String(format: NSLocalizedString("%1$@ 分钟前", comment: ""), "\(minutes)"))
                        }
                    }
                }
            }
    }
}

struct TrafficHistoryPlot: View {
    let history: [NetworkTrafficRate]
    let window: ClosedRange<Date>
    var shadeDownload = false

    var body: some View {
        Chart(history, id: \.sampledAt) { sample in
            if shadeDownload {
                AreaMark(x: .value(NSLocalizedString("时间", comment: ""), sample.sampledAt), y: .value(NSLocalizedString("下载", comment: ""), sample.downloadBytesPerSecond))
                    .foregroundStyle(LinearGradient(colors: [WhiskerPalette.accent.opacity(0.20), .clear], startPoint: .top, endPoint: .bottom))
                    .accessibilityHidden(true)
            }
            ForEach(TransferDirection.allCases, id: \.self) { direction in
                LineMark(x: .value(NSLocalizedString("时间", comment: ""), sample.sampledAt), y: .value(NSLocalizedString("字节/秒", comment: ""), direction == .download ? sample.downloadBytesPerSecond : sample.uploadBytesPerSecond), series: .value(NSLocalizedString("方向", comment: ""), NSLocalizedString(direction.rawValue, comment: "")))
                    .foregroundStyle(direction.tint)
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: direction == .upload ? [5, 3] : []))
            }
        }
        .chartXScale(domain: window, range: .plotDimension)
    }
}

private struct FactRow: View {
    let label: String
    let value: String

    init(_ label: String, value: String) { self.label = label; self.value = value }
    init(_ label: String, values: [String]) { self.init(label, value: values.isEmpty ? "—" : values.joined(separator: "\n")) }

    var body: some View {
        LabeledContent(label) {
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }
}
