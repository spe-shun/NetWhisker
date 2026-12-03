import Charts
import NetWhiskerCore
import SwiftUI

@MainActor @Observable final class ManagementNavigation {
    var selection: ManagementPage = .overview
}

enum ManagementPage: String, CaseIterable, Identifiable {
    case overview, environment, traffic, quality, dns, modules, settings

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: "监控概览"
        case .environment: "网络环境"
        case .traffic: "实时网速"
        case .quality: "目标可用性"
        case .dns: "DNS 工具"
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
        case .overview: WhiskerPalette.accent
        case .environment: WhiskerPalette.accent
        case .traffic: WhiskerPalette.accent
        case .quality: WhiskerPalette.accent
        case .dns: .secondary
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
            List(selection: $navigation.selection) {
                HStack(spacing: 8) {
                    WhiskerBadge(size: 28)
                    Text("NetWhisker").font(.system(size: 16, weight: .semibold, design: .rounded))
                }
                .accessibilityLabel("NetWhisker 巡网猫")
                .selectionDisabled()
                .padding(.vertical, 5)
                Section("监控") {
                    ForEach([ManagementPage.overview, .traffic, .environment, .quality]) { sidebarItem($0) }
                }
                Section("工具") { sidebarItem(.dns) }
                Section("设置") {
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
                    } else if navigation.selection == .dns {
                        ToolbarItem(placement: .primaryAction) {
                            Button("IP 归属地设置", systemImage: "key") { navigation.selection = .settings }
                                .help("配置 IP 归属地账号").accessibilityIdentifier("location-settings")
                        }
                        if model.dnsEnabled {
                            ToolbarItem(placement: .primaryAction) {
                                Button("刷新配置", systemImage: "arrow.clockwise") {
                                    Task { await model.refreshConfiguration() }
                                }
                                .disabled(model.isLoadingConfiguration || model.isWriting)
                                .help("重新读取系统 DNS 配置")
                            }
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
            OverviewView(dashboard: dashboard, navigation: navigation)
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
                DNSPanel(model: model)
                    .onAppear { model.refreshPresentationDate() }
            } else { disabledPage(.dns) { model.dnsEnabled = true } }
        case .modules:
            modulesPage
        case .settings:
            SettingsView(settings: loginItemSettings, credentials: locationCredentials) { EmptyView() }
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
            Section("当前接口") {
                HStack(spacing: 12) {
                    NetworkEmblem(symbol: "network")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dashboard.environment?.serviceName ?? dashboard.environment?.interfaceName ?? (dashboard.environment == nil ? "正在读取网络" : "无活动接口"))
                            .font(.headline)
                        if let interface = dashboard.environment?.interfaceName {
                            Text(interface).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }.padding(.vertical, 3)
                FactRow("本机 IP", values: dashboard.environment?.addresses ?? [])
            }
            Section("默认路由与解析") {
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
                Label("流速趋势", systemImage: "chart.xyaxis.line").font(.headline)
                Spacer()
                if let name = dashboard.traffic?.interfaceName {
                    Label(name, systemImage: "cable.connector").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                detailButton(.traffic)
            }
            if dashboard.trafficMode == .off {
                statusLabel("网速采集已关闭", symbol: "pause.circle").frame(minHeight: 110)
            } else {
                HStack(spacing: 16) {
                    RateMetric(direction: .download, value: dashboard.traffic?.downloadBytesPerSecond)
                    RateMetric(direction: .upload, value: dashboard.traffic?.uploadBytesPerSecond)
                }
                if dashboard.trafficHistory.count > 1 {
                    TrafficHistoryChart(history: dashboard.trafficHistory, shadeDownload: true)
                        .frame(height: 121)
                } else {
                    statusLabel("等待网速样本", symbol: "clock").frame(height: 84)
                }
            }
        }
        .padding(20)
        .background { MonitorSurface(accent: WhiskerPalette.accent) }
    }

    private var pathCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("当前网络路径", systemImage: "point.topleft.down.to.point.bottomright.curvepath").font(.headline)
                Spacer(minLength: 0)
                detailButton(.environment)
            }
            if !dashboard.environmentEnabled {
                statusLabel("网络环境已关闭", symbol: "pause.circle")
            } else if let environment = dashboard.environment {
                if let interface = environment.interfaceName {
                    VStack(alignment: .leading, spacing: 0) {
                        pathNode(icon: "laptopcomputer", name: environment.serviceName ?? "本机",
                                 value: [interface, environment.addresses.first].compactMap { $0 }.joined(separator: " · "))
                        Rectangle().fill(.quaternary).frame(width: 1, height: 10).padding(.leading, 13)
                        pathNode(icon: "network", name: "默认网关", value: environment.gateways.first ?? "无网关地址")
                    }
                } else { statusLabel("无活动网络接口", symbol: "network.slash") }
            } else { statusLabel("正在读取网络", symbol: "clock") }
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
                Label("目标可用性", systemImage: "waveform.path.ecg").font(.headline)
                Spacer(minLength: 0)
                detailButton(.quality)
            }
            if dashboard.qualityEnabled {
                Text(URL(string: dashboard.qualityTarget)?.host ?? dashboard.qualityTarget)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(dashboard.qualityTarget)
                if let rate = dashboard.quality.successRate {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(rate.formatted(.percent.precision(.fractionLength(0...1))))
                            .font(.system(size: 27, weight: .semibold, design: .rounded)).monospacedDigit()
                        Text("成功率").font(.caption).foregroundStyle(.secondary)
                    }
                    ProgressView(value: rate).progressViewStyle(.linear).tint(.teal)
                    Text("近 1 小时 · \(dashboard.quality.successes)/\(dashboard.quality.attempts) 次成功")
                        .font(.caption).foregroundStyle(.secondary)
                } else { statusLabel("等待检测样本", symbol: "clock") }
            } else {
                statusLabel("定时检测已关闭", symbol: "pause.circle")
                Button(dashboard.qualityTarget.isEmpty ? "设置检测目标…" : "查看检测设置") { navigation.selection = .quality }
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
        }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("查看" + page.title).help("查看" + page.title)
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
            Label(direction.rawValue, systemImage: direction.symbol)
                .foregroundStyle(direction.tint).font(.callout.weight(.medium))
            Text(value.map(MenuRate.format) ?? "—")
                .font(.system(size: 29, weight: .semibold, design: .rounded))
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
                    TrafficHistoryChart(history: dashboard.trafficHistory, shadeDownload: true)
                        .frame(height: 150).padding(.vertical, 10)
                } else {
                    Text("等待网速样本").font(.callout).foregroundStyle(.secondary)
                }
            }
            if let first = dashboard.trafficHistory.first, let last = dashboard.trafficHistory.last {
                Section("当前采样窗口") {
                    FactRow("时段", value: first.sampledAt.formatted(date: .omitted, time: .standard) + " – " + last.sampledAt.formatted(date: .omitted, time: .standard))
                    if let peakDown = dashboard.trafficHistory.map(\.downloadBytesPerSecond).max(),
                       let peakUp = dashboard.trafficHistory.map(\.uploadBytesPerSecond).max() {
                        FactRow("下载峰值", value: MenuRate.format(peakDown))
                        FactRow("上传峰值", value: MenuRate.format(peakUp))
                    }
                }
            }
            Section {
                FactRow("采样接口", value: dashboard.traffic?.interfaceName ?? "—")
                Picker("采集方式", selection: $dashboard.trafficMode) { TrafficModeOptions() }
            }
        }.formStyle(.grouped)
    }
}

struct TrafficHistoryChart: View {
    let history: [NetworkTrafficRate]
    var shadeDownload = false

    var body: some View {
        Chart(history, id: \.sampledAt) { sample in
            if shadeDownload {
                AreaMark(x: .value("时间", sample.sampledAt), y: .value("下载", sample.downloadBytesPerSecond))
                    .foregroundStyle(LinearGradient(colors: [WhiskerPalette.accent.opacity(0.20), .clear], startPoint: .top, endPoint: .bottom))
                    .accessibilityHidden(true)
            }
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
            Section("最近一小时") {
                HStack(spacing: 14) {
                    ZStack {
                        Circle().stroke(.quaternary, lineWidth: 3)
                        if let fraction = dashboard.quality.successRate {
                            Circle().trim(from: 0, to: fraction)
                                .stroke(WhiskerPalette.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        Image(systemName: "waveform.path.ecg").foregroundStyle(WhiskerPalette.accent)
                    }.frame(width: 44, height: 44).padding(2).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("请求成功率").font(.caption).foregroundStyle(.secondary)
                        Text(dashboard.quality.successRate?.formatted(.percent.precision(.fractionLength(0...1))) ?? "—")
                            .font(.system(size: 27, weight: .semibold, design: .rounded)).monospacedDigit()
                    }
                    Spacer()
                    Text("\(dashboard.quality.successes)/\(dashboard.quality.attempts) 次成功")
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }.padding(.vertical, 6)
                if let date = dashboard.quality.lastCheckedAt {
                    FactRow("最近检测", value: date.formatted(date: .abbreviated, time: .standard))
                    if let succeeded = dashboard.quality.lastSucceeded { FactRow("最近结果", value: succeeded ? "成功" : "失败") }
                    if let duration = dashboard.quality.lastLatencyMilliseconds { FactRow("最近请求耗时", value: duration.formatted(.number.precision(.fractionLength(0))) + " ms") }
                } else {
                    FactRow("最近检测", value: dashboard.qualityEnabled ? "等待检测" : "尚无样本")
                }
            }.help("成功率按本目标的 HTTPS HEAD 响应计算，HTTP 2xx 计为成功。")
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
