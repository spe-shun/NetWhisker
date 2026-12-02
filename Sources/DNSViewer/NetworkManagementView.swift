import Charts
import DNSViewerCore
import SwiftUI

@MainActor @Observable final class ManagementNavigation {
    var selection: ManagementPage = .overview
}

enum ManagementPage: String, CaseIterable, Identifiable {
    case overview, environment, traffic, quality, dns, modules, settings

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: "网络概览"
        case .environment: "网络环境"
        case .traffic: "实时网速"
        case .quality: "连接质量"
        case .dns: "DNS 管理"
        case .modules: "模块管理"
        case .settings: "通用设置"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2.fill"
        case .environment: "network"
        case .traffic: "arrow.up.arrow.down"
        case .quality: "waveform.path.ecg"
        case .dns: "point.3.connected.trianglepath.dotted"
        case .modules: "square.stack.3d.up.fill"
        case .settings: "gearshape.fill"
        }
    }

    var tint: Color {
        switch self {
        case .overview: .blue
        case .environment: .teal
        case .traffic: .indigo
        case .quality: .green
        case .dns: .orange
        case .modules: .purple
        case .settings: .gray
        }
    }
}

struct NetworkManagementView: View {
    @Bindable var model: AppModel
    @Bindable var dashboard: NetworkDashboardModel
    let loginItemSettings: LoginItemSettings
    @Bindable var navigation: ManagementNavigation
    @State private var domainNavigation = PanelNavigation()

    var body: some View {
        NavigationSplitView {
            List(selection: $navigation.selection) {
                sidebarItem(.overview)
                Section("网络") {
                    ForEach([ManagementPage.environment, .traffic, .quality, .dns]) { sidebarItem($0) }
                }
                Section("偏好设置") {
                    sidebarItem(.modules)
                    sidebarItem(.settings)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 164, ideal: 195, max: 245)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(navigation.selection.title)
                .toolbar {
                    if navigation.selection == .overview {
                        ToolbarItem(placement: .primaryAction) {
                            Button("管理模块", systemImage: "slider.horizontal.3") { navigation.selection = .modules }
                                .help("管理网络模块")
                        }
                    }
                }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 680, minHeight: 460)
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
            OverviewView(model: model, dashboard: dashboard, navigation: navigation)
        case .environment:
            if dashboard.environmentEnabled { environmentPage }
            else { disabledPage(.environment) { dashboard.environmentEnabled = true } }
        case .traffic:
            if dashboard.trafficMode != .off { TrafficPage(dashboard: dashboard) }
            else { disabledPage(.traffic) { dashboard.trafficMode = .whileVisible } }
        case .quality:
            QualityPage(dashboard: dashboard)
        case .dns:
            if model.dnsEnabled {
                GeometryReader { proxy in
                    DNSPanel(model: model, navigation: domainNavigation, loginItemSettings: loginItemSettings,
                             width: proxy.size.width, height: proxy.size.height, onClose: {},
                             onOpenSettings: { navigation.selection = .settings }, isManagementWindow: true)
                }
                .frame(maxWidth: 770)
                .onAppear { model.refreshPresentationDate() }
            } else { disabledPage(.dns) { model.dnsEnabled = true } }
        case .modules:
            modulesPage
        case .settings:
            SettingsView(settings: loginItemSettings)
                .task { await loginItemSettings.refresh() }
        }
    }

    private func disabledPage(_ page: ManagementPage, enable: @escaping () -> Void) -> some View {
        ContentUnavailableView {
            Label("\(page.title)已关闭", systemImage: page.symbol)
        } actions: {
            Button("启用\(page.title)", action: enable).buttonStyle(.borderedProminent)
        }
    }

    private var environmentPage: some View {
        Form {
            Section("当前连接") {
                FactRow("网络服务", value: dashboard.environment?.serviceName ?? "—")
                FactRow("主接口", value: dashboard.environment?.interfaceName ?? (dashboard.environment == nil ? "等待读取" : "无活动接口"))
            }
            Section("网络地址") {
                FactRow("本机 IP", values: dashboard.environment?.addresses ?? [])
                FactRow("网关", values: dashboard.environment?.gateways ?? [])
                FactRow("DNS 服务器", values: dashboard.environment?.dnsServers ?? [])
            }
        }
        .formStyle(.grouped)
    }

    private var modulesPage: some View {
        Form {
            Section {
                Toggle(isOn: $dashboard.environmentEnabled) { moduleLabel(.environment) }
                Picker(selection: $dashboard.trafficMode) { TrafficModeOptions() } label: { moduleLabel(.traffic) }
                LabeledContent {
                    if dashboard.qualityTarget.isEmpty {
                        Button("设置检测地址…") { navigation.selection = .quality }
                    } else {
                        Toggle("启用连接质量", isOn: $dashboard.qualityEnabled).labelsHidden()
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
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(page.tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.25))
            .accessibilityHidden(true)
    }
}

private struct OverviewView: View {
    let model: AppModel
    let dashboard: NetworkDashboardModel
    let navigation: ManagementNavigation
    @ScaledMetric private var spacing: CGFloat = 14

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Button { navigation.selection = .environment } label: {
                    HStack(spacing: 14) {
                        Image(systemName: connectionSymbol)
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(.teal)
                            .frame(width: 50, height: 50)
                            .background(.teal.opacity(0.12), in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(connectionTitle).font(.title2.weight(.semibold))
                            if let connectionDetail { Text(connectionDetail).foregroundStyle(.secondary).font(.callout) }
                        }
                        Spacer()
                        Image(systemName: "chevron.forward").foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 9) {
                    Text("实时网速").font(.headline)
                    Button { navigation.selection = .traffic } label: {
                        VStack(alignment: .leading, spacing: 16) {
                            HStack(spacing: spacing) {
                                RateMetric(direction: .download, value: dashboard.traffic?.downloadBytesPerSecond)
                                Divider().padding(.vertical, 7)
                                RateMetric(direction: .upload, value: dashboard.traffic?.uploadBytesPerSecond)
                            }
                            if dashboard.trafficHistory.count > 1 {
                                TrafficHistoryChart(history: dashboard.trafficHistory)
                                    .chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 42)
                            }
                        }
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background { Surface() }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if dashboard.traffic == nil {
                        Text(dashboard.trafficMode == .off ? "网速采集已关闭" : "等待网速样本")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 9) {
                    Text("网络状态").font(.headline)
                    VStack(spacing: 0) {
                        summaryRow(.quality, value: qualityText)
                        Divider().padding(.leading, 57)
                        summaryRow(.dns, value: dnsText)
                    }.background { Surface() }
                }
            }
            .padding(28)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var connectionTitle: String {
        guard dashboard.environmentEnabled else { return "网络环境已关闭" }
        guard let environment = dashboard.environment else { return "正在读取网络环境" }
        return environment.serviceName ?? environment.interfaceName ?? "无活动网络接口"
    }

    private var connectionSymbol: String {
        if let service = dashboard.environment?.serviceName?.lowercased(), service.contains("wi-fi") || service.contains("wifi") { return "wifi" }
        return "network"
    }

    private var connectionDetail: String? {
        guard let environment = dashboard.environment, dashboard.environmentEnabled else { return nil }
        let parts = [environment.interfaceName, environment.addresses.first].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }

    private var qualityText: String {
        guard dashboard.qualityEnabled else { return "已关闭" }
        guard let rate = dashboard.quality.successRate else { return "等待检测" }
        return "\(rate.formatted(.percent.precision(.fractionLength(0...1)))) 成功"
    }

    private var dnsText: String {
        guard model.dnsEnabled else { return "已关闭" }
        if model.configurationError != nil { return "读取失败" }
        let servers = model.currentDNSServers
        guard let first = servers.first else { return model.isLoadingConfiguration ? "正在读取" : "无服务器地址" }
        return servers.count == 1 ? first : "\(servers.count) 个服务器地址"
    }

    private func summaryRow(_ page: ManagementPage, value: String) -> some View {
        Button { navigation.selection = page } label: {
            HStack(spacing: 12) {
                PageIcon(page: page, size: 30)
                Text(page.title).fontWeight(.medium)
                Spacer(minLength: 12)
                Text(value).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16).padding(.vertical, 12).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct Surface: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08), lineWidth: 1) }
    }
}

private enum TransferDirection: String, CaseIterable {
    case download = "下载", upload = "上传"
    var tint: Color { self == .download ? .teal : .blue }
    var symbol: String { self == .download ? "arrow.down.left" : "arrow.up.right" }
}

private struct RateMetric: View {
    let direction: TransferDirection
    let value: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(direction.rawValue, systemImage: direction.symbol)
                .foregroundStyle(direction.tint).font(.callout.weight(.medium))
            Text(value.map(MenuRate.format) ?? "—")
                .font(.system(.title2, design: .rounded, weight: .semibold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TrafficModeOptions: View {
    var body: some View {
        Text("关闭").tag(TrafficSamplingMode.off)
        Text("仅窗口可见时").tag(TrafficSamplingMode.whileVisible)
        Text("持续采集").tag(TrafficSamplingMode.always)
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
                    TrafficHistoryChart(history: dashboard.trafficHistory)
                        .frame(height: 150).padding(.vertical, 10)
                } else {
                    Text("等待网速样本").font(.callout).foregroundStyle(.secondary)
                }
            }
            Section {
                FactRow("采样接口", value: dashboard.traffic?.interfaceName ?? "—")
                Picker("采集方式", selection: $dashboard.trafficMode) { TrafficModeOptions() }
            }
        }.formStyle(.grouped)
    }
}

private struct TrafficHistoryChart: View {
    let history: [NetworkTrafficRate]
    var body: some View {
        Chart(history, id: \.sampledAt) { sample in
            ForEach(TransferDirection.allCases, id: \.self) { direction in
                LineMark(x: .value("时间", sample.sampledAt), y: .value("字节/秒", direction == .download ? sample.downloadBytesPerSecond : sample.uploadBytesPerSecond), series: .value("方向", direction.rawValue))
                    .foregroundStyle(direction.tint)
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: direction == .upload ? [5, 3] : []))
            }
        }
        .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
            AxisGridLine()
            if let rate = value.as(Double.self) { AxisValueLabel { Text(MenuRate.format(rate)) } }
        } }
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) { value in
            if let date = value.as(Date.self) { AxisValueLabel { Text(date, format: .dateTime.minute().second()) } }
        } }
    }
}

private struct QualityPage: View {
    @Bindable var dashboard: NetworkDashboardModel
    @State private var address = ""
    @State private var invalidAddress = false

    var body: some View {
        Form {
            Section("检测设置") {
                LabeledContent("检测地址") {
                    TextField("检测地址", text: $address, prompt: Text(verbatim: "https://example.com"))
                        .labelsHidden().multilineTextAlignment(.leading)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 340)
                        .onSubmit(saveAddress)
                        .onChange(of: address) { invalidAddress = false }
                    Button("保存", action: saveAddress).disabled(address == dashboard.qualityTarget)
                }
                if invalidAddress { Text("请输入有效的 HTTPS 地址。").font(.callout).foregroundStyle(.red) }
                Toggle("定时检测", isOn: $dashboard.qualityEnabled)
                    .toggleStyle(.switch)
                    .disabled(dashboard.qualityTarget.isEmpty || (!dashboard.qualityEnabled && address != dashboard.qualityTarget))
                    .help("每分钟向已保存的地址发送一次 HTTPS HEAD 请求")
            }
            Section("最近一小时") {
                FactRow("请求成功率", value: dashboard.quality.successRate?.formatted(.percent.precision(.fractionLength(0...1))) ?? "—")
                FactRow("成功 / 总次数", value: "\(dashboard.quality.successes) / \(dashboard.quality.attempts)")
                if let date = dashboard.quality.lastCheckedAt {
                    FactRow("最近检测", value: date.formatted(date: .abbreviated, time: .standard))
                    if let succeeded = dashboard.quality.lastSucceeded { FactRow("最近结果", value: succeeded ? "成功" : "失败") }
                    if let duration = dashboard.quality.lastLatencyMilliseconds { FactRow("最近请求耗时", value: duration.formatted(.number.precision(.fractionLength(0))) + " ms") }
                } else {
                    FactRow("最近检测", value: dashboard.qualityEnabled ? "等待检测" : "尚无样本")
                }
            }.help("成功率按本目标的 HTTPS HEAD 响应计算，HTTP 2xx 计为成功。")
        }
        .formStyle(.grouped)
        .onAppear { address = dashboard.qualityTarget }
    }

    private func saveAddress() {
        if dashboard.setQualityTarget(address) { address = dashboard.qualityTarget; invalidAddress = false }
        else { invalidAddress = true }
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
