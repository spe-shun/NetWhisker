import AppKit
import SwiftUI

@MainActor
enum NativeMenuItem {
    case action(title: String, subtitle: String? = nil, systemImage: String? = nil, isEnabled: Bool = true,
                isSelected: Bool = false, handler: @MainActor () -> Void)
    case submenu(title: String, subtitle: String? = nil, isEnabled: Bool = true, items: [NativeMenuItem])
    case label(title: String)
    case separator
}

/// A stable AppKit control whose menu is built only when the user opens it.
/// Keeping NSMenu creation outside SwiftUI updates avoids its popup adaptor update path.
struct NativeMenuButton: NSViewRepresentable {
    var title: String = ""
    var systemImage: String? = nil
    let accessibilityLabel: String
    let items: [NativeMenuItem]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MenuTriggerButton {
        let button = MenuTriggerButton()
        button.setButtonType(.momentaryPushIn)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.controlSize = .small
        button.font = .systemFont(ofSize: 13)
        button.lineBreakMode = .byTruncatingTail
        button.alignment = .left
        button.target = context.coordinator
        button.action = #selector(Coordinator.openMenu(_:))
        updateNSView(button, context: context)
        return button
    }

    func updateNSView(_ button: MenuTriggerButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.items = items
        if button.title != title { button.title = title }
        if coordinator.imageName != systemImage {
            coordinator.imageName = systemImage
            button.image = systemImage.flatMap(MenuSymbols.image(named:))
        }
        let hasTitle = !title.isEmpty
        if coordinator.hasTitle != hasTitle {
            coordinator.hasTitle = hasTitle
            button.font = .systemFont(ofSize: 13, weight: hasTitle ? .semibold : .regular)
        }
        let imagePosition: NSControl.ImagePosition = systemImage == nil ? .noImage : title.isEmpty ? .imageOnly : .imageTrailing
        if button.imagePosition != imagePosition { button.imagePosition = imagePosition }
        if coordinator.accessibilityLabel != accessibilityLabel {
            coordinator.accessibilityLabel = accessibilityLabel
            button.setAccessibilityLabel(accessibilityLabel)
        }
        if button.isEnabled != context.environment.isEnabled { button.isEnabled = context.environment.isEnabled }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MenuTriggerButton, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? nsView.intrinsicContentSize.width
        let height = proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? 26
        return CGSize(width: max(0, width), height: max(0, height))
    }

    static func dismantleNSView(_ button: MenuTriggerButton, coordinator: Coordinator) {
        button.target = nil
        button.action = nil
        coordinator.activeMenu?.cancelTrackingWithoutAnimation()
    }

    @MainActor final class Coordinator: NSObject {
        var items: [NativeMenuItem] = []
        var imageName: String?
        var hasTitle: Bool?
        var accessibilityLabel: String?
        fileprivate var activeMenu: NSMenu?
        private var handlers: [Int: @MainActor () -> Void] = [:]
        private var selectedHandler: (@MainActor () -> Void)?
        private var isPresentationScheduled = false

        @objc fileprivate func openMenu(_ sender: NSButton) {
            guard activeMenu == nil, !isPresentationScheduled, sender.isEnabled, sender.window?.isVisible == true else { return }
            isPresentationScheduled = true
            // Return from the button/AXPress action before entering NSMenu's nested event loop.
            DispatchQueue.main.async { [weak self, weak sender] in
                guard let self else { return }
                self.isPresentationScheduled = false
                guard let sender else { return }
                self.showMenu(sender)
            }
        }

        private func showMenu(_ sender: NSButton) {
            guard activeMenu == nil, sender.isEnabled, sender.window?.isVisible == true else { return }
            handlers.removeAll(keepingCapacity: true)
            selectedHandler = nil
            let menu = makeMenu(items)
            guard !menu.items.isEmpty else { return }
            activeMenu = menu
            // NSMenu posts its normal begin/end tracking notifications. Run the selected
            // action only after tracking returns, so a new editor cannot be dismissed by it.
            let belowButton = NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.maxY : sender.bounds.minY)
            menu.popUp(positioning: nil, at: belowButton, in: sender)
            let handler = selectedHandler
            selectedHandler = nil
            handlers.removeAll(keepingCapacity: true)
            activeMenu = nil
            if let handler { DispatchQueue.main.async { handler() } }
        }

        private func makeMenu(_ items: [NativeMenuItem], title: String = "", allowsActions: Bool = true) -> NSMenu {
            let menu = NSMenu(title: title)
            menu.autoenablesItems = false
            for item in items {
                let menuItem: NSMenuItem
                switch item {
                case let .action(title, subtitle, systemImage, isEnabled, isSelected, handler):
                    menuItem = NSMenuItem(title: title, action: #selector(selectItem(_:)), keyEquivalent: "")
                    menuItem.target = self
                    menuItem.isEnabled = allowsActions && isEnabled
                    menuItem.state = isSelected ? .on : .off
                    menuItem.image = systemImage.flatMap(MenuSymbols.image(named:))
                    menuItem.subtitle = subtitle
                    menuItem.setAccessibilityLabel(title)
                    if let subtitle { menuItem.setAccessibilityHelp(subtitle) }
                    if menuItem.isEnabled {
                        // Every action in the menu tree shares this coordinator.
                        let tag = handlers.count
                        menuItem.tag = tag
                        handlers[tag] = handler
                    }
                case let .submenu(title, subtitle, isEnabled, children):
                    menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    let canOpen = allowsActions && isEnabled && !children.isEmpty
                    menuItem.submenu = makeMenu(children, title: title, allowsActions: canOpen)
                    menuItem.isEnabled = canOpen
                    menuItem.subtitle = subtitle
                    menuItem.setAccessibilityLabel(title)
                    if let subtitle { menuItem.setAccessibilityHelp(subtitle) }
                case .label(let title):
                    menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    menuItem.isEnabled = false
                    menuItem.setAccessibilityLabel(title)
                case .separator:
                    menuItem = .separator()
                }
                menu.addItem(menuItem)
            }
            return menu
        }

        @objc private func selectItem(_ sender: NSMenuItem) {
            guard sender.isEnabled else { return }
            selectedHandler = handlers[sender.tag]
        }
    }
}

@MainActor final class MenuTriggerButton: NSButton {
    override var intrinsicContentSize: NSSize {
        NSSize(width: title.isEmpty ? 26 : min(280, max(26, super.intrinsicContentSize.width)), height: 26)
    }
}

@MainActor private enum MenuSymbols {
    private static var cache: [String: NSImage] = [:]
    private static var unavailable = Set<String>()

    static func image(named name: String) -> NSImage? {
        if let image = cache[name] { return image }
        guard !unavailable.contains(name) else { return nil }
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            unavailable.insert(name)
            return nil
        }
        image.size = NSSize(width: 14, height: 14)
        cache[name] = image
        return image
    }
}
