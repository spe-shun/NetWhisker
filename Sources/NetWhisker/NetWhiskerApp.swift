import SwiftUI
import AppKit
import NetWhiskerCore

extension Notification.Name {
    static let dnsPanelCancelRequested = Notification.Name("com.speshun.netwhisker.panel.cancel-requested")
}

@main
@MainActor enum NetWhiskerApp {
    static func main() {
        if CommandLine.arguments.contains("--import-location-credentials") {
            FileHandle.standardError.write(Data("请在 NetWhisker 的「设置 → IP 归属地」中填写密钥。\n".utf8))
            exit(1)
        }
        LegacyInstallationMigration.prepare()
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }
}

/// Owns a screen-bounded native panel; result and error text only scroll inside it.
/// Hiding the panel preserves its hosting view and any unfinished inline edit.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = AppModel(iconLoader: SiteIconLoader.shared, moduleDefaults: .standard)
    private let loginItemSettings = LoginItemSettings()
    private let locationCredentials = LocationCredentialSettings()
    private let navigation = PanelNavigation()
    private let dashboard = NetworkDashboardModel()
    private let managementNavigation = ManagementNavigation()
    private let widgetPublisher = NetworkWidgetPublisher()
    private var managementWindow: NSWindow?
    private var finishing = false
    private var statusItem: NSStatusItem?
    private var displayedStatus: NetworkMenuStatus?
    private var panel: StatusPanel?
    private var hostingView: NSHostingView<MenuConsole>?
    private var inspectionController: NSWindowController?
    private var localEventMonitor: Any?
    private var globalEventMonitor: Any?
    private var trackingMenus = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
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
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(displaysSlept), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(displaysWoke), name: NSWorkspace.screensDidWakeNotification, object: nil)
        model.start()
        dashboard.start()
        observeReadings()
        // Preview the actual status image and open the real panel through its normal action.
        // This launcher never starts a domain query or changes DNS configuration.
        if ProcessInfo.processInfo.arguments.contains("--inspect-menu") {
            Task {
                let status = await SystemLoginItemService().status()
                print("NETWHISKER_LOGIN_ITEM_QA status=\(status)")
                fflush(stdout)
            }
            let launcher = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 90),
                                    styleMask: [.titled, .closable], backing: .buffered, defer: false)
            launcher.title = "菜单栏检查"
            launcher.isReleasedWhenClosed = false
            launcher.contentViewController = NSHostingController(rootView:
                HStack(spacing: 10) {
                    Image(nsImage: item.button?.image ?? MenuBarIcon.image(for: .pending))
                        .accessibilityLabel("NetWhisker 菜单栏图标")
                    Button("打开菜单栏面板") { self.togglePanel(nil) }
                }.padding(24))
            launcher.center()
            inspectionController = NSWindowController(window: launcher)
            inspectionController?.showWindow(nil)
            NSApp.activate()
            launcher.makeKeyAndOrderFront(nil)
        } else if !Self.isLoginLaunch && !ProcessInfo.processInfo.arguments.contains("--background") {
            showManagement()
        }
    }

    private static var isLoginLaunch: Bool {
        NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showManagement()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if urls.contains(where: { $0.scheme == "netwhisker" && $0.host == "network" }) {
            managementNavigation.selection = .overview
            showManagement()
        }
    }

    @objc private func showManagement() {
        closePanel()
        NSApp.setActivationPolicy(.regular)
        if managementWindow == nil {
            let root = NetworkManagementView(model: model, dashboard: dashboard,
                                             loginItemSettings: loginItemSettings, navigation: managementNavigation,
                                             locationCredentials: locationCredentials)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 620),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "NetWhisker"
            window.contentViewController = NSHostingController(rootView: root)
            window.toolbarStyle = .unified
            window.contentMinSize = NSSize(width: 740, height: 480)
            window.setContentSize(NSSize(width: 940, height: 620))
            window.center()
            window.setFrameAutosaveName("NetworkManagement")
            window.isReleasedWhenClosed = false
            window.delegate = self
            managementWindow = window
        }
        if managementWindow?.isMiniaturized == true { managementWindow?.deminiaturize(nil) }
        NSApp.activate()
        managementWindow?.makeKeyAndOrderFront(nil)
        updateVisibility()
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === managementWindow else { return }
        // AppKit may retain the closed window while the menu bar app stays resident.
        managementWindow?.contentViewController = nil
        managementWindow = nil
        NSApp.setActivationPolicy(.accessory)
        updateVisibility()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { updateVisibility() }
    func windowDidMiniaturize(_ notification: Notification) { updateVisibility() }
    func windowDidDeminiaturize(_ notification: Notification) { updateVisibility() }

    private var displaysSleeping = false
    private func updateVisibility() {
        let mainVisible = managementWindow.map { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } ?? false
        dashboard.setWindowVisible(!displaysSleeping && (mainVisible || panel?.isVisible == true))
    }

    @objc private func willSleep() { dashboard.setSleeping(true) }
    @objc private func didWake() { dashboard.setSleeping(false); updateVisibility() }
    @objc private func displaysSlept() { displaysSleeping = true; updateVisibility() }
    @objc private func displaysWoke() { displaysSleeping = false; updateVisibility() }

    private func observeReadings() {
        guard !finishing else { return }
        withObservationTracking {
            let traffic = dashboard.traffic
            let lastTraffic = dashboard.widgetTraffic
            let quality = dashboard.quality
            let showsQuality = dashboard.qualityEnabled || quality.attempts > 0
            let snapshot = NetworkWidgetSnapshot(environmentEnabled: dashboard.environmentEnabled,
                trafficEnabled: dashboard.trafficMode != .off, qualityEnabled: dashboard.qualityEnabled,
                environment: dashboard.environment?.serviceName ?? dashboard.environment?.interfaceName,
                uploadBytesPerSecond: lastTraffic?.uploadBytesPerSecond, downloadBytesPerSecond: lastTraffic?.downloadBytesPerSecond,
                sampledAt: lastTraffic?.sampledAt, successfulProbes: quality.attempts > 0 ? quality.successes : nil,
                completedProbes: quality.attempts > 0 ? quality.attempts : nil, qualitySampledAt: quality.lastCheckedAt, updatedAt: Date(),
                qualityTargetCount: showsQuality ? dashboard.qualityTargets.count : nil,
                qualityIntervalSeconds: dashboard.qualityEnabled ? dashboard.qualityIntervalSeconds : nil)
            widgetPublisher.publish(snapshot, isSamplingTraffic: traffic != nil,
                                    qualityConfiguration: showsQuality ? dashboard.qualityConfigurationRevision : nil)
            if let item = statusItem, let button = item.button {
                let status = dashboard.menuStatus
                let changedStatus = displayedStatus != status
                if changedStatus {
                    button.image = MenuBarIcon.image(for: status)
                    displayedStatus = status
                }
                let text: String
                if dashboard.trafficMode == .always, let traffic {
                    text = " ↓" + MenuRate.format(traffic.downloadBytesPerSecond) + " ↑" + MenuRate.format(traffic.uploadBytesPerSecond)
                } else { text = "" }
                let changedSpeed = text != button.title
                if changedSpeed {
                    item.length = text.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
                    button.imagePosition = text.isEmpty ? .imageOnly : .imageLeading
                    button.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
                    button.title = text
                }
                let label: String
                if status == .failed {
                    label = "NetWhisker · \(dashboard.qualityTargets.count) 个网址中有 \(dashboard.qualityTargets.count(where: \.failedOnCurrentPath)) 个最近检测失败"
                } else {
                    label = "NetWhisker · " + MenuBarIcon.label(for: status)
                }
                let changedLabel = button.toolTip != label
                if changedLabel { button.toolTip = label }
                if changedLabel || changedSpeed { button.setAccessibilityLabel(label + text) }
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeReadings() }
        }
    }

    private func installMainMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "NetWhisker")
        let settingsItem = appMenu.addItem(withTitle: "设置…", action: #selector(openSettings(_:)), keyEquivalent: ",")
        settingsItem.target = self
        let mainItem = appMenu.addItem(withTitle: "打开网络管理", action: #selector(showManagement), keyEquivalent: "0")
        mainItem.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 NetWhisker", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        let windowItem = NSMenuItem()
        windowItem.submenu = windowMenu
        menu.addItem(windowItem)
        NSApp.windowsMenu = windowMenu
        NSApp.mainMenu = menu
    }

    @objc private func togglePanel(_ sender: Any?) {
        if panel?.isVisible == true { closePanel(); return }
        guard let frame = currentPanelFrame() else { return }
        if panel == nil { createPanel(frame: frame) }
        updatePanel(frame: frame)
        model.refreshPresentationDate()
        if navigation.showsSettings { Task { await loginItemSettings.refresh() } }
        NSApp.activate()
        panel?.makeKeyAndOrderFront(nil)
        updateVisibility()
        installDismissalMonitors()
        logPanelGeometry(event: "shown")
    }

    @objc private func openSettings(_ sender: Any?) {
        if managementWindow?.isKeyWindow == true && panel?.isVisible != true {
            managementNavigation.selection = .settings
            return
        }
        navigation.showsSettings = true
        if panel?.isVisible != true {
            togglePanel(nil)
        } else {
            Task { await loginItemSettings.refresh() }
        }
    }

    private func currentPanelFrame() -> CGRect? {
        let size: CGSize
        if navigation.showsSettings { size = CGSize(width: 394, height: 482) }
        else if navigation.showsDNSDetails && model.dnsEnabled { size = CGSize(width: 480, height: 560) }
        else {
            size = CGSize(width: 372, height: MenuConsole.homeHeight(model: model, dashboard: dashboard))
        }
        return PanelPlacement.frame(for: statusItem?.button, preferredSize: size)
    }

    private func makeConsole(size: CGSize) -> MenuConsole {
        MenuConsole(model: model, dashboard: dashboard, navigation: navigation, login: loginItemSettings,
                    locationCredentials: locationCredentials, size: size,
                    openMain: { [weak self] page in
                        self?.managementNavigation.selection = page
                        self?.showManagement()
                    }, close: { [weak self] in self?.closePanel() },
                    resize: { [weak self] in
                        guard let self, let frame = self.currentPanelFrame(), self.panel?.isVisible == true else { return }
                        self.updatePanel(frame: frame)
                    })
    }

    private func createPanel(frame: CGRect) {
        let panel = StatusPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "NetWhisker"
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
        let hosting = NSHostingView(rootView: makeConsole(size: frame.size))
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
            hostingView?.rootView = makeConsole(size: frame.size)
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
        updateVisibility()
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
        guard let frame = currentPanelFrame() else { closePanel(); return }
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
                FileHandle.standardOutput.write(Data("NETWHISKER_PANEL_QA ".utf8) + data + Data("\n".utf8))
            }
        }
    }

    @objc private func menuBeganTracking(_ notification: Notification) { trackingMenus += 1 }
    @objc private func menuEndedTracking(_ notification: Notification) { trackingMenus = max(0, trackingMenus - 1) }

    func applicationDidResignActive(_ notification: Notification) { closePanel() }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Re-read changes made in System Settings when the user returns; no polling.
        if panel?.isVisible == true && navigation.showsSettings {
            Task { await loginItemSettings.refresh() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        closePanel()
        finishing = true
        dashboard.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }
}

@MainActor private final class StatusPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
