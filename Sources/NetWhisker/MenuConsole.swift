import Charts
import SwiftUI
import NetWhiskerCore

struct MenuConsole: View {
    @Bindable var model: AppModel
    @Bindable var dashboard: NetworkDashboardModel
    @Bindable var navigation: PanelNavigation
    let login: LoginItemSettings
    let locationCredentials: LocationCredentialSettings
    let size: CGSize
    let openMain: (ManagementPage) -> Void
    let close: () -> Void
    let resize: () -> Void

    var body: some View {
        Group {
            if navigation.showsDNSDetails && model.dnsEnabled {
                DNSPanel(model: model, menuNavigation: navigation, onClose: close)
                    .opacity(navigation.showsSettings ? 0 : 1)
                    .accessibilityHidden(navigation.showsSettings)
                    .disabled(navigation.showsSettings)
                    .allowsHitTesting(!navigation.showsSettings)
                    .overlay {
                        if navigation.showsSettings { settings }
                    }
            } else if navigation.showsSettings {
                settings
            } else {
                VStack(spacing: 0) {
                    HStack {
                        WhiskerBadge(size: 26)
                        Text("巡网猫").font(.headline)
                        Spacer()
                        Button { navigation.showsSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                            .buttonStyle(.plain).help("控制台设置").accessibilityLabel("控制台设置")
                    }.padding(.horizontal, 18).padding(.vertical, 13)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if dashboard.environmentEnabled {
                                HStack {
                                    Label(networkLabel, systemImage: "network")
                                        .font(.subheadline.weight(.medium)).lineLimit(1)
                                    Spacer()
                                    if let interface = dashboard.environment?.interfaceName {
                                        Text(interface).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            if dashboard.trafficMode != .off {
                                HStack(spacing: 16) {
                                    rate("下载", symbol: "arrow.down.left", color: WhiskerPalette.accent, value: dashboard.traffic?.downloadBytesPerSecond)
                                    rate("上传", symbol: "arrow.up.right", color: .blue, value: dashboard.traffic?.uploadBytesPerSecond)
                                    if dashboard.trafficHistory.count > 1 {
                                        TrafficHistoryChart(history: dashboard.trafficHistory)
                                            .chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 75, height: 28)
                                    }
                                }
                            }
                            qualityLink
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18)
                        .padding(.top, 14)
                        if model.dnsEnabled {
                            DNSServiceHeader(model: model, openTools: { navigation.showsDNSDetails = true })
                        }
                    }.scrollBounceBehavior(.basedOnSize)
                    Divider()
                    HStack {
                        Button { openMain(.overview) } label: { Label("打开监控概览", systemImage: "macwindow") }
                            .buttonStyle(.glass)
                        Spacer()
                        NativeMenuButton(systemImage: "ellipsis.circle", accessibilityLabel: "更多",
                                         items: [.action(title: "退出 NetWhisker") { NSApp.terminate(nil) }])
                            .frame(width: 26, height: 26)
                    }.padding(.horizontal, 14).padding(.vertical, 8)
                }.onExitCommand(perform: close)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .onChange(of: Self.homeHeight(model: model, dashboard: dashboard)) { _, _ in resize() }
        .onChange(of: navigation.showsDNSDetails) { _, _ in resize() }
        .onChange(of: navigation.showsSettings) { _, active in
            resize()
            if active { Task { await login.refresh() } }
        }
        .onChange(of: model.dnsEnabled) { _, enabled in
            if !enabled { navigation.showsDNSDetails = false }
            resize()
        }
        .onReceive(NotificationCenter.default.publisher(for: .dnsPanelCancelRequested)) { _ in
            guard !navigation.showsDNSDetails else { return }
            if navigation.showsSettings { navigation.showsSettings = false } else { close() }
        }
    }

    private var qualityLink: some View {
        let total = dashboard.qualityTargets.count
        let failed = dashboard.qualityTargets.count(where: \.failedOnCurrentPath)
        let summary = dashboard.quality
        return Button {
            openMain(.quality)
        } label: {
            HStack(spacing: 7) {
                Label("目标可用性", systemImage: "waveform.path.ecg")
                Spacer(minLength: 4)
                if dashboard.qualityEnabled || summary.attempts > 0 {
                    if failed > 0 {
                        Text("\(failed)/\(total) 异常").foregroundStyle(.orange)
                    }
                    if let rate = summary.successRate {
                        Text("1 小时成功率 \(rate.formatted(.percent.precision(.fractionLength(0))))")
                    } else {
                        Text("等待样本")
                    }
                } else {
                    Text(total == 0 ? "添加网址" : "\(total) 个网址 · 仅手动")
                }
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
            }
            .font(.subheadline).monospacedDigit().lineLimit(1)
            .foregroundStyle(.secondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(dashboard.qualityEnabled ? "查看各网址的最新结果和最近一小时的请求成功率" : "定时检测已关闭，可打开网址列表手动检测")
        .accessibilityIdentifier("open-quality-targets")
    }

    private var networkLabel: String {
        guard let environment = dashboard.environment else { return "正在读取网络" }
        guard let name = environment.serviceName ?? environment.interfaceName else { return "无活动网络" }
        return name
    }

    static func homeHeight(model: AppModel, dashboard: NetworkDashboardModel) -> CGFloat {
        var height: CGFloat = 138
        if dashboard.environmentEnabled { height += 31 }
        if dashboard.trafficMode != .off { height += 54 }
        if model.dnsEnabled {
            height += 52
            if model.isWriting { height += 30 }
            for message in [model.writeMessage, model.configurationError].compactMap({ $0 }) {
                let text = (message as NSString).boundingRect(with: CGSize(width: 300, height: 240),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: NSFont.preferredFont(forTextStyle: .caption1)])
                height += max(24, ceil(text.height) + 12)
            }
        }
        return min(420, max(134, height))
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { navigation.showsSettings = false } label: {
                Label("设置", systemImage: "chevron.left")
            }.buttonStyle(.plain).font(.headline).padding(16)
            SettingsView(settings: login, credentials: locationCredentials) {
                Section("模块") {
                    Toggle("网络环境", isOn: $dashboard.environmentEnabled)
                    Picker("实时网速", selection: $dashboard.trafficMode) {
                        Text("关闭").tag(TrafficSamplingMode.off)
                        Text("窗口可见时").tag(TrafficSamplingMode.whileVisible)
                        Text("常驻菜单栏").tag(TrafficSamplingMode.always)
                    }
                    Toggle("定时检测网址", isOn: $dashboard.qualityEnabled)
                        .disabled(dashboard.qualityTargets.isEmpty)
                        .help(dashboard.qualityTargets.isEmpty ? "请先在“目标可用性”中添加网址" : "定时检测已保存的网址")
                    Toggle("DNS 工具", isOn: $model.dnsEnabled).disabled(model.isWriting)
                }
            }
        }
        .onExitCommand { navigation.showsSettings = false }
    }

    private func rate(_ title: String, symbol: String, color: Color, value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(color)
            Text(value.map(MenuRate.format) ?? "—")
                .font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum MenuRate {
    static func format(_ bytes: Double) -> String {
        let divisor: Double
        let unit: String
        if bytes >= 1_000_000_000 { divisor = 1_000_000_000; unit = "GB/s" }
        else if bytes >= 1_000_000 { divisor = 1_000_000; unit = "MB/s" }
        else if bytes >= 1_000 { divisor = 1_000; unit = "KB/s" }
        else { divisor = 1; unit = "B/s" }
        let digits = divisor > 1 && bytes < divisor * 10 ? 1 : 0
        return (bytes / divisor).formatted(.number.precision(.fractionLength(digits))) + " " + unit
    }
}
