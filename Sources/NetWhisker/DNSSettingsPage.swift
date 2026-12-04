import NetWhiskerCore
import SwiftUI

struct DNSSettingsPage: View {
    let model: AppModel
    @State private var specifiedAdapterID: String?
    @State private var adapterDraft = DNSSettingsDraft()

    private let rowHeight: CGFloat = 26

    private var eligibleServices: [NetworkServiceInfo] { model.configuration?.configurableServices ?? [] }
    private var currentAdapter: NetworkServiceInfo? { model.configuration?.currentAdapterService }
    private var targetAdapter: NetworkServiceInfo? {
        guard let specifiedAdapterID else { return currentAdapter }
        return eligibleServices.first { $0.id == specifiedAdapterID }
    }

    var body: some View {
        Form {
            adapterSection
            statusSection
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .tint(WhiskerPalette.accent)
        .onChange(of: targetAdapter?.id) { adapterDraft = DNSSettingsDraft() }
        .onChange(of: eligibleServices.map(\.id)) {
            if let specifiedAdapterID, !eligibleServices.contains(where: { $0.id == specifiedAdapterID }) {
                self.specifiedAdapterID = nil
            }
        }
    }

    private var adapterSection: some View {
        Section {
            if !eligibleServices.isEmpty {
                LabeledContent("目标网卡") {
                    if otherAdapters.isEmpty, let targetAdapter {
                        Text(adapterLabel(targetAdapter))
                            .foregroundStyle(.secondary)
                            .frame(minHeight: rowHeight)
                    } else {
                        nativeSelector(title: targetAdapter.map(adapterLabel) ?? "选择网卡",
                                       accessibilityLabel: "目标网卡", items: adapterItems, id: "dns-adapter-target")
                            .help(targetAdapter.map(adapterLabel) ?? "选择要配置的网卡")
                            .disabled(model.isWriting)
                    }
                }
            }
            configurationStatus
            editor
        } header: {
            Text(specifiedAdapterID == nil ? "当前网卡" : "指定网卡")
        } footer: {
            if let targetAdapter {
                HStack {
                    Spacer()
                    Button("应用") { applyAdapter(expectedServiceID: targetAdapter.id) }
                        .disabled(!canApply(adapterDraft.action, to: targetAdapter))
                        .accessibilityIdentifier("dns-adapter-apply")
                }
                .font(.body)
                .controlSize(.regular)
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
        [.action(title: "当前网卡", subtitle: currentAdapter.map(adapterLabel), isSelected: specifiedAdapterID == nil) {
            specifiedAdapterID = nil
        }] + otherAdapters.map { service in
            .action(title: service.name, subtitle: service.interfaceName, isSelected: service.id == specifiedAdapterID) {
                specifiedAdapterID = service.id
            }
        }
    }

    private func adapterLabel(_ service: NetworkServiceInfo) -> String {
        guard !service.interfaceName.isEmpty, service.interfaceName != "—" else { return service.name }
        return service.name + " · " + service.interfaceName
    }

    private var configurationStatus: some View {
        LabeledContent("当前配置") {
            Text(configurationSummary)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .frame(minHeight: rowHeight)
                .accessibilityIdentifier("dns-adapter-current")
        }
    }

    private var configurationSummary: String {
        guard let servers = targetAdapter?.manualServers else {
            return model.isLoadingConfiguration ? "正在读取…" : "未识别到可配置的网卡"
        }
        return DNSWriteAction.allCases.first { $0.manualServers == servers }?.presetTitle
            ?? servers.joined(separator: "、")
    }

    @ViewBuilder private var editor: some View {
        let target = targetAdapter
        let saved = target?.manualServers
        let savedPreset = saved.flatMap { servers in DNSWriteAction.allCases.first { $0.manualServers == servers } }
        let visibleChoice = adapterDraft.selection
            ?? saved.map { _ in savedPreset.map(DNSSettingsDraft.Selection.preset) ?? .custom }
        let items = dnsPresetItems(selectedAction: visibleChoice?.preset, isEnabled: target != nil) { action in
            guard targetAdapter?.id == target?.id else { return }
            adapterDraft.selection = .preset(action)
        } + [.separator, .action(title: "自定义", subtitle: "手动输入 IPv4 或 IPv6 地址",
                                 isEnabled: target != nil, isSelected: visibleChoice == .custom) {
            guard targetAdapter?.id == target?.id else { return }
            if adapterDraft.customText.isEmpty { adapterDraft.customText = saved?.joined(separator: ", ") ?? "" }
            adapterDraft.selection = .custom
        }]

        LabeledContent("DNS 预设") {
            nativeSelector(title: adapterDraft.selection?.title ?? "选择预设",
                           accessibilityLabel: "网卡 DNS 预设", items: items, id: "dns-adapter-preset")
                .disabled(target == nil || model.isWriting)
        }
        if adapterDraft.selection == .custom {
            LabeledContent("DNS 地址") {
                TextField("IPv4 或 IPv6，用逗号分隔", text: $adapterDraft.customText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .fontDesign(.monospaced)
                    .lineLimit(1...3)
                    .frame(maxWidth: 340)
                    .frame(minHeight: rowHeight)
                    .disabled(target == nil || model.isWriting)
                    .accessibilityIdentifier("dns-adapter-addresses")
            }
            if adapterDraft.hasInvalidCustomAddresses {
                Label("请输入有效的 IPv4 或 IPv6 地址。", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .font(.callout)
            }
        }
    }

    private func nativeSelector(title: String, accessibilityLabel: String, items: [NativeMenuItem], id: String) -> some View {
        NativeMenuButton(title: title, systemImage: "chevron.down", accessibilityLabel: accessibilityLabel, items: items)
            .frame(width: 176, height: rowHeight)
            .padding(.horizontal, 6)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            .accessibilityIdentifier(id)
    }

    private func canApply(_ action: DNSWriteAction?, to service: NetworkServiceInfo) -> Bool {
        guard !model.isWriting, let action,
              let servers = try? action.validatedManualServers() else { return false }
        return service.manualServers != servers
    }

    private func applyAdapter(expectedServiceID: String) {
        guard let service = targetAdapter, service.id == expectedServiceID,
              let action = adapterDraft.action, canApply(action, to: service) else { return }
        if specifiedAdapterID == nil {
            Task { await model.writeCurrentAdapterDNS(action, expectedServiceID: service.id) }
        } else {
            model.selectedServiceID = service.id
            Task { await model.writeDNS(action, expectedServiceID: service.id) }
        }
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
