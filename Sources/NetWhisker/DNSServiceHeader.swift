import SwiftUI
import NetWhiskerCore

struct DNSServiceHeader: View {
    @Bindable var model: AppModel
    var openTools: (() -> Void)? = nil
    @State private var showResolvers = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let openTools {
                HStack(spacing: 8) {
                    Button(action: openTools) {
                        HStack(spacing: 7) {
                            Label("DNS 工具", systemImage: "point.3.connected.trianglepath.dotted")
                                .font(.callout.weight(.medium))
                            Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help("查看 DNS 服务和域名查询")
                    Spacer()
                    Text(selectedService?.name ?? "未选择服务")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    dnsSettingsButton
                }
            } else {
                serviceSelection
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text("所选服务 DNS").foregroundStyle(.secondary)
                        Text(verbatim: manualConfiguration)
                            .lineLimit(1).truncationMode(.middle)
                            .help(manualConfiguration).textSelection(.enabled)
                    }
                    GridRow {
                        Text("系统 DNS 入口").foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            systemAddressSummary
                            Button { showResolvers.toggle() } label: {
                                Image(systemName: "info.circle")
                                    .foregroundStyle(WhiskerPalette.accent)
                                    .frame(minWidth: 20, minHeight: 20)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("查看 DNS 配置入口")
                            .help("查看系统解析器及其适用的域名、接口")
                            .popover(isPresented: $showResolvers) { resolverDetails }
                        }
                    }
                }
                .font(.callout)
            }
            if model.isWriting {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text("正在保存并核对配置…")
                }.font(.callout)
            }
            if let message = model.writeMessage {
                HStack(alignment: .top) {
                    Text(message).font(.callout).textSelection(.enabled)
                    Spacer(minLength: 4)
                    Button { model.clearWriteMessage() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("关闭配置提示")
                }
            }
            if let error = model.configurationError {
                Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .padding(.horizontal, openTools == nil ? 0 : 18)
        .padding(.top, openTools == nil ? 0 : 8)
        .padding(.bottom, openTools == nil ? 0 : 6)
    }

    private var serviceSelection: some View {
        HStack(spacing: 10) {
            Image(systemName: serviceSymbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(WhiskerPalette.accent)
                .frame(width: 36, height: 36)
                .background(WhiskerPalette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("网络服务").font(.caption).foregroundStyle(.secondary)
                NativeMenuButton(title: selectedService.map(serviceLabel) ?? "选择网络服务",
                                 systemImage: "chevron.down", accessibilityLabel: "网络服务", items: serviceItems)
                    .frame(maxWidth: 230, alignment: .leading).frame(height: 25)
                    .disabled(model.isWriting || model.configuration?.services.isEmpty != false)
                    .help(selectedService.map(serviceLabel) ?? "选择要配置的网络服务")
            }
            Spacer(minLength: 4)
            dnsSettingsButton
        }
    }

    private var dnsSettingsButton: some View {
        NativeMenuButton(systemImage: "slider.horizontal.3", accessibilityLabel: "DNS 设置", items: dnsItems)
            .frame(width: 30, height: 30)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            .disabled(selectedService == nil || model.isWriting)
            .help("修改所选服务的手动 DNS 配置")
    }

    private var selectedService: NetworkServiceInfo? {
        model.configuration?.services.first { $0.id == model.selectedServiceID }
    }

    private func serviceLabel(_ service: NetworkServiceInfo) -> String {
        let name = service.interfaceName.isEmpty ? service.name : service.name + " · " + service.interfaceName
        return service.isEnabled ? name : name + "（停用）"
    }

    private var serviceSymbol: String {
        switch selectedService?.name.lowercased() {
        case "wi-fi", "wifi", "wi‑fi", "无线局域网": "wifi"
        case "ethernet", "以太网": "cable.connector.horizontal"
        default: "network"
        }
    }

    private var manualConfiguration: String {
        guard let service = selectedService else {
            return model.isLoadingConfiguration ? "读取中…" : "未选择服务"
        }
        return service.manualServers.isEmpty ? "自动" : "手动 · " + service.manualServers.joined(separator: "、")
    }

    private var systemAddresses: String {
        guard model.configuration != nil else {
            return model.isLoadingConfiguration ? "读取中…" : "暂无配置"
        }
        let addresses = model.currentDNSServers
        return addresses.isEmpty ? "无服务器地址" : addresses.joined(separator: "、")
    }

    private var systemAddressSummary: some View {
        let addresses = model.currentDNSServers
        return ViewThatFits(in: .horizontal) {
            Text(verbatim: systemAddresses).fixedSize()
            HStack(spacing: 4) {
                Text(verbatim: addresses.first ?? systemAddresses).lineLimit(1).truncationMode(.middle)
                if addresses.count > 1 { Text("+\(addresses.count - 1)").foregroundStyle(.secondary).fixedSize() }
            }
        }
        .fontDesign(.monospaced).textSelection(.enabled).help(systemAddresses)
    }

    private var serviceItems: [NativeMenuItem] {
        (model.configuration?.services ?? []).map { service in
            .action(title: serviceLabel(service), isSelected: service.id == model.selectedServiceID) {
                if model.configuration?.services.contains(where: { $0.id == service.id }) == true {
                    model.selectedServiceID = service.id
                }
            }
        }
    }

    private var dnsItems: [NativeMenuItem] {
        guard let service = selectedService else { return [.label(title: "无可用服务")] }
        let serviceID = service.id
        return [
            .label(title: serviceLabel(service)),
            .label(title: "所选服务 DNS：" + manualConfiguration),
            .separator,
            .action(title: "设为 127.0.0.1") { Task { await model.writeDNS(.loopback, expectedServiceID: serviceID) } },
            .action(title: "恢复自动") { Task { await model.writeDNS(.automatic, expectedServiceID: serviceID) } }
        ]
    }

    private var resolverDetails: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("系统 DNS 配置").font(.headline)
                Text("系统按域名和接口选择解析器。这里列出已配置的入口。")
                    .font(.callout).foregroundStyle(.secondary)
                if let service = selectedService {
                    LabeledContent(service.name + " DNS") {
                        Text(verbatim: manualConfiguration)
                    }.font(.callout)
                }
                if let resolvers = model.configuration?.resolvers, !resolvers.isEmpty {
                    ForEach(resolvers) { resolver in
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            Text(resolver.section).fontWeight(.semibold)
                            if let domain = resolver.domain { Text("域名：\(domain)") }
                            if let interface = resolver.interfaceName { Text("接口：\(interface)") }
                            Text(resolver.nameservers.isEmpty ? "无服务器地址" : resolver.nameservers.joined(separator: "、"))
                                .fontDesign(.monospaced)
                            if !resolver.searchDomains.isEmpty {
                                Text("搜索域：\(resolver.searchDomains.joined(separator: "、"))")
                            }
                        }.font(.callout)
                    }
                } else {
                    Text("暂无解析器记录").font(.callout).foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }.frame(width: 330, height: 320)
    }
}
