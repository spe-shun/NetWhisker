import SwiftUI
import AppKit
import NetWhiskerCore

@MainActor @Observable final class PanelNavigation {
    var showsSettings = false
    var showsDNSDetails = false
}

struct DNSPanel: View {
    @Bindable var model: AppModel
    @Bindable var navigation: PanelNavigation
    let loginItemSettings: LoginItemSettings
    let width: CGFloat
    let height: CGFloat
    let onClose: () -> Void
    let onOpenSettings: () -> Void
    var isManagementWindow = false
    var onBack: (() -> Void)?
    @State private var draft: DomainDraft?
    @State private var scrollRequest: EditorScrollRequest?
    @FocusState private var editorFocused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            domainPage
                .opacity(navigation.showsSettings ? 0 : 1)
                .allowsHitTesting(!navigation.showsSettings)
                .disabled(navigation.showsSettings)
                .accessibilityHidden(navigation.showsSettings)
            if navigation.showsSettings {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Button(action: returnToDomains) {
                            Image(systemName: "chevron.left").frame(width: 26, height: 26)
                        }.buttonStyle(.plain).help("返回域名列表").accessibilityLabel("返回域名列表")
                        Text("设置").font(.headline)
                        Spacer()
                    }.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
                    SettingsView(settings: loginItemSettings)
                }
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .onChange(of: navigation.showsSettings) { _, isShowing in
            if isShowing { editorFocused = false }
        }
        .onExitCommand(perform: cancelOrClose)
        .onReceive(NotificationCenter.default.publisher(for: .dnsPanelCancelRequested)) { _ in if !isManagementWindow { cancelOrClose() } }
    }

    private var domainPage: some View {
        let errors = locationErrors
        return VStack(spacing: 0) {
            if let onBack {
                HStack {
                    Button(action: onBack) { Label("控制台", systemImage: "chevron.left") }
                        .buttonStyle(.plain)
                    Spacer()
                }.padding(.horizontal, 16).padding(.top, 12)
            }
            DNSServiceHeader(model: model)
            queryToolbar
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 6) {
                        if let draft, draft.entryID == nil { editor.id(draft.id) }
                        // Eager layout avoids the previous popup/lazy-stack update loop.
                        ForEach(model.rows) { row in
                            if draft?.entryID == row.id {
                                editor.id(row.id)
                            } else {
                                DomainResultRow(row: row, model: model, isVisible: !navigation.showsSettings, canEdit: draft == nil,
                                                edit: { beginEditing(row.entry) })
                            }
                        }
                        if model.rows.isEmpty && draft == nil {
                            ContentUnavailableView("没有域名", systemImage: "globe").padding()
                        }
                        if let error = model.editingError {
                            Text(error).font(.caption).foregroundStyle(.red).padding(10)
                        }
                        if let error = model.queryStorageError {
                            Text(error).font(.caption).foregroundStyle(.red).padding(10)
                        }
                        ForEach(errors, id: \.text) { LocationNotice(location: $0, isVisible: !navigation.showsSettings).padding(.vertical, 6) }
                    }
                    .padding(.horizontal, 14).padding(.top, 2).padding(.bottom, 12)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(minHeight: 0, maxHeight: .infinity)
                .clipped()
                .task(id: scrollRequest?.id) {
                    guard let request = scrollRequest else { return }
                    await Task.yield()
                    guard !Task.isCancelled, !navigation.showsSettings else { return }
                    scroll.scrollTo(request.target, anchor: .center)
                    if request.focusEditor && draft?.id == request.target { editorFocused = true }
                }
            }
            if !isManagementWindow { footer }
        }
    }

    private func returnToDomains() {
        navigation.showsSettings = false
        model.refreshPresentationDate()
        if let id = draft?.id { scrollRequest = EditorScrollRequest(target: id, focusEditor: true) }
    }
    private func cancelOrClose() {
        if navigation.showsSettings { returnToDomains() }
        else if draft?.confirmDeletion == true { setDeleteConfirmation(false) }
        else if draft != nil { cancelEditing() }
        else { onClose() }
    }

    @ViewBuilder private var editor: some View {
        if let draft {
            InlineDomainEditor(value: Binding(get: { self.draft?.value ?? "" }, set: {
                // AppKit can commit the same field value when a button takes focus.
                // That commit must not clear the button's freshly updated error/confirmation.
                guard self.draft?.id == draft.id, self.draft?.value != $0 else { return }
                self.draft?.value = $0
                self.draft?.error = nil
            }), focus: $editorFocused, originalDomain: draft.originalDomain, error: draft.error,
            iconData: model.rows.first(where: { $0.id == draft.entryID })?.siteIconData,
            isLoadingIcon: model.rows.first(where: { $0.id == draft.entryID })?.isLoadingIcon ?? false,
            refreshIcon: { if let id = draft.entryID { model.refreshSiteIcon(id) } },
            confirmDeletion: draft.confirmDeletion, save: saveEditing, cancel: cancelEditing,
            requestDelete: { setDeleteConfirmation(true) },
            cancelDelete: { setDeleteConfirmation(false) }, delete: deleteEditing)
        }
    }

    private func beginEditing(_ entry: DomainEntry?) {
        guard draft == nil else { editorFocused = true; return }
        draft = DomainDraft(entry: entry)
        if let id = draft?.id { scrollRequest = EditorScrollRequest(target: id, focusEditor: true) }
    }
    private func cancelEditing() { editorFocused = false; draft = nil; scrollRequest = nil }
    private func setDeleteConfirmation(_ value: Bool) {
        draft?.confirmDeletion = value
        if let id = draft?.id { scrollRequest = EditorScrollRequest(target: id, focusEditor: !value) }
    }
    private func saveEditing() {
        guard let draft, !draft.confirmDeletion else { return }
        do {
            try model.saveDomain(draft.value, id: draft.entryID)
            let savedID = draft.entryID ?? model.rows.last?.id
            cancelEditing()
            if let savedID { scrollRequest = EditorScrollRequest(target: savedID, focusEditor: false) }
        } catch {
            self.draft?.error = error.localizedDescription
            scrollRequest = EditorScrollRequest(target: draft.id, focusEditor: true)
        }
    }
    private func deleteEditing() {
        guard let id = draft?.entryID else { return }
        model.delete(id)
        if !model.rows.contains(where: { $0.id == id }) { cancelEditing() }
        else { draft?.error = model.editingError; model.editingError = nil }
    }

    private var queryToolbar: some View {
        HStack(spacing: 10) {
            Button { beginEditing(nil) } label: {
                Label("添加域名", systemImage: "plus.circle.fill")
                    .font(.system(size: 12, weight: .medium))
            }.buttonStyle(.plain).foregroundStyle(.secondary).disabled(draft != nil)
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
                .action(title: "退出 NetWhisker") { NSApplication.shared.terminate(nil) }
            ]).frame(width: 26, height: 26).help("更多")
            Button(action: onOpenSettings) {
                Image(systemName: "gearshape").frame(width: 26, height: 26)
            }.buttonStyle(.plain).help("设置").accessibilityLabel("设置")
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
    private var locationErrors: [IPLocationResult] {
        var errors: [IPLocationResult] = []
        for location in model.rows.compactMap(\.result).flatMap(\.addresses).map(\.location)
        where location.status == .failed || location.status == .rateLimited {
            if !errors.contains(location) { errors.append(location) }
        }
        return errors
    }
}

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
                            Image(systemName: "chevron.forward").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help("查看 DNS 服务和域名查询")
                    Spacer()
                    Text(selectedService?.name ?? "未选择服务").font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                    dnsSettingsButton
                }
            } else {
                HStack(spacing: 12) {
                    NetworkEmblem(symbol: serviceSymbol)
                    VStack(alignment: .leading, spacing: 2) {
                        // Both menu controls share one row, rather than centering settings
                        // against the combined service-name and DNS-address rows.
                        HStack(alignment: .center, spacing: 12) {
                            NativeMenuButton(title: selectedService.map { "\($0.name) · \($0.interfaceName)" } ?? "选择网络服务",
                                             systemImage: "chevron.down", accessibilityLabel: "网络服务", items: serviceItems)
                                .frame(height: 30).frame(maxWidth: .infinity, alignment: .leading)
                                .disabled(model.isWriting || model.configuration?.services.isEmpty != false)
                            dnsSettingsButton
                        }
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
                }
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
        }.padding(.horizontal, 18).padding(.top, openTools == nil ? 18 : 8).padding(.bottom, 6)
    }

    private var dnsSettingsButton: some View {
        NativeMenuButton(systemImage: "slider.horizontal.3", accessibilityLabel: "DNS 设置", items: dnsItems)
            .frame(width: 30, height: 30)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            .disabled(model.configuration == nil || model.selectedServiceID.isEmpty || model.isWriting)
            .help("修改所选服务的手动 DNS 地址")
    }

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
    let isVisible: Bool
    let canEdit: Bool
    let edit: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var expanded = false
    @State private var showQueryDetails = false
    private var count: Int { row.result?.addresses.count ?? 0 }

    var body: some View {
        let groups = AddressPresentation.groups(row.result?.addresses ?? [])
        let queryAge = row.queriedAt.map { QueryAge.label(for: $0, relativeTo: model.presentationDate) }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                SiteIconView(domain: row.entry.domain, png: row.siteIconData)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.entry.domain).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        .textSelection(.enabled).help(row.entry.domain)
                    if let queryAge {
                        HStack(spacing: 5) {
                            Text(queryAge).accessibilityLabel("上次查询：\(queryAge)")
                            if row.phase == .cancelled { Text("已取消") }
                        }.font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 2)
                if row.phase.isBusy { ProgressView().controlSize(.mini) }
                if row.isStale { Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange).help("待刷新").accessibilityLabel("待刷新") }
                if count > 0 {
                    Button { model.refreshPresentationDate(); showQueryDetails.toggle() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "network").foregroundStyle(.teal).accessibilityHidden(true)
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
                Button(action: edit) {
                    Image(systemName: "pencil").font(.system(size: 11))
                        .frame(width: 22, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.secondary).disabled(!canEdit)
                    .accessibilityLabel("编辑 \(row.entry.domain)").help("编辑或删除域名")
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
                        Button { model.refreshPresentationDate(); expanded.toggle() } label: {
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
            .onChange(of: isVisible) { _, visible in if !visible { showQueryDetails = false } }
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
            if let date = row.queriedAt { Text(date, format: .dateTime.year().month().day().hour().minute().second()) }
            if let result = row.result { Text(String(format: "查询总耗时 %.2f 秒", result.elapsed)) }
            Text("DNS 配置入口：\(row.dnsServers.isEmpty ? "未记录" : row.dnsServers.joined(separator: "、"))")
        }.font(.caption).textSelection(.enabled).padding(14).frame(maxWidth: 320)
    }
}

private struct LocationNotice: View {
    let location: IPLocationResult
    let isVisible: Bool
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
            .onChange(of: isVisible) { _, visible in if !visible { showError = false } }
    }
}

private struct EditorScrollRequest: Identifiable {
    let id = UUID()
    let target: UUID
    let focusEditor: Bool
}

private struct DomainDraft: Identifiable {
    let id: UUID
    let entryID: UUID?
    let originalDomain: String?
    var value: String
    var error: String?
    var confirmDeletion = false

    init(entry: DomainEntry?) {
        id = entry?.id ?? UUID()
        entryID = entry?.id
        originalDomain = entry?.domain
        value = entry?.domain ?? ""
    }
}

private struct InlineDomainEditor: View {
    @Binding var value: String
    var focus: FocusState<Bool>.Binding
    let originalDomain: String?
    let error: String?
    let iconData: Data?
    let isLoadingIcon: Bool
    let refreshIcon: () -> Void
    let confirmDeletion: Bool
    let save: () -> Void
    let cancel: () -> Void
    let requestDelete: () -> Void
    let cancelDelete: () -> Void
    let delete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                SiteIconView(domain: originalDomain, png: iconData)
                TextField("域名", text: $value, prompt: Text("example.com"))
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .padding(.horizontal, 8).frame(height: 30)
                    .background(.background, in: RoundedRectangle(cornerRadius: 7))
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.blue.opacity(0.35), lineWidth: 1) }
                    .autocorrectionDisabled().focused(focus).onSubmit(save)
                    .disabled(confirmDeletion)
                    .accessibilityIdentifier("domainEditorField")
                    .help("只填写域名，不包含 https://、路径或端口")
                Button(action: save) { Image(systemName: "checkmark").frame(width: 17, height: 18) }
                    .buttonStyle(.glassProminent).controlSize(.small)
                    .disabled(confirmDeletion || value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("保存域名").accessibilityIdentifier("domainEditorSave").help("保存")
                Button(action: cancel) { Image(systemName: "xmark").frame(width: 24, height: 26) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("取消编辑").help("取消")
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("domainEditorError")
            }
            if originalDomain != nil {
                HStack(spacing: 10) {
                    if confirmDeletion {
                        Text("删除这个域名？").font(.caption)
                        Spacer(minLength: 0)
                        Button("取消", action: cancelDelete).buttonStyle(.plain)
                        Button("确认删除", role: .destructive, action: delete).buttonStyle(.bordered)
                            .accessibilityIdentifier("domainEditorDeleteConfirm")
                    } else {
                        Button("删除域名", systemImage: "trash", role: .destructive, action: requestDelete)
                            .buttonStyle(.plain).foregroundStyle(.red)
                            .accessibilityIdentifier("domainEditorDelete")
                        Spacer(minLength: 0)
                        if isLoadingIcon { ProgressView().controlSize(.mini) }
                        Button("重新获取图标", systemImage: "arrow.clockwise", action: refreshIcon)
                            .buttonStyle(.plain).disabled(isLoadingIcon)
                    }
                }.font(.system(size: 11)).controlSize(.small)
            }
        }.padding(10)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.blue.opacity(0.3), lineWidth: 1) }
    }
}
