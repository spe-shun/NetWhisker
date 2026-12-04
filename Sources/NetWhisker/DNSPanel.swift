import SwiftUI
import AppKit
import NetWhiskerCore

struct DNSPanel: View {
    @Bindable var model: AppModel
    @State private var showsQuerySettings = false
    @State private var draft: DomainDraft?
    @State private var scrollRequest: EditorScrollRequest?
    @FocusState private var editorFocused: Bool

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    querySettings
                    domainList
                }
                .padding(22)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .task(id: scrollRequest?.id) {
                guard let request = scrollRequest else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                scroll.scrollTo(request.target, anchor: .center)
                if request.focusEditor && draft?.id == request.target { editorFocused = true }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onExitCommand {
            if draft?.confirmDeletion == true { setDeleteConfirmation(false) }
            else if draft != nil { cancelEditing() }
        }
    }

    private var querySettings: some View {
        DisclosureGroup(isExpanded: $showsQuerySettings) {
            VStack(spacing: 8) {
                QuerySettingPicker(title: NSLocalizedString("解析超时", comment: ""), id: "dns-timeout", options: AppModel.dnsTimeoutOptions,
                                   selection: $model.dnsTimeoutSeconds) { String(format: NSLocalizedString("%1$@ 秒", comment: ""), "\($0)") }
                    .help(NSLocalizedString("每个域名等待 IPv4 和 IPv6 解析结果的最长时间", comment: ""))
                QuerySettingPicker(title: NSLocalizedString("同时查询域名数", comment: ""), id: "dns-concurrency", options: AppModel.dnsConcurrencyOptions,
                                   selection: $model.dnsConcurrency) { String(format: NSLocalizedString("%1$@ 个", comment: ""), "\($0)") }
            }
            .controlSize(.small)
            .padding(.top, 8)
        } label: {
            Label(NSLocalizedString("查询设置", comment: ""), systemImage: "slider.horizontal.3")
                .font(.subheadline.weight(.medium))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background { MonitorSurface() }
    }

    private var domainList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Label(NSLocalizedString("域名", comment: ""), systemImage: "globe").font(.headline)
                Text(model.rows.count.formatted()).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                queryActions
                moreMenu
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            Divider()
            if let draft, draft.entryID == nil {
                editor.id(draft.id)
                if !model.rows.isEmpty { Divider() }
            }
            // These rows contain AppKit menu bridges and keep their expansion state.
            ForEach(model.rows) { row in
                if model.rows.first?.id != row.id { Divider() }
                if draft?.entryID == row.id {
                    editor.id(row.id)
                } else {
                    DomainResultRow(row: row, model: model,
                                    canEdit: draft == nil, edit: { beginEditing(row.entry) })
                        .id(row.id)
                }
            }
            if model.rows.isEmpty && draft == nil {
                Label(NSLocalizedString("尚未添加域名", comment: ""), systemImage: "globe")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 34)
            }
            if let error = model.editingError { errorLabel(error) }
            if let error = model.queryStorageError { errorLabel(error) }
            ForEach(locationErrors, id: \.text) { location in
                LocationNotice(location: location)
                    .padding(.horizontal, 14).padding(.vertical, 8)
            }
        }
        .background { MonitorSurface() }
    }

    private func errorLabel(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.callout).foregroundStyle(.red).textSelection(.enabled)
            .padding(.horizontal, 14).padding(.vertical, 8)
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

    @ViewBuilder private var queryActions: some View {
        Button(NSLocalizedString("添加域名", comment: ""), systemImage: "plus") { beginEditing(nil) }
            .buttonStyle(.glass).controlSize(.small).disabled(draft != nil)
        if model.isQuerying {
            Button(NSLocalizedString("取消全部", comment: "")) { model.cancelAll() }.buttonStyle(.bordered).controlSize(.small)
        }
        Button(NSLocalizedString("全部查询", comment: ""), systemImage: "arrow.clockwise") { model.queryAll() }
            .buttonStyle(.glassProminent).controlSize(.small)
            .tint(WhiskerPalette.accent).disabled(model.rows.isEmpty)
    }

    private var moreMenu: some View {
        NativeMenuButton(systemImage: "ellipsis.circle", accessibilityLabel: NSLocalizedString("更多", comment: ""), items: [
            .action(title: "Proxycheck") { open("https://proxycheck.io") },
            .action(title: "DB-IP") { open("https://db-ip.com") },
            .action(title: "BrowserLeaks", systemImage: "arrow.up.right.square") { open("https://browserleaks.com/ip") }
        ])
        .frame(width: 26, height: 26).help(NSLocalizedString("更多", comment: ""))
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
