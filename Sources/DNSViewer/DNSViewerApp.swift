import SwiftUI
import AppKit
import DNSViewerCore

@MainActor private enum AppContext {
    static let model = AppModel()
}

@main
struct DNSViewerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        MenuBarExtra("DNS Viewer", systemImage: "network") {
            DNSPanel(model: AppContext.model)
                .task { AppContext.model.start() }
        }
        .menuBarExtraStyle(.window)
    }
}

/// A developer-only presentation of the identical panel for native UI inspection.
/// It performs no query and never writes network configuration.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var inspectionWindow: NSWindow?
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.arguments.contains("--inspect-window") else { return }
        let view = DNSPanel(model: AppContext.model).task { AppContext.model.start() }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "DNS Viewer"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        inspectionWindow = window
    }
}
