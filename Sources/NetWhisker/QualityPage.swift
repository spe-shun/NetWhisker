import NetWhiskerCore
import SwiftUI

struct QualityPage: View {
    @Bindable var dashboard: NetworkDashboardModel
    @State private var showsSettings = false
    @State private var draft: TargetDraft?
    @State private var addedTargetID: UUID?
    @FocusState private var editorFocused: Bool

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    samplingSettings
                    targetList
                }
                .padding(22)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: addedTargetID) { _, id in
                if let id { scroll.scrollTo(id, anchor: .center) }
            }
            .task(id: draft?.id) {
                guard let id = draft?.id else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                scroll.scrollTo(id, anchor: .center)
                editorFocused = true
            }
        }
        .onExitCommand {
            if draft?.confirmDeletion == true {
                draft?.confirmDeletion = false
                editorFocused = true
            } else {
                endEditing()
            }
        }
    }

    private var samplingSettings: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                NetworkEmblem(symbol: "timer")
                VStack(alignment: .leading, spacing: 3) {
                    Text(NSLocalizedString("定时检测", comment: "")).font(.headline)
                    Text(String(format: NSLocalizedString("间隔 %1$@ · 超时 %2$@ 秒 · 同时 %3$@ 个", comment: ""), "\(intervalText(dashboard.qualityIntervalSeconds))", "\(dashboard.qualityTimeoutSeconds)", "\(dashboard.qualityConcurrency)"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button {
                    showsSettings.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .frame(width: 24, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(WhiskerPalette.accent)
                .accessibilityLabel(showsSettings ? NSLocalizedString("收起检测设置", comment: "") : NSLocalizedString("展开检测设置", comment: ""))
                .accessibilityIdentifier("quality-settings").help(NSLocalizedString("调整检测间隔、超时和并发数", comment: ""))
                Toggle(NSLocalizedString("定时检测", comment: ""), isOn: $dashboard.qualityEnabled)
                    .labelsHidden().toggleStyle(.switch)
                    .disabled(dashboard.qualityTargets.isEmpty)
                    .accessibilityIdentifier("quality-toggle")
                    .help(dashboard.qualityTargets.isEmpty ? NSLocalizedString("添加网址后可开启定时检测", comment: "") : NSLocalizedString("定时向每个网址发出 HTTPS HEAD 请求", comment: ""))
            }
            if showsSettings {
                Divider()
                QuerySettingPicker(title: NSLocalizedString("检测间隔", comment: ""), id: "quality-interval", options: NetworkDashboardModel.qualityIntervalOptions,
                              selection: $dashboard.qualityIntervalSeconds, format: intervalText)
                QuerySettingPicker(title: NSLocalizedString("请求超时", comment: ""), id: "quality-timeout", options: NetworkDashboardModel.qualityTimeoutOptions,
                              selection: $dashboard.qualityTimeoutSeconds) { String(format: NSLocalizedString("%1$@ 秒", comment: ""), "\($0)") }
                QuerySettingPicker(title: NSLocalizedString("同时检测数", comment: ""), id: "quality-concurrency", options: NetworkDashboardModel.qualityConcurrencyOptions,
                              selection: $dashboard.qualityConcurrency) { String(format: NSLocalizedString("%1$@ 个", comment: ""), "\($0)") }
            }
        }
        .controlSize(.small).tint(WhiskerPalette.accent)
        .padding(16)
        .background { MonitorSurface(accent: WhiskerPalette.accent) }
    }

    private func intervalText(_ seconds: Int) -> String {
        seconds.isMultiple(of: 60) ? String(format: NSLocalizedString("%1$@ 分钟", comment: ""), "\(seconds / 60)") : String(format: NSLocalizedString("%1$@ 秒", comment: ""), "\(seconds)")
    }

    private var targetList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Label(NSLocalizedString("检测网址", comment: ""), systemImage: "globe").font(.headline)
                Text(dashboard.qualityTargets.count.formatted())
                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button(NSLocalizedString("添加网址", comment: ""), systemImage: "plus") {
                    draft = TargetDraft()
                }
                .buttonStyle(.glass).controlSize(.small).disabled(draft != nil)
                .accessibilityIdentifier("quality-add")
                Button(NSLocalizedString("全部检测", comment: ""), systemImage: "arrow.clockwise", action: dashboard.checkAllQualityTargets)
                    .buttonStyle(.glassProminent).controlSize(.small).tint(WhiskerPalette.accent)
                    .disabled(dashboard.qualityTargets.allSatisfy(\.isChecking))
                    .accessibilityIdentifier("quality-check-all")
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            if let draft, draft.targetID == nil {
                Divider()
                editor.id(draft.id)
            }
            ForEach(dashboard.qualityTargets) { target in
                Divider()
                if draft?.targetID == target.id {
                    editor.id(target.id)
                } else {
                    QualityTargetRow(target: target, canEdit: draft == nil, check: {
                        dashboard.checkQualityTarget(target.id)
                    }, edit: {
                        draft = TargetDraft(target)
                    }).id(target.id)
                }
            }
            if dashboard.qualityTargets.isEmpty && draft == nil {
                Divider()
                Label(NSLocalizedString("尚未添加检测网址", comment: ""), systemImage: "link")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 34)
            }
        }
        .clipShape(.rect(cornerRadius: 16))
        .background { MonitorSurface() }
    }

    @ViewBuilder private var editor: some View {
        if let draft {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Image(systemName: draft.targetID == nil ? "plus" : "link")
                        .foregroundStyle(WhiskerPalette.accent)
                        .frame(width: 28, height: 28)
                        .background(WhiskerPalette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                    TextField(NSLocalizedString("域名或 HTTPS 网址", comment: ""), text: Binding(get: { self.draft?.text ?? "" }, set: { text in
                        guard self.draft?.id == draft.id, self.draft?.text != text else { return }
                        self.draft?.text = text
                        self.draft?.error = nil
                    }), prompt: Text(verbatim: "example.com/health"))
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                    .focused($editorFocused).onSubmit(save)
                    .disabled(draft.confirmDeletion)
                    .help(NSLocalizedString("可输入域名或完整的 HTTPS 网址", comment: ""))
                    .accessibilityIdentifier("quality-editor-field")
                    Button(action: save) {
                        Image(systemName: "checkmark").fontWeight(.semibold).frame(width: 17, height: 18)
                    }
                    .buttonStyle(.glassProminent).tint(WhiskerPalette.accent).controlSize(.small)
                    .disabled(draft.confirmDeletion || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel(NSLocalizedString("保存网址", comment: "")).accessibilityIdentifier("quality-editor-save").help(NSLocalizedString("保存", comment: ""))
                    Button(action: endEditing) {
                        Image(systemName: "xmark").frame(width: 24, height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .keyboardShortcut(draft.confirmDeletion ? nil : .cancelAction)
                    .accessibilityLabel(NSLocalizedString("取消编辑", comment: "")).accessibilityIdentifier("quality-editor-cancel").help(NSLocalizedString("取消", comment: ""))
                }
                if let error = draft.error {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.red).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("quality-editor-error")
                }
                if let targetID = draft.targetID {
                    HStack(spacing: 8) {
                        if draft.confirmDeletion {
                            Text(NSLocalizedString("删除这个网址？", comment: ""))
                            Spacer(minLength: 0)
                            Button(NSLocalizedString("取消", comment: "")) {
                                self.draft?.confirmDeletion = false
                                editorFocused = true
                            }.keyboardShortcut(.cancelAction)
                            Button(NSLocalizedString("确认删除", comment: ""), role: .destructive) {
                                dashboard.removeQualityTarget(targetID)
                                endEditing()
                            }.accessibilityIdentifier("quality-delete-confirm")
                        } else {
                            Spacer(minLength: 0)
                            Button(NSLocalizedString("删除网址", comment: ""), systemImage: "trash", role: .destructive) {
                                editorFocused = false
                                self.draft?.confirmDeletion = true
                            }.buttonStyle(.plain).foregroundStyle(.red).accessibilityIdentifier("quality-delete")
                        }
                    }.font(.caption).controlSize(.small)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(WhiskerPalette.accent.opacity(0.045))
        }
    }

    private func save() {
        guard let draft, !draft.confirmDeletion else { return }
        do {
            if let targetID = draft.targetID {
                try dashboard.updateQualityTarget(targetID, to: draft.text)
            } else {
                addedTargetID = try dashboard.addQualityTarget(draft.text)
            }
            endEditing()
        } catch {
            self.draft?.error = error.localizedDescription
            editorFocused = true
        }
    }

    private func endEditing() {
        editorFocused = false
        draft = nil
    }
}

private struct TargetDraft: Identifiable {
    let id: UUID
    let targetID: UUID?
    var text: String
    var error: String?
    var confirmDeletion = false

    init(_ target: NetworkQualityTarget? = nil) {
        id = target?.id ?? UUID()
        targetID = target?.id
        text = target?.url.absoluteString ?? ""
    }
}

private struct QualityTargetRow: View {
    let target: NetworkQualityTarget
    let canEdit: Bool
    let check: () -> Void
    let edit: () -> Void

    var body: some View {
        let address = target.url.absoluteString
        let summary = target.summary
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .foregroundStyle(WhiskerPalette.accent)
                    .frame(width: 28, height: 28)
                    .background(WhiskerPalette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: address).font(.body.weight(.semibold)).lineLimit(2)
                        .truncationMode(.middle).textSelection(.enabled).help(address)
                    HStack(spacing: 5) {
                        if target.isChecking {
                            ProgressView().controlSize(.mini)
                            Text(NSLocalizedString("检测中", comment: ""))
                        } else if let success = summary.lastSucceeded {
                            Image(systemName: success ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .foregroundStyle(success ? WhiskerPalette.accent : .orange)
                                .accessibilityHidden(true)
                            Text(success ? NSLocalizedString("最近成功", comment: "") : NSLocalizedString("最近失败", comment: ""))
                        } else {
                            Text(NSLocalizedString("近 1 小时无样本", comment: ""))
                        }
                        if let date = summary.lastCheckedAt, !target.isChecking {
                            Text(date, format: .dateTime.hour().minute().second())
                                .monospacedDigit().help(date.formatted(date: .abbreviated, time: .standard))
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button(action: check) {
                    Image(systemName: "arrow.clockwise").frame(width: 24, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(WhiskerPalette.accent).disabled(target.isChecking)
                    .accessibilityLabel(String(format: NSLocalizedString("检测 %1$@", comment: ""), "\(address)")).help(NSLocalizedString("立即检测这个网址", comment: ""))
                    .accessibilityIdentifier("quality-check-" + target.id.uuidString)
                Button(action: edit) {
                    Image(systemName: "pencil").frame(width: 24, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.secondary).disabled(!canEdit)
                    .accessibilityLabel(String(format: NSLocalizedString("编辑 %1$@", comment: ""), "\(address)")).help(NSLocalizedString("编辑或删除网址", comment: ""))
                    .accessibilityIdentifier("quality-edit-" + target.id.uuidString)
            }
            if summary.attempts > 0 {
                HStack(spacing: 14) {
                    metric(NSLocalizedString("1 小时成功率", comment: ""), summary.successRate?.formatted(.percent.precision(.fractionLength(0...1))) ?? "—")
                    metric(NSLocalizedString("最近耗时", comment: ""), summary.lastLatencyMilliseconds.map { $0.formatted(.number.precision(.fractionLength(0))) + " ms" } ?? "—")
                    metric(NSLocalizedString("成功 / 总次数", comment: ""), "\(summary.successes) / \(summary.attempts)")
                }
                .padding(.leading, 36)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.medium)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
