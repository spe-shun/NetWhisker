import SwiftUI
import AppKit
import DNSViewerCore

struct DNSPanel: View {
    @Bindable var model: AppModel
    let width: CGFloat
    let height: CGFloat
    @State private var showResolvers = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    networkHeader
                    Divider()
                    queryToolbar
                    LazyVStack(spacing: 0) {
                        ForEach(model.rows) { row in
                            DomainResultRow(row: row, model: model)
                            if row.id != model.rows.last?.id { Divider().padding(.horizontal, 16) }
                        }
                        if model.rows.isEmpty {
                            ContentUnavailableView("没有域名", systemImage: "globe").padding()
                        }
                    }
                    if let error = model.editingError { errorText(error) }
                    if !locationErrors.isEmpty {
                        Divider()
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(locationErrors, id: \.text) { error in
                                LocationNotice(location: error)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16).padding(.vertical, 10)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: width, height: height, alignment: .top)
    }

    private var queryToolbar: some View {
        HStack(spacing: 10) {
            Button { DomainEditorWindow.shared.present(model: model, entry: nil) } label: {
                Label("添加域名", systemImage: "plus")
            }.buttonStyle(.borderless)
            Spacer()
            if model.isQuerying {
                Button("取消") { model.cancelAll() }.buttonStyle(.borderless)
            }
            Button("全部查询", systemImage: "arrow.clockwise") { model.queryAll() }
                .buttonStyle(.glassProminent).controlSize(.small)
                .disabled(model.rows.isEmpty)
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var footer: some View {
        HStack {
            Menu {
                Link("Proxycheck", destination: URL(string: "https://proxycheck.io")!)
                Link("DB-IP", destination: URL(string: "https://db-ip.com")!)
                Link("BrowserLeaks", destination: URL(string: "https://browserleaks.com/ip")!)
                Divider()
                Button("退出 DNS Viewer") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多")
            Spacer()
            if model.isLoadingConfiguration { ProgressView().controlSize(.mini) }
            Button { Task { await model.refreshConfiguration() } } label: {
                Label("刷新配置", systemImage: "arrow.clockwise")
            }.buttonStyle(.borderless).help("只读取系统配置，不查询域名或 IP 归属地")
        }.font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var networkHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker("网络服务", selection: $model.selectedServiceID) {
                    if model.configuration?.services.isEmpty != false { Text("无可用服务").tag("") }
                    ForEach(model.configuration?.services ?? [], id: \.id) { service in
                        Text("\(service.name) · \(service.interfaceName)\(service.isEnabled ? "" : "（停用）")").tag(service.id)
                    }
                }.labelsHidden().accessibilityLabel("网络服务").frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(model.isWriting)
                Spacer(minLength: 0)
                Menu("DNS 设置") {
                    if let service = selectedService {
                        Text("\(service.name) · \(service.interfaceName)")
                        Text(service.manualServers.isEmpty ? "手动 DNS：自动" : "手动 DNS：\(service.manualServers.joined(separator: "、"))")
                        Divider()
                    }
                    Button("设为 127.0.0.1") { Task { await model.writeDNS(.loopback) } }
                    Button("恢复自动") { Task { await model.writeDNS(.automatic) } }
                }.menuStyle(.borderlessButton).fixedSize()
                    .disabled(model.configuration == nil || model.selectedServiceID.isEmpty || model.isWriting)
                    .help("修改所选服务的手动 DNS 地址；恢复自动只清除地址覆盖，保留搜索域")
            }
            HStack(spacing: 8) {
                Text("DNS").foregroundStyle(.secondary)
                Text(model.currentDNSServers.isEmpty ? "未读取到地址" : model.currentDNSServers.joined(separator: "、"))
                    .fontDesign(.monospaced).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer(minLength: 0)
                Button { showResolvers.toggle() } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.borderless).help("查看 DNS 配置入口和手动配置")
                    .popover(isPresented: $showResolvers) { resolverDetails }
            }.font(.callout)
            if model.isWriting {
                HStack { ProgressView().controlSize(.small); Text("正在保存并核对配置…") }.font(.caption)
            }
            if let message = model.writeMessage {
                HStack(alignment: .top) {
                    Text(message).font(.caption).textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button { model.clearWriteMessage() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
            }
            if let error = model.configurationError { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
        }.padding(16)
    }
    private var selectedService: NetworkServiceInfo? {
        model.configuration?.services.first { $0.id == model.selectedServiceID }
    }
    private var locationErrors: [IPLocationResult] {
        var errors: [IPLocationResult] = []
        for location in model.rows.compactMap(\.result).flatMap(\.addresses).map(\.location)
        where location.status == .failed || location.status == .rateLimited {
            if !errors.contains(location) { errors.append(location) }
        }
        return errors
    }
    private func errorText(_ message: String) -> some View {
        Text(message).font(.caption).foregroundStyle(.red).padding(12)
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
    @State private var expanded = false
    @State private var showQueryDetails = false
    private var groups: [AddressGroup] { AddressPresentation.groups(row.result?.addresses ?? []) }
    private var count: Int { row.result?.addresses.count ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(row.entry.domain).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                if row.phase.isBusy { ProgressView().controlSize(.mini) }
                if row.isStale { Text("待刷新").font(.caption).foregroundStyle(.orange) }
                if count > 0 {
                    Button { showQueryDetails.toggle() } label: {
                        Text("\(count) IP").font(.caption).monospacedDigit()
                    }.buttonStyle(.borderless).foregroundStyle(.secondary)
                        .help("查看查询时间、耗时和当时的 DNS 配置入口")
                        .popover(isPresented: $showQueryDetails) { queryDetails }
                } else if !isFailed {
                    Text(row.phase.label).font(.caption).foregroundStyle(.tertiary)
                }
                Button {
                    if row.phase.isBusy { model.cancel(row.id) } else { model.query(row.id) }
                } label: { Image(systemName: row.phase.isBusy ? "xmark" : "arrow.clockwise") }
                    .buttonStyle(.borderless).frame(width: 22, height: 22)
                    .help(row.phase.isBusy ? "取消查询" : "查询 \(row.entry.domain)")
                    .accessibilityLabel(row.phase.isBusy ? "取消 \(row.entry.domain)" : "查询 \(row.entry.domain)")
                Menu {
                    Button("编辑") { DomainEditorWindow.shared.present(model: model, entry: row.entry) }
                    Button("删除", role: .destructive) { model.delete(row.id) }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("管理 \(row.entry.domain)")
            }
            if isFailed { Text(row.phase.label).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            if let result = row.result {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                        let previousCount = groups.prefix(index).reduce(0) { $0 + $1.addresses.count }
                        let visible = expanded ? group.addresses : Array(group.addresses.prefix(max(0, 2 - previousCount)))
                        if !visible.isEmpty {
                            addressGroup(group, visible: visible)
                        }
                    }
                    if count > 2 {
                        Button {
                            expanded.toggle()
                        } label: {
                            Label(expanded ? "收起" : "展开其余 \(count - 2) 个地址", systemImage: expanded ? "chevron.up" : "chevron.down")
                                .font(.caption)
                        }.buttonStyle(.borderless)
                    }
                    ForEach(result.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                }
            }
        }.padding(.horizontal, 16).padding(.vertical, 12)
            .onChange(of: row.phase) { _, phase in if phase == .running || phase == .queued { expanded = false } }
    }
    private func addressGroup(_ group: AddressGroup, visible: [AddressResult]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(group.family)
                Text("·")
                Text(group.interface ?? "无路由")
                if group.location.status == .available || group.location.status == .notPublic {
                    Text("·")
                    Text(group.location.text).lineLimit(1).help("IP 归属地：\(group.location.text)")
                }
            }.font(.caption).foregroundStyle(.secondary)
            ForEach(visible) { address in
                HStack(spacing: 8) {
                    Text(address.ip).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    Spacer(minLength: 0)
                    if let url = address.browserLeaksURL {
                        Link(destination: url) { Image(systemName: "arrow.up.right") }
                            .font(.caption2).foregroundStyle(.secondary)
                            .help("在 BrowserLeaks 查看 \(address.ip)")
                    }
                }
            }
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
                .buttonStyle(.borderless).help(location.text)
                .popover(isPresented: $showError) {
                    Text(location.text).font(.callout).textSelection(.enabled).padding(16).frame(width: 340)
                }
        }.font(.caption).foregroundStyle(.secondary)
    }
}
