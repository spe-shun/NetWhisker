import SwiftUI
import AppKit
import DNSViewerCore

extension Notification.Name {
    static let dnsPanelCancelRequested = Notification.Name("com.speshun.dns-viewer.panel.cancel-requested")
}

@main
@MainActor enum DNSViewerApp {
    static func main() {
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--import-location-credentials") {
            guard arguments.indices.contains(index + 1) else {
                FileHandle.standardError.write(Data("缺少归属地配置文件路径。\n".utf8))
                exit(1)
            }
            do {
                let providers = try LocationCredentialStore.importRuntimeConfiguration(at: URL(fileURLWithPath: arguments[index + 1]))
                print("已导入：" + providers.joined(separator: "、"))
            } catch {
                FileHandle.standardError.write(Data("归属地凭据导入失败，请检查指定文件和钥匙串访问权限。\n".utf8))
                exit(1)
            }
            return
        }
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }
}

/// Owns a screen-bounded native panel; result and error text only scroll inside it.
/// Hiding the panel preserves its hosting view and any unfinished inline edit.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel(iconLoader: SiteIconLoader.shared)
    private let loginItemSettings = LoginItemSettings()
    private var statusItem: NSStatusItem?
    private var panel: StatusPanel?
    private var hostingView: NSHostingView<DNSPanel>?
    private var inspectionController: NSWindowController?
    private var settingsController: NSWindowController?
    private var localEventMonitor: Any?
    private var globalEventMonitor: Any?
    private var trackingMenus = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = MenuBarIcon.image
            button.toolTip = "DNS Viewer"
            button.setAccessibilityLabel("DNS Viewer")
            button.target = self
            button.action = #selector(togglePanel(_:))
        }
        statusItem = item
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuBeganTracking(_:)),
            name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuEndedTracking(_:)),
            name: NSMenu.didEndTrackingNotification, object: nil)
        model.start()
        // Preview the actual status image and open the real panel through its normal action.
        // This launcher never starts a domain query or changes DNS configuration.
        if ProcessInfo.processInfo.arguments.contains("--inspect-menu") {
            Task {
                let status = await SystemLoginItemService().status()
                print("DNS_VIEWER_LOGIN_ITEM_QA status=\(status)")
                fflush(stdout)
            }
            let launcher = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 90),
                                    styleMask: [.titled, .closable], backing: .buffered, defer: false)
            launcher.title = "菜单栏检查"
            launcher.isReleasedWhenClosed = false
            launcher.contentViewController = NSHostingController(rootView:
                HStack(spacing: 10) {
                    Image(nsImage: item.button?.image ?? MenuBarIcon.image)
                        .accessibilityLabel("DNS Viewer 菜单栏图标")
                    Button("打开菜单栏面板") { self.togglePanel(nil) }
                }.padding(24))
            launcher.center()
            inspectionController = NSWindowController(window: launcher)
            inspectionController?.showWindow(nil)
            NSApp.activate()
            launcher.makeKeyAndOrderFront(nil)
        }
    }

    private func installMainMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "DNS Viewer")
        let settingsItem = appMenu.addItem(withTitle: "设置…", action: #selector(openSettings(_:)), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 DNS Viewer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        menu.addItem(editItem)
        NSApp.mainMenu = menu
    }

    @objc private func togglePanel(_ sender: Any?) {
        if panel?.isVisible == true { closePanel(); return }
        guard let frame = PanelPlacement.frame(for: statusItem?.button) else { return }
        if panel == nil { createPanel(frame: frame) }
        updatePanel(frame: frame)
        model.refreshPresentationDate()
        NSApp.activate()
        panel?.makeKeyAndOrderFront(nil)
        installDismissalMonitors()
        logPanelGeometry(event: "shown")
    }

    @objc private func openSettings(_ sender: Any?) {
        closePanel()
        if settingsController == nil {
            let content = NSHostingController(rootView: SettingsView(settings: loginItemSettings))
            content.sizingOptions = [.minSize, .intrinsicContentSize, .maxSize]
            let window = NSWindow(contentViewController: content)
            window.styleMask = [.titled, .closable]
            window.title = "设置"
            window.isReleasedWhenClosed = false
            window.center()
            settingsController = NSWindowController(window: window)
        }
        Task { await loginItemSettings.refresh() }
        NSApp.activate()
        settingsController?.showWindow(nil)
        settingsController?.window?.makeKeyAndOrderFront(nil)
    }

    private func createPanel(frame: CGRect) {
        let panel = StatusPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "DNS Viewer"
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.onCancel = {
            NotificationCenter.default.post(name: .dnsPanelCancelRequested, object: nil)
        }

        // A single native popover material provides a continuous backdrop without
        // refracting window edges behind the full panel. Controls may still use glass.
        let background = PanelBackgroundView(frame: CGRect(origin: .zero, size: frame.size))
        let hosting = NSHostingView(rootView: DNSPanel(model: model, width: frame.width, height: frame.height,
            onClose: { [weak self] in self?.closePanel() },
            onOpenSettings: { [weak self] in self?.openSettings(nil) }))
        hosting.sizingOptions = []
        hosting.frame = background.bounds
        hosting.autoresizingMask = [.width, .height]
        background.configureHosting(hosting)
        background.addSubview(hosting)
        panel.contentView = background
        self.panel = panel
        hostingView = hosting
    }

    private func updatePanel(frame: CGRect) {
        guard let panel else { return }
        if panel.frame.size != frame.size {
            hostingView?.rootView = DNSPanel(model: model, width: frame.width, height: frame.height,
                onClose: { [weak self] in self?.closePanel() },
                onOpenSettings: { [weak self] in self?.openSettings(nil) })
        }
        panel.setFrame(frame, display: panel.isVisible)
    }

    private func closePanel() {
        let local = localEventMonitor
        let global = globalEventMonitor
        localEventMonitor = nil
        globalEventMonitor = nil
        if let local { NSEvent.removeMonitor(local) }
        if let global { NSEvent.removeMonitor(global) }
        // Do not replace the root view or end editing here: its draft survives hiding.
        panel?.orderOut(nil)
    }

    private func installDismissalMonitors() {
        guard localEventMonitor == nil else { return }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, panel.isVisible else { return }
                // Native menus and child popovers manage their own tracking and dismissal.
                if self.trackingMenus > 0 || self.belongsToPanel(event.window) {
                    return
                }
                let location = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
                if panel.frame.contains(location) { return }
                if let statusWindow = self.statusItem?.button?.window, event.window === statusWindow { return }
                if let window = event.window, window.level >= .popUpMenu { return }
                self.closePanel()
            }
            return event
        }
        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in self?.closePanel() }
        }
    }

    private func belongsToPanel(_ window: NSWindow?) -> Bool {
        var current = window
        while let candidate = current {
            if candidate === panel { return true }
            current = candidate.parent
        }
        return false
    }

    @objc private func screenParametersChanged(_ notification: Notification) {
        guard panel?.isVisible == true else { return }
        guard let frame = PanelPlacement.frame(for: statusItem?.button) else { closePanel(); return }
        updatePanel(frame: frame)
        logPanelGeometry(event: "screenChanged")
    }

    private func logPanelGeometry(event: String) {
        guard ProcessInfo.processInfo.arguments.contains("--inspect-menu") else { return }
        DispatchQueue.main.async { [weak self] in
            guard let panel = self?.panel, panel.isVisible else { return }
            let frame = panel.frame
            let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }) ?? panel.screen
            guard let visible = screen?.visibleFrame else { return }
            func values(_ rect: CGRect) -> [String: Double] {
                ["x": Double(rect.origin.x), "y": Double(rect.origin.y),
                 "width": Double(rect.width), "height": Double(rect.height)]
            }
            let observation: [String: Any] = ["event": event, "panelFrame": values(frame),
                "contentBounds": values(panel.contentView?.bounds ?? .zero),
                "visibleFrame": values(visible), "contained": visible.contains(frame)]
            if let data = try? JSONSerialization.data(withJSONObject: observation, options: [.sortedKeys]) {
                FileHandle.standardOutput.write(Data("DNS_VIEWER_PANEL_QA ".utf8) + data + Data("\n".utf8))
            }
        }
    }

    @objc private func menuBeganTracking(_ notification: Notification) { trackingMenus += 1 }
    @objc private func menuEndedTracking(_ notification: Notification) { trackingMenus = max(0, trackingMenus - 1) }

    func applicationDidResignActive(_ notification: Notification) { closePanel() }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Re-read changes made in System Settings when the user returns; no polling.
        if settingsController?.window?.isVisible == true {
            Task { await loginItemSettings.refresh() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        closePanel()
        NotificationCenter.default.removeObserver(self)
    }
}

@MainActor private final class StatusPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
