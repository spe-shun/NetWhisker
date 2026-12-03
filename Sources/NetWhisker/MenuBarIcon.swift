import AppKit
import NetWhiskerCore

@MainActor
enum MenuBarIcon {
    static func image(for status: NetworkMenuStatus) -> NSImage {
        let description = label(for: status)
        let image = NSImage(named: "bar-" + status.rawValue)
            ?? NSImage(systemSymbolName: "network", accessibilityDescription: description)
            ?? NSImage(size: NSSize(width: 18, height: 18))
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }

    static func label(for status: NetworkMenuStatus) -> String {
        switch status {
        case .active: "系统网络路径可用"
        case .pending: "网络路径状态待确认"
        case .failed: "上次 HTTPS 目标检测失败"
        case .offline: "系统无可用网络路径"
        case .paused: "网络监测已暂停"
        }
    }
}
