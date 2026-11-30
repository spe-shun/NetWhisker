import SwiftUI
import AppKit
import DNSViewerCore

@main
@MainActor enum DNSViewerApp {
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }
}

/// Own the native status item and popover independently of transient SwiftUI views.
/// Editors use their own NSWindow and survive the popover closing.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var inspectionController: NSWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "network", accessibilityDescription: "DNS Viewer")
            button.toolTip = "DNS Viewer"
            button.target = self
            button.action = #selector(togglePanel(_:))
        }
        statusItem = item
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: DNSPanel(model: model))
        model.start()
        // Shows the real status-item popover through the same action as a click.
        // No separate inspection window, domain query or DNS write is involved.
        if ProcessInfo.processInfo.arguments.contains("--inspect-menu") {
            let launcher = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 90),
                                    styleMask: [.titled, .closable], backing: .buffered, defer: false)
            launcher.title = "菜单栏检查"
            launcher.isReleasedWhenClosed = false
            launcher.contentViewController = NSHostingController(rootView:
                Button("打开菜单栏面板") { self.togglePanel(nil) }.padding(24))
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
        if popover.isShown { popover.performClose(sender); return }
        guard let button = statusItem?.button else { return }
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }
}
