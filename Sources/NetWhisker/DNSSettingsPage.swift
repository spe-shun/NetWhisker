import NetWhiskerCore
import SwiftUI

struct DNSSettingsPage: View {
    let model: AppModel
    @State private var specifiedAdapterID: String?
    @State private var adapterDraft = DNSSettingsDraft()
    @State private var systemDraft = DNSSettingsDraft()
    @State private var showsSystemScope = false
    @State private var systemConfirmation: SystemConfirmation?

    private var eligibleServices: [NetworkServiceInfo] { model.configuration?.systemServices ?? [] }
    private var currentAdapter: NetworkServiceInfo? { model.configuration?.currentAdapterService }
    private var targetAdapter: NetworkServiceInfo? {
        guard let specifiedAdapterID else { return currentAdapter }
        return eligibleServices.first { $0.id == specifiedAdapterID }
    }
    private var adapterServices: [NetworkServiceInfo] { targetAdapter.map { [$0] } ?? [] }
    private var systemServiceIDs: [String] { eligibleServices.map(\.id).sorted() }

    var body: some View {
        Form {
            adapterSection
            systemSection
            statusSection
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .tint(WhiskerPalette.accent)
        .onChange(of: targetAdapter?.id) { adapterDraft = DNSSettingsDraft() }
        .onChange(of: systemServiceIDs) {
            systemConfirmation = nil
            if let specifiedAdapterID, !systemServiceIDs.contains(specifiedAdapterID) {
                self.specifiedAdapterID = nil
            }
        }
        .onChange(of: systemDraft) { systemConfirmation = nil }
    }

    private var adapterSection: some View {
        Section(specifiedAdapterID == nil ? "当前网卡" : "指定网卡") {
            if !otherAdapters.isEmpty || specifiedAdapterID != nil {
                LabeledContent("目标网卡") {
                    nativeSelector(title: specifiedAdapterID == nil ? "当前网卡" : targetAdapter?.name ?? "网卡不可用",
                                   accessibilityLabel: "目标网卡", items: adapterItems, id: "dns-adapter-target")
                        .disabled(model.isWriting)
                }
            }
            configurationStatus(for: adapterServices, empty: "未识别到可配置的网卡")
            editor(draft: $adapterDraft, services: adapterServices, id: "dns-adapter")
            if let targetAdapter {
                HStack {
                    Spacer()
                    Button("应用", action: applyAdapter)
                        .disabled(!canApply(adapterDraft.action, to: [targetAdapter]))
                        .accessibilityIdentifier("dns-adapter-apply")
                }
            }
        }
    }

    private var systemSection: some View {
        Section("系统 DNS") {
            configurationStatus(for: eligibleServices, empty: "当前网络位置没有可配置的服务")
            editor(draft: $systemDraft, services: eligibleServices, id: "dns-system")
            if !eligibleServices.isEmpty {
                if let confirmation = systemConfirmation {
                    confirmationRow(confirmation)
                } else {
                    DisclosureGroup("作用范围（\(eligibleServices.count) 个服务）", isExpanded: $showsSystemScope) {
                        scopeNames
                            .padding(.top, 2)
                    }
                    .help("仅应用到当前网络位置中可配置 DNS 的已启用网络服务。")
                    .accessibilityIdentifier("dns-system-scope")
                    HStack {
                        Spacer()
                        Button("应用到 \(eligibleServices.count) 个服务", action: prepareSystemWrite)
                            .disabled(!canApply(systemDraft.action, to: eligibleServices))
                            .accessibilityIdentifier("dns-system-apply")
                    }
                }
            }
        }
    }

    @ViewBuilder private var statusSection: some View {
        if model.isWriting || model.writeMessage != nil || model.configurationError != nil {
            Section {
                if model.isWriting {
                    ProgressView("正在保存并核对配置…")
                        .controlSize(.small)
                        .accessibilityIdentifier("dns-settings-saving")
                }
                if let message = model.writeMessage {
                    HStack(alignment: .top) {
                        Text(message)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("dns-settings-result")
                        Spacer()
                        Button("关闭提示", systemImage: "xmark") { model.clearWriteMessage() }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                    }
                }
                if let error = model.configurationError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("dns-settings-error")
                }
            }
        }
    }

    private var otherAdapters: [NetworkServiceInfo] {
        eligibleServices.filter { $0.id != currentAdapter?.id || $0.id == specifiedAdapterID }
    }

    private var adapterItems: [NativeMenuItem] {
        [.action(title: "当前网卡", isSelected: specifiedAdapterID == nil) {
            specifiedAdapterID = nil
        }] + otherAdapters.map { service in
            .action(title: service.name, subtitle: service.interfaceName, isSelected: service.id == specifiedAdapterID) {
                specifiedAdapterID = service.id
            }
        }
    }

    private var scopeNames: some View {
        Text(eligibleServices.map(\.name).joined(separator: "、"))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("dns-system-scope-names")
    }

    private func confirmationRow(_ confirmation: SystemConfirmation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("确认应用到以下 \(eligibleServices.count) 个服务")
                .font(.callout.weight(.medium))
                .accessibilityIdentifier("dns-system-confirmation")
            scopeNames
            HStack {
                Spacer()
                Button("取消") { systemConfirmation = nil }
                    .keyboardShortcut(.cancelAction)
                Button("确认应用") {
                    guard !model.isWriting, confirmation.serviceIDs == systemServiceIDs else { return }
                    systemConfirmation = nil
                    Task { await model.writeSystemDNS(confirmation.action, expectedServiceIDs: confirmation.serviceIDs) }
                }
                .disabled(model.isWriting || confirmation.serviceIDs != systemServiceIDs)
                .accessibilityIdentifier("dns-system-confirm")
            }
        }
    }

    private func configurationStatus(for services: [NetworkServiceInfo], empty: String) -> some View {
        LabeledContent("当前配置") {
            Text(status(for: services, empty: empty))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    private func status(for services: [NetworkServiceInfo], empty: String) -> String {
        guard !services.isEmpty else { return model.isLoadingConfiguration ? "正在读取…" : empty }
        guard let servers = commonServers(in: services) else { return "各服务配置不同" }
        return DNSWriteAction.allCases.first { $0.manualServers == servers }?.presetTitle
            ?? servers.joined(separator: "、")
    }

    @ViewBuilder private func editor(draft: Binding<DNSSettingsDraft>, services: [NetworkServiceInfo], id: String) -> some View {
        let saved = commonServers(in: services)
        let savedPreset = saved.flatMap { servers in DNSWriteAction.allCases.first { $0.manualServers == servers } }
        let visibleChoice = draft.wrappedValue.selection
            ?? saved.map { _ in savedPreset.map(DNSSettingsDraft.Selection.preset) ?? .custom }
        let items = dnsPresetItems(selectedAction: visibleChoice?.preset, isEnabled: !services.isEmpty) { action in
            draft.wrappedValue.selection = .preset(action)
        } + [.separator, .action(title: "自定义", subtitle: "手动输入 IPv4 或 IPv6 地址",
                                 isEnabled: !services.isEmpty, isSelected: visibleChoice == .custom) {
            if draft.wrappedValue.customText.isEmpty { draft.wrappedValue.customText = saved?.joined(separator: ", ") ?? "" }
            draft.wrappedValue.selection = .custom
        }]

        LabeledContent("DNS 预设") {
            nativeSelector(title: draft.wrappedValue.selection?.title ?? "选择预设",
                           accessibilityLabel: id == "dns-system" ? "系统 DNS 预设" : "网卡 DNS 预设",
                           items: items, id: id + "-preset")
                .disabled(services.isEmpty || model.isWriting)
        }
        if draft.wrappedValue.selection == .custom {
            LabeledContent("DNS 地址") {
                TextField("IPv4 或 IPv6，用逗号分隔", text: draft.customText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .fontDesign(.monospaced)
                    .lineLimit(1...3)
                    .frame(maxWidth: 340)
                    .disabled(services.isEmpty || model.isWriting)
                    .accessibilityIdentifier(id + "-addresses")
            }
            if draft.wrappedValue.hasInvalidCustomAddresses {
                Label("请输入有效的 IPv4 或 IPv6 地址。", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .font(.callout)
            }
        }
    }

    private func nativeSelector(title: String, accessibilityLabel: String, items: [NativeMenuItem], id: String) -> some View {
        NativeMenuButton(title: title, systemImage: "chevron.down", accessibilityLabel: accessibilityLabel, items: items)
            .frame(width: 176, height: 26)
            .padding(.horizontal, 6)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            .accessibilityIdentifier(id)
    }

    private func commonServers(in services: [NetworkServiceInfo]) -> [String]? {
        guard let first = services.first?.manualServers, services.allSatisfy({ $0.manualServers == first }) else { return nil }
        return first
    }

    private func canApply(_ action: DNSWriteAction?, to services: [NetworkServiceInfo]) -> Bool {
        guard !model.isWriting, !services.isEmpty, let action,
              let servers = try? action.validatedManualServers() else { return false }
        return services.contains { $0.manualServers != servers }
    }

    private func applyAdapter() {
        guard let service = targetAdapter, let action = adapterDraft.action, canApply(action, to: [service]) else { return }
        if specifiedAdapterID == nil {
            Task { await model.writeCurrentAdapterDNS(action, expectedServiceID: service.id) }
        } else {
            model.selectedServiceID = service.id
            Task { await model.writeDNS(action, expectedServiceID: service.id) }
        }
    }

    private func prepareSystemWrite() {
        guard let action = systemDraft.action, canApply(action, to: eligibleServices) else { return }
        systemConfirmation = SystemConfirmation(action: action, serviceIDs: systemServiceIDs)
    }

    private struct SystemConfirmation {
        let action: DNSWriteAction
        let serviceIDs: [String]
    }
}

private struct DNSSettingsDraft: Equatable {
    enum Selection: Equatable {
        case preset(DNSWriteAction), custom

        var title: String { preset?.presetTitle ?? "自定义" }
        var preset: DNSWriteAction? {
            guard case let .preset(action) = self else { return nil }
            return action
        }
    }

    var selection: Selection?
    var customText = ""

    var action: DNSWriteAction? {
        switch selection {
        case .preset(let action):
            action
        case .custom:
            .custom(customText.split(whereSeparator: { $0.isWhitespace || ",，、".contains($0) }).map(String.init))
        case nil:
            nil
        }
    }

    var hasInvalidCustomAddresses: Bool {
        guard selection == .custom, !customText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let action else { return false }
        return (try? action.validatedManualServers()) == nil
    }
}
