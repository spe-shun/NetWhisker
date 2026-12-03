import SwiftUI
import NetWhiskerCore

struct SettingsView: View {
    @Bindable var settings: LoginItemSettings

    var body: some View {
        Form {
            Section("启动") {
                LoginItemControls(settings: settings)
            }
        }
        .formStyle(.grouped)
        .tint(WhiskerPalette.accent)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
