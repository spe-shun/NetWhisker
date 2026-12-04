import AppKit
import CoreText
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
        case .active: NSLocalizedString("系统网络路径可用", comment: "")
        case .pending: NSLocalizedString("网络路径状态待确认", comment: "")
        case .failed: NSLocalizedString("有网址最近检测失败", comment: "")
        case .offline: NSLocalizedString("系统无可用网络路径", comment: "")
        case .paused: NSLocalizedString("网络监测已暂停", comment: "")
        }
    }
}

@MainActor
struct MenuBarDisplay {
    static let speedWidth: CGFloat = 40

    private enum Content: Equatable {
        case status(NetworkMenuStatus)
        case speed(upload: String, download: String)
    }

    private var previous: Content?

    mutating func update(_ item: NSStatusItem, status: NetworkMenuStatus, description: String,
                         showRates: Bool, traffic: NetworkTrafficRate?) {
        guard let button = item.button else { return }
        let content: Content
        var help = "NetWhisker · " + description
        if showRates {
            let upload = MenuBarRate(traffic?.uploadBytesPerSecond)
            let download = MenuBarRate(traffic?.downloadBytesPerSecond)
            content = .speed(upload: upload.compact, download: download.compact)
            help += NSLocalizedString("\n上传：", comment: "") + upload.detail + NSLocalizedString("\n下载：", comment: "") + download.detail
        } else {
            content = .status(status)
        }

        if content != previous {
            let length: CGFloat
            switch content {
            case let .status(status):
                length = NSStatusItem.squareLength
                button.image = MenuBarIcon.image(for: status)
            case let .speed(upload, download):
                length = Self.speedWidth
                button.image = Self.speedImage(upload: upload, download: download)
            }
            if item.length != length { item.length = length }
            previous = content
        }
        if button.toolTip != help {
            button.toolTip = help
            button.setAccessibilityLabel(help.replacingOccurrences(of: "\n", with: "，"))
        }
    }

    private static let textAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold), .foregroundColor: NSColor.black
    ]

    private static func speedImage(upload: String, download: String) -> NSImage {
        let size = NSSize(width: 32, height: 19)
        let uploadLine = CTLineCreateWithAttributedString(NSAttributedString(string: upload, attributes: textAttributes))
        let downloadLine = CTLineCreateWithAttributedString(NSAttributedString(string: download, attributes: textAttributes))
        let image = NSImage(size: size, flipped: false) { _ in
            // AppKit tints this alpha mask for the actual menu bar appearance and selection.
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(1.15)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            func draw(_ line: CTLine, baseline: CGFloat, up: Bool) {
                let tip = baseline + (up ? 6 : 0.5)
                let tail = baseline + (up ? 0.5 : 6)
                let wing = tip + (up ? -2 : 2)
                context.move(to: CGPoint(x: 3, y: tail))
                context.addLine(to: CGPoint(x: 3, y: tip))
                context.move(to: CGPoint(x: 1, y: wing))
                context.addLine(to: CGPoint(x: 3, y: tip))
                context.addLine(to: CGPoint(x: 5, y: wing))
                context.strokePath()

                let width = CTLineGetTypographicBounds(line, nil, nil, nil)
                context.textMatrix = .identity
                context.textPosition = CGPoint(x: size.width - CGFloat(width), y: baseline)
                CTLineDraw(line, context)
            }
            draw(uploadLine, baseline: 10.8, up: true)
            draw(downloadLine, baseline: 1.1, up: false)
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct MenuBarRate {
    let compact: String
    let detail: String

    private static let units = ["B", "K", "M", "G", "T", "P", "E"]

    init(_ bytes: Double?) {
        guard let bytes, bytes.isFinite, bytes >= 0 else {
            compact = "—"
            detail = NSLocalizedString("等待采样", comment: "")
            return
        }
        if bytes > 0 && bytes < 1 {
            compact = "<1B"
            detail = NSLocalizedString("不足 1 字节/秒", comment: "")
            return
        }
        detail = bytes.formatted(.number.precision(.fractionLength(0))) + NSLocalizedString(" 字节/秒", comment: "")
        var scaled = bytes
        var index = 0
        while scaled >= 999.5 && index < Self.units.count - 1 {
            scaled /= 1_000
            index += 1
        }
        if scaled >= 999.5 {
            compact = ">99E"
        } else {
            let digits = index > 0 && scaled < 9.95 ? 1 : 0
            compact = scaled.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))
                .grouping(.never).precision(.fractionLength(0...digits))) + Self.units[index]
        }
    }
}
