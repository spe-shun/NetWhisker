import SwiftUI
import AppKit
import DNSViewerCore

private struct DomainEditor: Identifiable {
    let id = UUID()
    var entry: DomainEntry?
}

struct DNSPanel: View {
    @Bindable var model: AppModel
    @State private var editor: DomainEditor?
    @State private var showResolvers = false
    @State private var expanded: Set<UUID> = []

    var body: some View {
        VStack(spacing: 0) {
            configurationControls
                .padding(16)
            Divider()
            HStack {
                Button { editor = DomainEditor() } label: { Label("添加域名", systemImage: "plus") }
                    .buttonStyle(.borderless)
                Spacer()
                if model.isQuerying {
                    Button("取消全部") { model.cancelAll() }.buttonStyle(.borderless)
                }
                Button("全部查询") {
                    expanded.formUnion(model.rows.map(\.id))
                    model.queryAll()
                }
                .buttonStyle(.glassProminent)
                .disabled(model.rows.isEmpty)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.rows) { row in
                        domainRow(row)
                        Divider().padding(.horizontal, 16)
                    }
                    if model.rows.isEmpty {
                        ContentUnavailableView("没有域名", systemImage: "globe")
                            .padding()
                    }
                }
            }
            .frame(minHeight: 180, idealHeight: 380, maxHeight: 440)
            if let error = model.editingError {
                Text(error).foregroundStyle(.red).font(.caption).padding(12)
            }
            Divider()
            HStack {
                Menu {
                    Link("IP 归属地由 DB-IP 提供", destination: URL(string: "https://db-ip.com")!)
                    Link("BrowserLeaks", destination: URL(string: "https://browserleaks.com/ip")!)
                    Divider()
                    Button("退出 DNS Viewer") { NSApplication.shared.terminate(nil) }
                        .keyboardShortcut("q")
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize().help("更多")
                Spacer()
                if model.isLoadingConfiguration { ProgressView().controlSize(.mini) }
                Button { Task { await model.refreshConfiguration() } } label: {
                    Label("刷新配置", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("只读取系统配置，不查询域名或 IP 归属地")
            }
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(width: 580)
        .sheet(item: $editor) { context in
            DomainEditorView(model: model, entry: context.entry)
        }
    }

    private var configurationControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Picker("网络服务", selection: $model.selectedServiceID) {
                    if model.configuration?.services.isEmpty != false {
                        Text("无可用服务").tag("")
                    }
                    ForEach(model.configuration?.services ?? [], id: \.id) { service in
                        Text("\(service.name) · \(service.interfaceName)\(service.isEnabled ? "" : "（停用）")").tag(service.id)
                    }
                }
                .disabled(model.isWriting)
                .labelsHidden()
                .accessibilityLabel("网络服务")
                Spacer(minLength: 0)
                Button("设为 127.0.0.1") { Task { await model.writeDNS(.loopback) } }
                    .help("替换所选服务的手动 DNS 地址列表；系统可能要求授权")
                Button("恢复自动") { Task { await model.writeDNS(.automatic) } }
                    .help("仅清除手动 DNS 地址，保留搜索域；不会恢复历史自定义 DNS")
            }
            .buttonStyle(.glass)
            .disabled(model.configuration == nil || model.selectedServiceID.isEmpty || model.isWriting)
            HStack(alignment: .top, spacing: 8) {
                Text("DNS 配置入口").foregroundStyle(.secondary)
                Text(model.currentDNSServers.isEmpty ? "未读取到地址" : model.currentDNSServers.joined(separator: "、"))
                    .fontDesign(.monospaced).textSelection(.enabled).lineLimit(2)
                Spacer(minLength: 0)
                Button { showResolvers.toggle() } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.borderless).help("查看默认、按域名和按接口的 DNS 配置")
                    .popover(isPresented: $showResolvers) { resolverDetails }
            }
            .font(.caption)
            if let service = model.configuration?.services.first(where: { $0.id == model.selectedServiceID }) {
                HStack(alignment: .top) {
                    Text("手动 DNS").foregroundStyle(.secondary)
                    Text(service.manualServers.isEmpty ? "自动" : service.manualServers.joined(separator: "、"))
                        .textSelection(.enabled)
                }.font(.caption)
            }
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
            if let error = model.configurationError {
                Text(error).foregroundStyle(.red).font(.caption).textSelection(.enabled)
            }
        }
    }

    private var resolverDetails: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("DNS 配置入口").font(.headline)
                Text("此处为系统配置列表，不能据此确定某次查询由哪台服务器响应。路由接口是系统对目标 IP 的路由选择，utun 不代表已确认的代理出口。")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(Array((model.configuration?.resolvers ?? []).enumerated()), id: \.offset) { _, resolver in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(resolver.section).fontWeight(.medium)
                        if let domain = resolver.domain { Text("域名：\(domain)") }
                        if let interface = resolver.interfaceName { Text("接口：\(interface)") }
                        Text(resolver.nameservers.isEmpty ? "无服务器地址" : resolver.nameservers.joined(separator: "、"))
                            .fontDesign(.monospaced)
                        if !resolver.searchDomains.isEmpty { Text("搜索域：\(resolver.searchDomains.joined(separator: "、"))") }
                    }.font(.caption).textSelection(.enabled)
                    Divider()
                }
            }.padding(16)
        }.frame(width: 400, height: 380)
    }

    private func domainRow(_ row: DomainRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    if expanded.contains(row.id) { expanded.remove(row.id) } else { expanded.insert(row.id) }
                } label: {
                    Image(systemName: expanded.contains(row.id) ? "chevron.down" : "chevron.right")
                        .font(.caption).frame(width: 12)
                }.buttonStyle(.plain).accessibilityLabel("展开 \(row.entry.domain)")
                Text(row.entry.domain).fontWeight(.medium).textSelection(.enabled)
                if let result = row.result {
                    Text("\(result.addresses.count) IP").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if row.phase.isBusy { ProgressView().controlSize(.mini) }
                if row.isStale { Text("待刷新").font(.caption).foregroundStyle(.orange) }
                if row.phase.isBusy {
                    Button { model.cancel(row.id) } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.borderless).help("取消查询")
                }
                Button {
                    expanded.insert(row.id); model.query(row.id)
                } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("查询 \(row.entry.domain)")
                    .accessibilityLabel("查询 \(row.entry.domain)")
                Menu {
                    Button("编辑") { editor = DomainEditor(entry: row.entry) }
                    Button("删除", role: .destructive) { model.delete(row.id) }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).fixedSize()
            }
            HStack(spacing: 8) {
                Text(row.phase.label)
                    .foregroundStyle(isFailed(row.phase) ? Color.red : Color.secondary)
                if let date = row.queriedAt {
                    Text(date, style: .time)
                    if let result = row.result { Text(String(format: "%.2f 秒", result.elapsed)).help("包括本机调度、缓存、路由及归属地查询的总耗时") }
                }
            }.font(.caption).foregroundStyle(.secondary).padding(.leading, 20)
            if expanded.contains(row.id), let result = row.result {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        Text("DNS 配置入口").foregroundStyle(.secondary)
                        Text(row.dnsServers.isEmpty ? "未记录" : row.dnsServers.joined(separator: "、")).textSelection(.enabled)
                    }.font(.caption)
                    ForEach(result.addresses) { address in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(address.family).foregroundStyle(.secondary).font(.caption)
                                Text(address.ip).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                                Spacer(minLength: 0)
                                Text(address.interface ?? "无路由").font(.caption).foregroundStyle(.secondary)
                                if let url = address.browserLeaksURL {
                                    Link(destination: url) { Image(systemName: "arrow.up.right.square") }.help("在 BrowserLeaks 查看 \(address.ip)")
                                }
                            }
                            LocationView(location: address.location)
                            if let error = address.routeError { Text(error).font(.caption).foregroundStyle(.orange) }
                        }
                    }
                    ForEach(result.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                }.padding(.leading, 20)
            }
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }
    private func isFailed(_ phase: QueryPhase) -> Bool { if case .failed = phase { return true }; return false }
}

private struct DomainEditorView: View {
    let model: AppModel
    let entry: DomainEntry?
    @Environment(\.dismiss) private var dismiss
    @State private var value = ""
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(entry == nil ? "添加域名" : "编辑域名").font(.headline)
            TextField("域名", text: $value, prompt: Text("example.com"))
                .textFieldStyle(.roundedBorder).onSubmit(save)
                .help("只填写域名，不包含 https://、路径或端口")
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: save).keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
            }
        }.padding(20).frame(width: 350)
            .onAppear { value = entry?.domain ?? "" }
    }
    private func save() {
        do { try model.saveDomain(value, id: entry?.id); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

private struct LocationView: View {
    let location: IPLocationResult
    @State private var showError = false
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text("IP 归属地：\(summary)").textSelection(.enabled)
            if location.status == .failed || location.status == .rateLimited {
                Button { showError.toggle() } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.borderless).help(location.text)
                    .popover(isPresented: $showError) {
                        Text(location.text).font(.callout).textSelection(.enabled).padding(16).frame(width: 360)
                    }
            }
        }.font(.caption).foregroundStyle(.secondary)
    }
    private var summary: String {
        switch location.status {
        case .failed: "查询失败"
        case .rateLimited: "服务暂时限制访问"
        case .available, .notPublic: location.text
        }
    }
}
