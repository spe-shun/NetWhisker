import SwiftUI
import DNSViewerCore

struct MenuConsole: View {
    @Bindable var model: AppModel
    @Bindable var dashboard: NetworkDashboardModel
    @Bindable var navigation: PanelNavigation
    let login: LoginItemSettings
    let size: CGSize
    let openMain: () -> Void
    let close: () -> Void
    let resize: () -> Void

    var body: some View {
        Group {
            if navigation.showsDNSDetails && model.dnsEnabled {
                DNSPanel(model: model, navigation: navigation, loginItemSettings: login,
                         width: size.width, height: size.height, onClose: close,
                         onOpenSettings: { navigation.showsSettings = true },
                         onBack: { navigation.showsDNSDetails = false })
                    .opacity(navigation.showsSettings ? 0 : 1)
                    .accessibilityHidden(navigation.showsSettings)
                    .allowsHitTesting(!navigation.showsSettings)
                    .overlay {
                        if navigation.showsSettings { settings }
                    }
            } else if navigation.showsSettings {
                settings
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Image(systemName: "network").foregroundStyle(.tint)
                        Text("网络控制台").font(.headline)
                        Spacer()
                        Button { navigation.showsSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                            .buttonStyle(.plain).help("控制台设置").accessibilityLabel("控制台设置")
                    }.padding(.horizontal, 18).padding(.vertical, 13)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if Self.showsNetworkRow(model: model, dashboard: dashboard) {
                                Label(networkLabel,
                                      systemImage: "point.3.connected.trianglepath.dotted")
                                    .font(.subheadline.weight(.medium)).lineLimit(1)
                            }
                            if dashboard.trafficMode != .off {
                                HStack(spacing: 16) {
                                    rate("下载", symbol: "arrow.down", color: .teal, value: dashboard.traffic?.downloadBytesPerSecond)
                                    rate("上传", symbol: "arrow.up", color: .blue, value: dashboard.traffic?.uploadBytesPerSecond)
                                }
                            }
                            if dashboard.qualityEnabled {
                                HStack {
                                    Label("HTTPS 成功率", systemImage: "waveform.path.ecg")
                                    Spacer()
                                    Text(dashboard.quality.successRate?.formatted(.percent.precision(.fractionLength(0))) ?? "等待样本")
                                        .foregroundStyle(.secondary).monospacedDigit()
                                }.font(.subheadline).help(dashboard.qualityTarget)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18)
                        .padding(.top, Self.showsNetworkRow(model: model, dashboard: dashboard) || dashboard.trafficMode != .off || dashboard.qualityEnabled ? 14 : 0)
                        if model.dnsEnabled {
                            DNSServiceHeader(model: model)
                            Button {
                                navigation.showsDNSDetails = true
                            } label: {
                                HStack {
                                    Label("域名查询", systemImage: "globe")
                                    Spacer()
                                    Text("\(model.rows.count)").foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right").font(.caption2)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).padding(.horizontal, 18).padding(.vertical, 7)
                        } else if !dashboard.environmentEnabled && dashboard.trafficMode == .off && !dashboard.qualityEnabled {
                            Text("所有模块均已关闭").foregroundStyle(.secondary).padding()
                        }
                    }.scrollBounceBehavior(.basedOnSize)
                    Divider()
                    HStack {
                        Button(action: openMain) { Label("打开网络管理", systemImage: "macwindow") }
                            .buttonStyle(.glass)
                        Spacer()
                        NativeMenuButton(systemImage: "ellipsis.circle", accessibilityLabel: "更多",
                                         items: [.action(title: "退出 DNS Viewer") { NSApp.terminate(nil) }])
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

    private var networkLabel: String {
        guard let environment = dashboard.environment else { return "正在读取网络" }
        guard let name = environment.serviceName ?? environment.interfaceName else { return "无活动网络" }
        return "当前网络 · " + name
    }

    private static func showsNetworkRow(model: AppModel, dashboard: NetworkDashboardModel) -> Bool {
        guard dashboard.environmentEnabled else { return false }
        guard model.dnsEnabled, let active = dashboard.environment, let interface = active.interfaceName,
              let selected = model.configuration?.services.first(where: { $0.id == model.selectedServiceID }) else { return true }
        return selected.interfaceName != interface || (active.serviceName != nil && selected.name != active.serviceName)
    }

    static func homeHeight(model: AppModel, dashboard: NetworkDashboardModel) -> CGFloat {
        let networkRow = showsNetworkRow(model: model, dashboard: dashboard)
        var height: CGFloat = 96
        if networkRow { height += 30 }
        if dashboard.trafficMode != .off { height += 54 }
        if dashboard.qualityEnabled { height += 30 }
        if model.dnsEnabled {
            height += 112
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
            Form {
                Section {
                    Toggle("网络环境", isOn: $dashboard.environmentEnabled)
                    Picker("实时网速", selection: $dashboard.trafficMode) {
                        Text("关闭").tag(TrafficSamplingMode.off)
                        Text("窗口可见时").tag(TrafficSamplingMode.whileVisible)
                        Text("常驻菜单栏").tag(TrafficSamplingMode.always)
                    }
                    Toggle("连接质量", isOn: $dashboard.qualityEnabled)
                        .disabled(dashboard.qualityTarget.isEmpty)
                        .help(dashboard.qualityTarget.isEmpty ? "请先在网络管理的“连接质量”页面保存 HTTPS 检测地址" : dashboard.qualityTarget)
                    Toggle("DNS 管理", isOn: $model.dnsEnabled).disabled(model.isWriting)
                }
                Section { LoginItemControls(settings: login) }
            }.formStyle(.grouped).toggleStyle(.switch).scrollContentBackground(.hidden)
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
