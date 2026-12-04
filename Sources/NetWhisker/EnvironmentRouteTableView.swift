import AppKit
import NetWhiskerCore
import SwiftUI

struct EnvironmentRouteTableView: NSViewRepresentable {
    let routes: [LocalRoute]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = RouteTable()
        table.style = .fullWidth
        table.usesAutomaticRowHeights = false
        table.rowHeight = 24
        table.intercellSpacing = NSSize(width: 8, height: 0)
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.setAccessibilityIdentifier("environment-route-table")
        table.setAccessibilityLabel(NSLocalizedString("路由表", comment: ""))
        for field in Column.allCases {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(field.rawValue))
            column.title = NSLocalizedString(field.rawValue, comment: "")
            column.minWidth = 48
            column.width = field.width
            column.resizingMask = .userResizingMask
            table.addTableColumn(column)
        }
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard context.coordinator.routes != routes, let table = scroll.documentView as? NSTableView else { return }
        context.coordinator.routes = routes
        table.reloadData()
    }

    // The viewport size comes from the window. Measuring all routes would defeat row reuse.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 540
        let height = proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? 300
        return CGSize(width: width, height: height)
    }

    private enum Column: String, CaseIterable {
        case destination = "目的地", gateway = "网关", interface = "接口", flags = "标志", expires = "到期（秒）"

        var width: CGFloat {
            switch self {
            case .destination: 200
            case .gateway: 175
            case .interface: 64
            case .flags: 72
            case .expires: 82
            }
        }

        func value(for route: LocalRoute) -> String {
            switch self {
            case .destination: route.destination
            case .gateway: route.gateway
            case .interface: route.interface
            case .flags: route.flags
            case .expires: route.expires ?? "—"
            }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var routes: [LocalRoute] = []

        func numberOfRows(in tableView: NSTableView) -> Int { routes.count }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column, let field = Column(rawValue: column.identifier.rawValue),
                  routes.indices.contains(row) else { return nil }
            let label: NSTextField
            if let reused = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? NSTextField {
                label = reused
            } else {
                label = NSTextField(labelWithString: "")
                label.identifier = column.identifier
                label.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
                label.lineBreakMode = .byTruncatingMiddle
                label.maximumNumberOfLines = 1
                label.setAccessibilityLabel(column.title)
            }
            let raw = field.value(for: routes[row])
            label.stringValue = raw
            var help = raw
            if field == .flags {
                for flag in raw {
                    help += "\n\(flag)  \(flagMeanings[flag] ?? NSLocalizedString("未知标志", comment: ""))"
                }
            }
            label.toolTip = help
            label.setAccessibilityValue(raw)
            label.setAccessibilityHelp(help)
            return label
        }
    }

    private final class RouteTable: NSTableView {
        override func menu(for event: NSEvent) -> NSMenu? {
            let point = convert(event.locationInWindow, from: nil)
            let row = row(at: point)
            let column = column(at: point)
            guard row >= 0, column >= 0,
                  let label = view(atColumn: column, row: row, makeIfNecessary: false) as? NSTextField else { return nil }
            let menu = NSMenu()
            let copy = menu.addItem(withTitle: NSLocalizedString("拷贝", comment: ""), action: #selector(copyCell(_:)), keyEquivalent: "")
            copy.target = self
            copy.representedObject = label.stringValue
            return menu
        }

        @objc private func copyCell(_ item: NSMenuItem) {
            guard let text = item.representedObject as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    // Case matters in the flag column from macOS netstat(1).
    private static let flagMeanings: [Character: String] = [
        "1": NSLocalizedString("协议专用标志 1", comment: ""), "2": NSLocalizedString("协议专用标志 2", comment: ""), "3": NSLocalizedString("协议专用标志 3", comment: ""),
        "B": NSLocalizedString("静默丢弃数据包", comment: ""), "b": NSLocalizedString("广播地址", comment: ""),
        "C": NSLocalizedString("使用时派生新路由", comment: ""), "c": NSLocalizedString("按协议要求派生新路由", comment: ""),
        "D": NSLocalizedString("通过重定向动态创建", comment: ""), "G": NSLocalizedString("经网关转发", comment: ""), "H": NSLocalizedString("指向单个主机", comment: ""),
        "I": NSLocalizedString("限定于指定接口", comment: ""), "i": NSLocalizedString("持有接口引用", comment: ""),
        "L": NSLocalizedString("已有有效的链路层地址映射", comment: ""), "M": NSLocalizedString("通过重定向动态修改", comment: ""), "m": NSLocalizedString("组播地址", comment: ""),
        "R": NSLocalizedString("拒绝转发，主机或网络不可达", comment: ""), "r": NSLocalizedString("目标主机是默认路由器", comment: ""),
        "S": NSLocalizedString("手动添加的静态路由", comment: ""), "U": NSLocalizedString("路由可用", comment: ""), "W": NSLocalizedString("由其他路由派生", comment: ""),
        "X": NSLocalizedString("由外部进程解析链路层地址", comment: ""), "Y": NSLocalizedString("代理路由，派生路由不限于指定接口", comment: ""),
        "g": NSLocalizedString("目的地位于公共互联网（策略提示）", comment: "")
    ]
}
