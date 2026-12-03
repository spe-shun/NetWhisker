import AppKit
import NetWhiskerCore
import SwiftUI

struct NetworkEnvironmentPage: View {
    let environment: NetworkEnvironmentSnapshot?
    let details: NetworkEnvironmentDetails?
    let isLoading: Bool
    var onWiFiAccessChange: () -> Void = {}
    @State var wiFiAccess = WiFiIdentityAccess()

    @State private var category = EnvironmentCategory.overview
    @State private var filter = ""

    var body: some View {
        VStack(spacing: 0) {
            Picker("网络信息分类", selection: $category) {
                ForEach(EnvironmentCategory.allCases, id: \.self) { category in
                    Text(category.title).tag(category)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("environment-categories")
            .padding(.horizontal, 22).padding(.vertical, 12)
            Divider()
            if category == .routes, let details {
                EnvironmentRoutesView(updatedAt: details.updatedAt)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if category == .overview { connectionCard }
                        if let error = readError {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange).textSelection(.enabled)
                        }
                        if let details {
                            groupList(details)
                        } else if isLoading {
                            ProgressView("正在读取网络环境")
                                .controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 24)
                        } else {
                            emptyState("暂无网络快照", icon: "network.slash")
                        }
                    }
                    .padding(22)
                    .frame(maxWidth: 900, alignment: .leading).frame(maxWidth: .infinity)
                }
                .id(category)
            }
        }
        .onChange(of: category) { filter = "" }
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                NetworkEmblem(symbol: currentInterface?.symbol ?? "network")
                VStack(alignment: .leading, spacing: 3) {
                    Text("默认连接").font(.caption).foregroundStyle(.secondary)
                    Text(connectionTitle)
                        .font(.system(size: 23, weight: .semibold, design: .rounded))
                        .textSelection(.enabled)
                }
                Spacer(minLength: 6)
                if let currentInterface {
                    Button {
                        category = .interfaces
                    } label: {
                        HStack(spacing: 5) {
                            Text(verbatim: currentInterface.id).monospaced()
                            Image(systemName: "chevron.right").imageScale(.small)
                        }
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel("查看 \(currentInterface.id) 接口")
                } else if let name = environment?.interfaceName, name != connectionTitle {
                    Text(verbatim: name).font(.callout.monospaced()).textSelection(.enabled)
                }
            }
            if let environment, !environment.addresses.isEmpty || !environment.dnsServers.isEmpty {
                Divider()
                HStack(alignment: .top, spacing: 20) {
                    if !environment.addresses.isEmpty {
                        EnvironmentAddresses(title: "本机地址", values: environment.addresses)
                    }
                    if !environment.dnsServers.isEmpty {
                        EnvironmentAddresses(title: "DNS 服务器", values: environment.dnsServers)
                    }
                }
            }
        }
        .padding(18)
        .background { MonitorSurface(accent: WhiskerPalette.accent) }
        .accessibilityIdentifier("environment-connection")
    }

    private var readError: String? {
        category == .interfaces ? details?.interfacesError : details?.configurationError
    }

    private var currentInterface: EnvironmentGroup? {
        guard let name = environment?.interfaceName else { return nil }
        return details?.interfaces.first { $0.id == name }
    }

    private var connectionTitle: String {
        if let title = environment?.serviceName ?? environment?.interfaceName { return title }
        if environment != nil && details?.configurationError == nil { return "无默认连接" }
        return isLoading ? "读取中…" : "未获取默认连接"
    }

    @ViewBuilder private func groupList(_ details: NetworkEnvironmentDetails) -> some View {
        let groups = groups(in: details)
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let canFilter = category != .overview && (groups.count > 6 || !query.isEmpty)
        let visible = canFilter && !query.isEmpty ? groups.filter { group in
            group.title.localizedCaseInsensitiveContains(query)
                || group.summary?.localizedCaseInsensitiveContains(query) == true
                || group.id.localizedCaseInsensitiveContains(query)
                || group.fields.contains { $0.label.localizedCaseInsensitiveContains(query) || $0.value.localizedCaseInsensitiveContains(query) }
        } : groups

        if canFilter {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("筛选" + category.title, text: $filter)
                    .textFieldStyle(.plain).accessibilityIdentifier("environment-filter")
                if !filter.isEmpty {
                    Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清空筛选")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        }

        if !visible.isEmpty {
            VStack(spacing: 0) {
                ForEach(visible, id: \.id) { group in
                    if group.id != visible.first?.id { Divider().padding(.leading, 16) }
                    EnvironmentDisclosure(group: group, expanded: initiallyExpanded(group, firstID: visible.first?.id),
                                          wiFiAccess: category == .interfaces ? wiFiAccess : nil, refresh: onWiFiAccessChange)
                }
            }
            .background { MonitorSurface() }
        } else if !query.isEmpty {
            emptyState("没有匹配的" + category.title, icon: "magnifyingglass")
        } else if readError == nil {
            emptyState(category.emptyTitle, icon: category.symbol)
        }
        HStack(spacing: 5) {
            Image(systemName: "clock")
            Text("更新时间")
            Text(details.updatedAt, style: .time).monospacedDigit()
            if isLoading { ProgressView().controlSize(.mini).accessibilityLabel("正在刷新") }
        }
        .font(.caption).foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private func groups(in details: NetworkEnvironmentDetails) -> [EnvironmentGroup] {
        switch category {
        case .overview:
            details.configuration.filter { $0.id.hasPrefix("route.") } + details.configuration.filter { $0.id.hasPrefix("system.") }
        case .interfaces:
            if let currentInterface {
                [currentInterface] + details.interfaces.filter { $0.id != currentInterface.id }
            } else {
                details.interfaces
            }
        case .routes: []
        case .dns: details.configuration.filter { $0.id.hasPrefix("dns.") }
        case .proxies: details.configuration.filter { $0.id.hasPrefix("proxy.") }
        case .services: details.configuration.filter { $0.id.hasPrefix("service.") }
        }
    }

    private func initiallyExpanded(_ group: EnvironmentGroup, firstID: String?) -> Bool {
        switch category {
        case .overview: group.id == "route.ipv4" || group.id == "route.ipv6"
        default: group.id == firstID
        }
    }

    private func emptyState(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 24)
    }
}

private enum EnvironmentCategory: CaseIterable {
    case overview, interfaces, routes, dns, proxies, services

    var title: String {
        switch self {
        case .overview: "概览"
        case .interfaces: "接口"
        case .routes: "路由"
        case .dns: "DNS"
        case .proxies: "代理"
        case .services: "服务"
        }
    }

    var emptyTitle: String {
        switch self {
        case .overview: "暂无系统配置"
        case .interfaces: "未读取到网络接口"
        case .routes: "未读取到路由"
        case .dns: "未读取到解析器"
        case .proxies: "未读取到代理配置"
        case .services: "未读取到网络服务"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "network"
        case .interfaces: "cable.connector"
        case .routes: "point.topleft.down.to.point.bottomright.curvepath"
        case .dns: "globe"
        case .proxies: "arrow.triangle.branch"
        case .services: "switch.2"
        }
    }
}

private struct EnvironmentAddresses: View {
    let title: String
    let values: [String]
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: (expanded ? values : Array(values.prefix(1))).joined(separator: "\n"))
                .font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if values.count > 1 {
                Button(expanded ? "收起" : "另有 \(values.count - 1) 个地址") {
                    expanded.toggle()
                }
                .font(.caption).buttonStyle(.link)
                .accessibilityLabel((expanded ? "收起" : "展开") + title)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct EnvironmentDisclosure: View {
    let group: EnvironmentGroup
    @State private var expanded: Bool
    let wiFiAccess: WiFiIdentityAccess?
    let refresh: () -> Void

    init(group: EnvironmentGroup, expanded: Bool, wiFiAccess: WiFiIdentityAccess?, refresh: @escaping () -> Void) {
        self.wiFiAccess = wiFiAccess
        self.refresh = refresh
        self.group = group
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if group.fields.isEmpty {
                    header.textSelection(.enabled)
                } else {
                    Button { expanded.toggle() } label: { header }
                        .buttonStyle(.plain)
                        .accessibilityValue(expanded ? "已展开" : "已折叠")
                }
            }
            .accessibilityIdentifier("environment-group-" + group.id)
            .contextMenu {
                Button("拷贝详情", systemImage: "doc.on.doc") {
                    let fields = group.fields.map { "\($0.label)　\($0.value)" }
                    let lines = [group.title, group.summary].compactMap { $0 } + fields
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
                }
            }

            if expanded && !group.fields.isEmpty {
                let missingIdentityField = group.fields.last { field in
                    (field.label == "SSID" || field.label == "BSSID") && field.value == "未提供"
                }
                Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 8) {
                    ForEach(Array(group.fields.enumerated()), id: \.offset) { _, field in
                        GridRow(alignment: .firstTextBaseline) {
                            Text(verbatim: field.label)
                                .font(.callout).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: field.value)
                                    .font(.callout.monospacedDigit()).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let wiFiAccess, field == missingIdentityField {
                                    WiFiIdentityAccessControl(access: wiFiAccess, refresh: refresh)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.leading, 56).padding(.trailing, 20).padding(.bottom, 14)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: group.symbol)
                .font(.system(size: 15, weight: .medium)).foregroundStyle(WhiskerPalette.accent)
                .frame(width: 30, height: 30)
                .background(WhiskerPalette.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            Text(verbatim: group.title).font(.headline)
            Spacer(minLength: 4)
            if let summary = group.summary, !expanded || !group.fields.contains(where: { $0.value == summary }) {
                Text(verbatim: summary).font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(expanded || group.fields.isEmpty ? nil : 2).help(summary)
            }
            if !group.fields.isEmpty {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 12)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}
