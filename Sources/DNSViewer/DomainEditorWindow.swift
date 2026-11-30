import AppKit
import Observation
import SwiftUI
import DNSViewerCore

/// Owns the editor independently of the transient status-item popover.
@MainActor
final class DomainEditorWindow: NSObject, NSWindowDelegate {
    static let shared = DomainEditorWindow()

    private var controller: NSWindowController?
    private var session: DomainEditorSession?

    func present(model: AppModel, entry: DomainEntry?) {
        let window: NSWindow
        if let existing = controller?.window {
            window = existing
        } else {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 132),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.tabbingMode = .disallowed
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.delegate = self
            window.center()
            controller = NSWindowController(window: window)
        }

        // Opening the menu again brings the existing editor forward without discarding its draft.
        // A different target can be opened after saving or cancelling the current edit.
        if !window.isVisible || session?.model !== model {
            let session = DomainEditorSession(model: model, entry: entry)
            self.session = session
            let view = DomainEditorContent(session: session,
                close: { [weak self] in self?.controller?.close() },
                contentHeightChanged: { [weak self, weak session] height in
                    guard let self, let session, self.session === session else { return }
                    self.resizeContent(height: height)
                })
            window.contentViewController = NSHostingController(rootView: view)
            window.title = entry == nil ? "添加域名" : "编辑域名"
            window.setContentSize(NSSize(width: 400, height: 132))
        }

        // The popover must finish handling its button action before the accessory app
        // activates and gives the independent window keyboard focus.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window else { return }
            NSApp.activate()
            self.controller?.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            self.session?.focusRequest += 1
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        session?.focusRequest += 1
    }

    func windowWillClose(_ notification: Notification) {
        session = nil
    }

    private func resizeContent(height: CGFloat) {
        guard let window = controller?.window else { return }
        let contentHeight = max(132, ceil(height))
        let target = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 400, height: contentHeight))
        var frame = window.frame
        guard abs(frame.height - target.height) > 0.5 else { return }
        // Keep the field in place when an error message adds a line below it.
        frame.origin.y += frame.height - target.height
        frame.size.height = target.height
        window.setFrame(frame, display: true)
    }
}

@MainActor @Observable
private final class DomainEditorSession {
    let model: AppModel
    let entry: DomainEntry?
    var value: String
    var error: String?
    var focusRequest = 0

    init(model: AppModel, entry: DomainEntry?) {
        self.model = model
        self.entry = entry
        value = entry?.domain ?? ""
    }
}

private struct DomainEditorContent: View {
    @Bindable var session: DomainEditorSession
    let close: () -> Void
    let contentHeightChanged: (CGFloat) -> Void
    @FocusState private var isDomainFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TextField("域名", text: $session.value, prompt: Text("example.com"))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .focused($isDomainFocused)
                .accessibilityIdentifier("domainEditorField")
                .help("只填写域名，不包含 https://、路径或端口")
                .onSubmit(save)
            if let error = session.error {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("domainEditorError")
            }
            HStack {
                Spacer()
                Button("取消", action: close).keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(session.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("domainEditorSave")
            }
        }
        .padding(20)
        .frame(width: 400)
        .frame(minHeight: 132, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeightChanged($0) }
        .defaultFocus($isDomainFocused, true)
        .onChange(of: session.focusRequest, initial: true) { _, _ in isDomainFocused = true }
        .onExitCommand(perform: close)
    }

    private func save() {
        if let entry = session.entry, !session.model.rows.contains(where: { $0.id == entry.id }) {
            session.error = "该域名已删除，请关闭后重新添加。"
            return
        }
        do {
            try session.model.saveDomain(session.value, id: session.entry?.id)
            close()
        } catch {
            session.error = error.localizedDescription
            isDomainFocused = true
        }
    }
}
