import Foundation
import CoreGraphics

/// Computes screen-space panel bounds in AppKit points (origin at the lower left).
/// The supplied visible frame already excludes menu bar and Dock space.
public enum PanelGeometry {
    public static func frame(anchor: CGRect, visibleFrame: CGRect, safeAreaFrame: CGRect? = nil,
                             preferredSize: CGSize = CGSize(width: 480, height: 560),
                             margin: CGFloat = 8, anchorGap: CGFloat = 6) -> CGRect {
        guard isValid(visibleFrame) else { return .zero }
        var visible = visibleFrame
        if let safeAreaFrame, isValid(safeAreaFrame) {
            visible = visible.intersection(safeAreaFrame)
            guard isValid(visible) else { return .zero }
        }
        let requestedMargin = margin.isFinite ? max(0, margin) : 0
        let insetX = min(requestedMargin, max(0, (visible.width - 1) / 2))
        let insetY = min(requestedMargin, max(0, (visible.height - 1) / 2))
        let available = visible.insetBy(dx: insetX, dy: insetY)
        let width = min(available.width, preferredSize.width.isFinite ? max(1, preferredSize.width) : 480)
        let height = min(available.height, preferredSize.height.isFinite ? max(1, preferredSize.height) : 560)
        let gap = anchorGap.isFinite ? max(0, anchorGap) : 0
        let centerX = isValid(anchor) ? anchor.midX : available.midX
        let top = isValid(anchor) ? min(anchor.minY - gap, available.maxY) : available.maxY
        let x = min(max(centerX - width / 2, available.minX), available.maxX - width)
        let y = min(max(top - height, available.minY), available.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func isValid(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.width.isFinite && rect.height.isFinite &&
        rect.width > 0 && rect.height > 0 && rect.maxX.isFinite && rect.maxY.isFinite
    }
}
