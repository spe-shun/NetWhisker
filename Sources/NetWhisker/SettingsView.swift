import SwiftUI
import NetWhiskerCore

@MainActor @Observable final class LocationCredentialSettings {
    enum Status: Equatable {
        case missing, saved, unavailable(String)
    }

    private let store: any LocationCredentialManaging
    private(set) var status: [LocationAccountProvider: Status] = [:]
    private(set) var revision: [LocationAccountProvider: Int] = [:]

    init(store: any LocationCredentialManaging = LocationCredentialStore()) {
        self.store = store
    }

    func refresh() {
        for provider in LocationAccountProvider.allCases {
            do {
                status[provider] = try store.credential(for: provider) == nil ? .missing : .saved
            } catch {
                status[provider] = .unavailable(error.localizedDescription)
            }
        }
    }

    func save(_ value: String?, for provider: LocationAccountProvider) throws {
        let input = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        let credential = input?.isEmpty == false ? input : nil
        try store.setCredential(credential, for: provider)
        status[provider] = credential == nil ? .missing : .saved
        revision[provider, default: 0] += 1
    }
}

struct SettingsView<Modules: View>: View {
    let settings: LoginItemSettings
    let credentials: LocationCredentialSettings
    @ViewBuilder var modules: () -> Modules

    var body: some View {
        Form {
            Section {
                ForEach(LocationAccountProvider.allCases, id: \.self) { provider in
                    LocationCredentialRow(provider: provider, settings: credentials)
                }
            } header: {
                Text("IP 归属地")
            } footer: {
                if credentials.status[.proxycheck] == .missing && credentials.status[.ipinfo] == .missing {
                    Text("当前使用 DB-IP Free，无需密钥。")
                }
            }
            Section("启动") {
                LoginItemControls(settings: settings)
            }
            modules()
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .tint(WhiskerPalette.accent)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { credentials.refresh() }
    }
}

private extension LocationAccountProvider {
    var keyLabel: String { self == .proxycheck ? "API Key" : "Token" }
    var signupURL: URL {
        switch self {
        case .proxycheck: URL(string: "https://proxycheck.io/pricing/")!
        case .ipinfo: URL(string: "https://ipinfo.io/signup")!
        }
    }

    var dashboardURL: URL {
        switch self {
        case .proxycheck: URL(string: "https://proxycheck.io/dashboard/")!
        case .ipinfo: URL(string: "https://ipinfo.io/dashboard/lite")!
        }
    }
}

private struct LocationCredentialRow: View {
    let provider: LocationAccountProvider
    let settings: LocationCredentialSettings
    @State private var draft = ""
    @State private var confirmsRemoval = false
    @State private var writeError: String?

    private var status: LocationCredentialSettings.Status? { settings.status[provider] }
    private var saved: Bool { status == .saved }
    private var keyLabel: String { provider.keyLabel }
    private var canSave: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var identifier: String { "location-" + provider.rawValue }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(provider.displayName).font(.body.weight(.medium))
                Spacer()
                statusLabel
                    .font(.caption)
                    .accessibilityIdentifier(identifier + "-status")
            }
            HStack(spacing: 6) {
                SecureField(saved ? "输入新的 \(keyLabel)" : "输入 \(keyLabel)", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .help("密钥以明文保存在当前 Mac 用户的专用配置文件中。")
                    .accessibilityLabel(provider.displayName + " " + keyLabel)
                    .accessibilityIdentifier(identifier + "-field")
                    .onSubmit(save)
                Button(saved ? "替换" : "保存", action: save)
                    .disabled(!canSave)
                    .accessibilityIdentifier(identifier + "-save")
            }
            HStack(spacing: 11) {
                Link("申请 \(keyLabel)", destination: provider.signupURL)
                    .accessibilityIdentifier(identifier + "-apply")
                Link("查看 \(keyLabel)", destination: provider.dashboardURL)
                    .help("登录 \(provider.displayName) 后可在控制台复制 \(keyLabel)")
                    .accessibilityIdentifier(identifier + "-dashboard")
                Spacer(minLength: 3)
                if saved {
                    if confirmsRemoval {
                        Button("取消") { confirmsRemoval = false }
                        Button("确认移除", role: .destructive, action: remove)
                            .accessibilityIdentifier(identifier + "-confirm-remove")
                    } else {
                        Button("移除") { confirmsRemoval = true }
                            .accessibilityIdentifier(identifier + "-remove")
                    }
                }
            }
            .buttonStyle(.link)
            .font(.caption)
            if let message = writeError ?? readError {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .padding(.vertical, 3)
        .onChange(of: draft) { _, _ in
            writeError = nil
            confirmsRemoval = false
        }
        .onChange(of: settings.revision[provider]) { _, _ in
            confirmsRemoval = false
            writeError = nil
        }
    }

    @ViewBuilder private var statusLabel: some View {
        switch status {
        case .saved:
            Label("已保存", systemImage: "checkmark.circle.fill").foregroundStyle(WhiskerPalette.accent)
        case .missing:
            Text("未设置").foregroundStyle(.secondary)
        case .unavailable:
            Text("读取失败").foregroundStyle(.secondary)
        case nil:
            EmptyView()
        }
    }

    private var readError: String? {
        if case let .unavailable(message) = status { return message }
        return nil
    }

    private func save() {
        guard canSave else { return }
        do {
            try settings.save(draft, for: provider)
            draft = ""
            writeError = nil
        } catch {
            writeError = error.localizedDescription
        }
    }

    private func remove() {
        do {
            try settings.save(nil, for: provider)
            draft = ""
            writeError = nil
            confirmsRemoval = false
        } catch {
            writeError = error.localizedDescription
        }
    }
}

struct LoginItemControls: View {
    @Bindable var settings: LoginItemSettings

    var body: some View {
        HStack {
            Toggle("登录时启动", isOn: Binding(get: { settings.isEnabled }, set: { enabled in
                Task { await settings.setEnabled(enabled) }
            }))
            .toggleStyle(.switch)
            .disabled(settings.isBusy)
            .help("登录 macOS 后自动在菜单栏运行 NetWhisker")
            .accessibilityIdentifier("launchAtLoginToggle")
            if settings.isBusy { ProgressView().controlSize(.small) }
        }
        if settings.status == .requiresApproval {
            Text(settings.statusMessage).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("打开系统设置") { Task { await settings.openSystemSettings() } }
                Button("取消申请") { Task { await settings.setEnabled(false) } }
                    .disabled(settings.isBusy)
            }
        } else if !settings.isBusy && (settings.status == .notFound || settings.status == .unknown) {
            Text(settings.statusMessage).font(.caption).foregroundStyle(.secondary)
        }
        if let error = settings.errorMessage {
            Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
        }
    }
}
