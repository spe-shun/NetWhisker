import AppKit
import NetWhiskerCore
import SwiftUI

struct DomainResultRow: View {
    let row: DomainRow
    let model: AppModel
    let isVisible: Bool
    let canEdit: Bool
    let edit: () -> Void

    @State private var expanded = false
    @State private var showQueryDetails = false

    var body: some View {
        let groups = AddressPresentation.groups(row.result?.addresses ?? [])
        let count = groups.reduce(0) { $0 + $1.addresses.count }
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                SiteIconView(domain: row.entry.domain, png: row.siteIconData)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.entry.domain).font(.body.weight(.semibold))
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled).help(row.entry.domain)
                    if let date = row.queriedAt {
                        let age = QueryAge.label(for: date, relativeTo: model.presentationDate)
                        HStack(spacing: 5) {
                            Text(age).accessibilityLabel("上次查询：\(age)")
                            if row.phase == .cancelled { Text("已取消") }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if row.phase.isBusy { ProgressView().controlSize(.mini).accessibilityLabel(row.phase.label) }
                if row.isStale {
                    Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange)
                        .help("网络配置已变化，结果待刷新").accessibilityLabel("待刷新")
                }
                if row.result != nil {
                    Button {
                        model.refreshPresentationDate()
                        showQueryDetails.toggle()
                    } label: {
                        Text("\(count) IP").font(.caption.weight(.medium)).monospacedDigit()
                            .padding(.horizontal, 5).frame(minHeight: 24)
                    }
                    .buttonStyle(.plain).foregroundStyle(WhiskerPalette.accent)
                    .accessibilityLabel("\(count) 个地址，查看查询详情")
                    .help("查看查询时间、耗时和当时的 DNS 配置入口")
                    .popover(isPresented: $showQueryDetails) { queryDetails }
                } else if !isFailed && !row.phase.isBusy {
                    Text(row.phase.label).font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    if row.phase.isBusy { model.cancel(row.id) } else { model.query(row.id) }
                } label: {
                    Image(systemName: row.phase.isBusy ? "xmark" : "arrow.clockwise")
                        .frame(width: 24, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(WhiskerPalette.accent)
                    .help(row.phase.isBusy ? "取消查询" : "查询 \(row.entry.domain)")
                    .accessibilityLabel(row.phase.isBusy ? "取消 \(row.entry.domain)" : "查询 \(row.entry.domain)")
                Button(action: edit) {
                    Image(systemName: "pencil").frame(width: 24, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.secondary).disabled(!canEdit)
                    .accessibilityLabel("编辑 \(row.entry.domain)").help("编辑或删除域名")
            }
            if isFailed {
                Label(row.phase.label, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let result = row.result {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(displayGroups(groups), id: \.group.id) { item in
                        addressGroup(item.group, addresses: item.addresses)
                    }
                    if count > 2 {
                        Button {
                            model.refreshPresentationDate()
                            expanded.toggle()
                        } label: {
                            Label(expanded ? "收起地址" : "展开其余 \(count - 2) 个地址",
                                  systemImage: expanded ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.medium)).padding(.vertical, 2)
                        }.buttonStyle(.plain).foregroundStyle(WhiskerPalette.accent)
                    }
                    ForEach(result.warnings, id: \.self) { warning in
                        Text(warning).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.leading, 11)
                    .overlay(alignment: .leading) { Rectangle().fill(WhiskerPalette.accent.opacity(0.22)).frame(width: 2) }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .onChange(of: isVisible) { _, visible in if !visible { showQueryDetails = false } }
    }

    private func displayGroups(_ groups: [AddressGroup]) -> [(group: AddressGroup, addresses: ArraySlice<AddressResult>)] {
        var remaining = expanded ? Int.max : 2
        var visible: [(AddressGroup, ArraySlice<AddressResult>)] = []
        for group in groups {
            guard remaining > 0 else { break }
            let addresses = group.addresses.prefix(remaining)
            visible.append((group, addresses))
            remaining -= addresses.count
        }
        return visible
    }

    private func addressGroup(_ group: AddressGroup, addresses: ArraySlice<AddressResult>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(group.family).font(.caption.weight(.semibold)).foregroundStyle(WhiskerPalette.accent)
                Label(group.interface ?? "无路由", systemImage: "arrow.triangle.branch").font(.caption)
            }
            if group.location.status == .available || group.location.status == .notPublic {
                Label(group.location.text, systemImage: "mappin")
                    .font(.caption).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).help(group.location.text)
            }
            ForEach(addresses) { address in
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: address.ip).font(.callout.monospaced()).foregroundStyle(.primary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(address.ip, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc").frame(width: 23, height: 23).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("复制 \(address.ip)").help("复制 IP 地址")
                    if let url = address.browserLeaksURL {
                        Link(destination: url) { Image(systemName: "arrow.up.right").frame(width: 23, height: 23) }
                            .accessibilityLabel("在 BrowserLeaks 查看 \(address.ip)").help("在 BrowserLeaks 查看 \(address.ip)")
                    }
                }.font(.caption)
            }
            if let error = group.routeError { Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
        }.foregroundStyle(.secondary)
    }

    private var isFailed: Bool { if case .failed = row.phase { return true }; return false }

    private var queryDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let date = row.queriedAt { Text(date, format: .dateTime.year().month().day().hour().minute().second()) }
            if let result = row.result { Text(String(format: "查询总耗时 %.2f 秒", result.elapsed)) }
            Text("DNS 配置入口：\(row.dnsServers.isEmpty ? "未记录" : row.dnsServers.joined(separator: "、"))")
        }.font(.callout).textSelection(.enabled).padding(14).frame(maxWidth: 320)
    }
}

struct LocationNotice: View {
    let location: IPLocationResult
    let isVisible: Bool
    @State private var showError = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            Text(location.status == .rateLimited ? "IP 归属地服务暂时限制访问" : "部分 IP 归属地查询失败")
            Button { showError.toggle() } label: { Image(systemName: "info.circle") }
                .buttonStyle(.plain).help(location.text).accessibilityLabel("查看归属地错误")
                .popover(isPresented: $showError) {
                    Text(location.text).font(.callout).textSelection(.enabled).padding(16).frame(maxWidth: 340)
                }
        }.font(.caption).foregroundStyle(.secondary)
            .onChange(of: isVisible) { _, visible in if !visible { showError = false } }
    }
}

struct InlineDomainEditor: View {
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
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                SiteIconView(domain: originalDomain, png: iconData)
                TextField("域名", text: $value, prompt: Text(verbatim: "example.com"))
                    .textFieldStyle(.roundedBorder).font(.body)
                    .autocorrectionDisabled().focused(focus).onSubmit(save)
                    .disabled(confirmDeletion)
                    .accessibilityIdentifier("domainEditorField")
                    .help("只填写域名，不包含 https://、路径或端口")
                Button(action: save) {
                    Image(systemName: "checkmark").fontWeight(.semibold).frame(width: 17, height: 18)
                }.buttonStyle(.glassProminent).tint(WhiskerPalette.accent).controlSize(.small)
                    .disabled(confirmDeletion || value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("保存域名").accessibilityIdentifier("domainEditorSave").help("保存")
                Button(action: cancel) {
                    Image(systemName: "xmark").frame(width: 24, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("取消编辑").help("取消")
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("domainEditorError")
            }
            if originalDomain != nil {
                HStack(spacing: 8) {
                    if confirmDeletion {
                        Text("删除这个域名？")
                        Spacer(minLength: 0)
                        Button("取消", action: cancelDelete)
                        Button("确认删除", role: .destructive, action: delete)
                            .accessibilityIdentifier("domainEditorDeleteConfirm")
                    } else {
                        Button("重新获取图标", systemImage: "arrow.clockwise", action: refreshIcon)
                            .buttonStyle(.plain).foregroundStyle(WhiskerPalette.accent).disabled(isLoadingIcon)
                        if isLoadingIcon { ProgressView().controlSize(.mini) }
                        Spacer(minLength: 0)
                        Button("删除域名", systemImage: "trash", role: .destructive, action: requestDelete)
                            .buttonStyle(.plain).foregroundStyle(.red)
                            .accessibilityIdentifier("domainEditorDelete")
                    }
                }.font(.caption).controlSize(.small)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(WhiskerPalette.accent.opacity(0.045))
    }
}
