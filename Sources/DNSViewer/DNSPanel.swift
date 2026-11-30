import SwiftUI
import AppKit
import DNSViewerCore

struct DNSPanel: View {
    @Bindable var model: AppModel
    let width: CGFloat
    let height: CGFloat
    @State private var showResolvers = false

    var body: some View {
        let errors = locationErrors
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    networkHeader
                    queryToolbar
                    // This small editable list deliberately uses eager layout. Native menus
                    // are built on click, outside SwiftUI's popup/scroll layout transactions.
                    VStack(spacing: 6) {
                        ForEach(model.rows) { row in
                            DomainResultRow(row: row, model: model)
                        }
                        if model.rows.isEmpty {
                            ContentUnavailableView("没有域名", systemImage: "globe").padding()
                        }
                    }.padding(.horizontal, 14).padding(.bottom, 12)
                    if let error = model.editingError {
                        Text(error).font(.caption).foregroundStyle(.red).padding(12)
                    }
                    if !errors.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(errors, id: \.text) { LocationNotice(location: $0) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18).padding(.bottom, 12)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .frame(width: width, height: height, alignment: .top)
    }

    private var networkHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                NetworkEmblem(symbol: serviceSymbol)
                VStack(alignment: .leading, spacing: 2) {
                    NativeMenuButton(title: selectedService.map { "\($0.name) · \($0.interfaceName)" } ?? "选择网络服务",
                                     systemImage: "chevron.down", accessibilityLabel: "网络服务", items: serviceItems)
                        .frame(height: 24).frame(maxWidth: .infinity, alignment: .leading)
                        .disabled(model.isWriting || model.configuration?.services.isEmpty != false)
                    HStack(spacing: 6) {
                        Text("DNS").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                        Text(model.currentDNSServers.isEmpty ? "未读取到地址" : model.currentDNSServers.joined(separator: "、"))
                            .font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                        Button { showResolvers.toggle() } label: {
                            Image(systemName: "info.circle").font(.system(size: 11))
                        }.buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel("查看 DNS 配置入口").help("查看 DNS 配置入口和手动配置")
                            .popover(isPresented: $showResolvers) { resolverDetails }
                    }.padding(.leading, 2)
                }
                Spacer(minLength: 0)
                NativeMenuButton(systemImage: "slider.horizontal.3", accessibilityLabel: "DNS 设置", items: dnsItems)
                    .frame(width: 30, height: 30)
                    .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                    .disabled(model.configuration == nil || model.selectedServiceID.isEmpty || model.isWriting)
                    .help("修改所选服务的手动 DNS 地址")
            }
            if model.isWriting {
                HStack { ProgressView().controlSize(.small); Text("正在保存并核对配置…") }.font(.caption)
            }
            if let message = model.writeMessage {
                HStack(alignment: .top) {
                    Text(message).font(.caption).textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button { model.clearWriteMessage() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("关闭配置提示")
                }
            }
            if let error = model.configurationError { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
        }.padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
    }

    private var queryToolbar: some View {
        HStack(spacing: 10) {
            Button { DomainEditorWindow.shared.present(model: model, entry: nil) } label: {
                Label("添加域名", systemImage: "plus.circle.fill")
                    .font(.system(size: 12, weight: .medium))
            }.buttonStyle(.plain).foregroundStyle(.secondary)
            Spacer()
            if model.isQuerying {
                Button("取消") { model.cancelAll() }.buttonStyle(.plain).font(.caption)
            }
            Button("全部查询", systemImage: "arrow.clockwise") { model.queryAll() }
                .buttonStyle(.glassProminent).controlSize(.small)
                .disabled(model.rows.isEmpty)
        }.padding(.horizontal, 18).padding(.vertical, 12)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            NativeMenuButton(systemImage: "ellipsis.circle", accessibilityLabel: "更多", items: [
                .action(title: "Proxycheck") { open("https://proxycheck.io") },
                .action(title: "DB-IP") { open("https://db-ip.com") },
                .action(title: "BrowserLeaks", systemImage: "arrow.up.right.square") { open("https://browserleaks.com/ip") },
                .separator,
                .action(title: "退出 DNS Viewer") { NSApplication.shared.terminate(nil) }
            ]).frame(width: 26, height: 26).help("更多")
            Spacer()
            if model.isLoadingConfiguration { ProgressView().controlSize(.mini) }
            Button { Task { await model.refreshConfiguration() } } label: {
                Label("刷新配置", systemImage: "arrow.clockwise")
            }.buttonStyle(.plain).help("只读取系统配置，不查询域名或 IP 归属地")
        }.font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 5)
            .overlay(alignment: .top) { Rectangle().fill(.primary.opacity(0.06)).frame(height: 0.5) }
    }
    private func open(_ string: String) { if let url = URL(string: string) { NSWorkspace.shared.open(url) } }
    private var selectedService: NetworkServiceInfo? {
        model.configuration?.services.first { $0.id == model.selectedServiceID }
    }
    private var serviceSymbol: String {
        let name = selectedService?.name.lowercased() ?? ""
        return name.contains("wi-fi") || name.contains("wifi") ? "wifi" : "network"
    }
    private var serviceItems: [NativeMenuItem] {
        (model.configuration?.services ?? []).map { service in
            .action(title: "\(service.name) · \(service.interfaceName)\(service.isEnabled ? "" : "（停用）")",
                    isSelected: service.id == model.selectedServiceID) { model.selectedServiceID = service.id }
        }
    }
    private var dnsItems: [NativeMenuItem] {
        guard let serviceID = selectedService?.id else { return [.label(title: "无可用服务")] }
        var items: [NativeMenuItem] = []
        if let service = selectedService {
            items += [.label(title: "\(service.name) · \(service.interfaceName)"),
                      .label(title: service.manualServers.isEmpty ? "手动 DNS：自动" : "手动 DNS：\(service.manualServers.joined(separator: "、"))"), .separator]
        }
        return items + [
            .action(title: "设为 127.0.0.1") { Task { await model.writeDNS(.loopback, expectedServiceID: serviceID) } },
            .action(title: "恢复自动") { Task { await model.writeDNS(.automatic, expectedServiceID: serviceID) } }
        ]
    }
    private var locationErrors: [IPLocationResult] {
        var errors: [IPLocationResult] = []
        for location in model.rows.compactMap(\.result).flatMap(\.addresses).map(\.location)
        where location.status == .failed || location.status == .rateLimited {
            if !errors.contains(location) { errors.append(location) }
        }
        return errors
    }
    private var resolverDetails: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("DNS 配置入口").font(.headline)
                Text("这是系统配置列表，不能确定单次查询的实际响应者。路由接口也不能证明最终代理出口。")
                    .font(.caption).foregroundStyle(.secondary)
                if let service = selectedService {
                    Text("\(service.name) 手动 DNS：\(service.manualServers.isEmpty ? "自动" : service.manualServers.joined(separator: "、"))")
                        .font(.caption).textSelection(.enabled)
                }
                ForEach(Array((model.configuration?.resolvers ?? []).enumerated()), id: \.offset) { _, resolver in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(resolver.section).fontWeight(.medium)
                        if let domain = resolver.domain { Text("域名：\(domain)") }
                        if let interface = resolver.interfaceName { Text("接口：\(interface)") }
                        Text(resolver.nameservers.isEmpty ? "无服务器地址" : resolver.nameservers.joined(separator: "、")).fontDesign(.monospaced)
                        if !resolver.searchDomains.isEmpty { Text("搜索域：\(resolver.searchDomains.joined(separator: "、"))") }
                    }.font(.caption).textSelection(.enabled)
                    Divider()
                }
            }.padding(16)
        }.frame(width: 360, height: 340)
    }
}
private struct DomainResultRow: View {
    let row: DomainRow
    let model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var expanded = false
    @State private var showQueryDetails = false
    private var count: Int { row.result?.addresses.count ?? 0 }

    var body: some View {
        let groups = AddressPresentation.groups(row.result?.addresses ?? [])
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                DomainGlyph(domain: row.entry.domain)
                Text(row.entry.domain).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    .textSelection(.enabled).help(row.entry.domain)
                Spacer(minLength: 2)
                if row.phase.isBusy { ProgressView().controlSize(.mini) }
                if row.isStale { Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange).help("待刷新").accessibilityLabel("待刷新") }
                if count > 0 {
                    Button { showQueryDetails.toggle() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.teal).accessibilityHidden(true)
                            Text("\(count) IP").monospacedDigit()
                        }.font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(.teal.opacity(0.07), in: Capsule())
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("查看查询时间、耗时和当时的 DNS 配置入口")
                        .popover(isPresented: $showQueryDetails) { queryDetails }
                } else if !isFailed && !row.phase.isBusy {
                    Text(row.phase.label).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Button {
                    if row.phase.isBusy { model.cancel(row.id) } else { model.query(row.id) }
                } label: {
                    Image(systemName: row.phase.isBusy ? "xmark" : "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium)).frame(width: 24, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(row.phase.isBusy ? "取消查询" : "查询 \(row.entry.domain)")
                    .accessibilityLabel(row.phase.isBusy ? "取消 \(row.entry.domain)" : "查询 \(row.entry.domain)")
                NativeMenuButton(systemImage: "ellipsis", accessibilityLabel: "管理 \(row.entry.domain)", items: [
                    .action(title: "编辑", systemImage: "pencil") { DomainEditorWindow.shared.present(model: model, entry: row.entry) },
                    .action(title: "删除", systemImage: "trash") { model.delete(row.id) }
                ]).frame(width: 22, height: 26)
            }
            if isFailed {
                Label(row.phase.label, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
            if let result = row.result {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                        let previousCount = groups.prefix(index).reduce(0) { $0 + $1.addresses.count }
                        let visible = expanded ? group.addresses : Array(group.addresses.prefix(max(0, 2 - previousCount)))
                        if !visible.isEmpty { addressGroup(group, visible: visible) }
                    }
                    if count > 2 {
                        Button { expanded.toggle() } label: {
                            Label(expanded ? "收起" : "展开其余 \(count - 2) 个地址", systemImage: expanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11, weight: .medium)).padding(.vertical, 2)
                        }.buttonStyle(.plain).foregroundStyle(.blue)
                    }
                    ForEach(result.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                }.padding(.leading, 4).padding(.bottom, 2)
            }
        }.padding(.horizontal, 10).padding(.vertical, 9)
            .background {
                RoundedRectangle(cornerRadius: 13)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(reduceTransparency ? 1 : colorScheme == .dark ? 0.5 : 0.74))
            }
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(contrast == .increased ? 0.3 : 0.055), lineWidth: 0.5) }
            .onChange(of: row.phase) { _, phase in if phase == .running || phase == .queued { expanded = false } }
    }
    private func addressGroup(_ group: AddressGroup, visible: [AddressResult]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(group.family).font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(group.family == "IPv6" ? .purple : .blue)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background((group.family == "IPv6" ? Color.purple : Color.blue).opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                Label(group.interface ?? "无路由", systemImage: "arrow.triangle.branch")
                Spacer(minLength: 0)
            }.font(.system(size: 10)).foregroundStyle(.secondary)
            if group.location.status == .available || group.location.status == .notPublic {
                Label(group.location.text, systemImage: "mappin.and.ellipse")
                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
                    .help("IP 归属地：\(group.location.text)")
            }
            VStack(spacing: 0) {
                ForEach(visible) { address in
                    HStack(spacing: 8) {
                        Circle().fill(.secondary.opacity(0.3)).frame(width: 3, height: 3).accessibilityHidden(true)
                        Text(address.ip).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                            .lineLimit(1).minimumScaleFactor(0.8).help(address.ip)
                        Spacer(minLength: 0)
                        if let url = address.browserLeaksURL {
                            Link(destination: url) { Image(systemName: "arrow.up.right").frame(width: 20, height: 20) }
                                .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                                .accessibilityLabel("在 BrowserLeaks 查看 \(address.ip)")
                                .help("在 BrowserLeaks 查看 \(address.ip)")
                        }
                    }.frame(minHeight: 22)
                }
            }.padding(.horizontal, 8).padding(.vertical, 4)
                .background(.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 7))
            if let error = group.routeError { Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
        }
    }
    private var isFailed: Bool { if case .failed = row.phase { return true }; return false }
    private var queryDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let date = row.queriedAt { Text(date, format: .dateTime.hour().minute().second()) }
            if let result = row.result { Text(String(format: "查询总耗时 %.2f 秒", result.elapsed)) }
            Text("DNS 配置入口：\(row.dnsServers.isEmpty ? "未记录" : row.dnsServers.joined(separator: "、"))")
        }.font(.caption).textSelection(.enabled).padding(14).frame(maxWidth: 320)
    }
}

private struct LocationNotice: View {
    let location: IPLocationResult
    @State private var showError = false
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle")
            Text(location.status == .rateLimited ? "IP 归属地服务暂时限制访问" : "部分 IP 归属地查询失败")
            Button { showError.toggle() } label: { Image(systemName: "info.circle") }
                .buttonStyle(.plain).help(location.text).accessibilityLabel("查看归属地错误")
                .popover(isPresented: $showError) {
                    Text(location.text).font(.callout).textSelection(.enabled).padding(16).frame(width: 340)
                }
        }.font(.caption).foregroundStyle(.secondary)
    }
}
