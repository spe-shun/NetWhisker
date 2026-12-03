import AppKit
import NetWhiskerCore

@MainActor
enum PanelPlacement {
    static func frame(for button: NSStatusBarButton?, preferredSize: CGSize = CGSize(width: 480, height: 560)) -> CGRect? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        let pointer = NSEvent.mouseLocation
        let anchor: CGRect
        let screen: NSScreen
        if let button, let window = button.window, window.isVisible {
            let candidate = window.convertToScreen(button.convert(button.bounds, to: nil))
            if isUsable(candidate), let candidateScreen = screens
                .filter({ $0.frame.intersects(candidate) })
                .max(by: { intersectionArea($0.frame, candidate) < intersectionArea($1.frame, candidate) }) {
                anchor = candidate
                screen = candidateScreen
            } else {
                screen = screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main ?? screens[0]
                anchor = fallbackAnchor(on: screen, near: pointer)
            }
        } else {
            screen = screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main ?? screens[0]
            anchor = fallbackAnchor(on: screen, near: pointer)
        }

        // visibleFrame already excludes the menu bar, Dock and camera area. Intersect it
        // with the full screen's safe area, rather than subtracting the top inset twice.
        let insets = screen.safeAreaInsets
        let fullFrame = screen.frame
        let safeArea = CGRect(x: fullFrame.minX + insets.left, y: fullFrame.minY + insets.bottom,
            width: fullFrame.width - insets.left - insets.right,
            height: fullFrame.height - insets.top - insets.bottom)
        let result = PanelGeometry.frame(anchor: anchor, visibleFrame: screen.visibleFrame,
                                        safeAreaFrame: safeArea, preferredSize: preferredSize)
        return result.isEmpty ? nil : result
    }

    private static func fallbackAnchor(on screen: NSScreen, near pointer: CGPoint) -> CGRect {
        let x = min(max(pointer.x, screen.frame.minX), screen.frame.maxX - 1)
        return CGRect(x: x, y: screen.frame.maxY - 1, width: 1, height: 1)
    }

    private static func isUsable(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.width.isFinite && rect.height.isFinite &&
        rect.width > 0 && rect.height > 0 && rect.maxX.isFinite && rect.maxY.isFinite
    }

    private static func intersectionArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }
}
