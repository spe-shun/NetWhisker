import Foundation
import CoreGraphics
import Testing
@testable import NetWhiskerCore

struct PanelGeometryTests {
    private func expectContained(_ frame: CGRect, in available: CGRect,
                                 sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(frame.origin.x.isFinite && frame.origin.y.isFinite,
                "面板位置必须是有限坐标", sourceLocation: sourceLocation)
        #expect(frame.size.width.isFinite && frame.size.height.isFinite,
                "面板尺寸必须是有限数值", sourceLocation: sourceLocation)
        #expect(frame.width > 0 && frame.height > 0, sourceLocation: sourceLocation)
        #expect(frame.minX >= available.minX && frame.maxX <= available.maxX,
                "面板左右边缘必须位于当前屏幕的可用区域内", sourceLocation: sourceLocation)
        #expect(frame.minY >= available.minY && frame.maxY <= available.maxY,
                "面板上下边缘必须位于当前屏幕的可用区域内", sourceLocation: sourceLocation)
    }

    @Test func menuBarAnchorOutsideVisibleFrameStillPlacesBelowMenu() {
        // The actual status button occupies the menu-bar band above visibleFrame.
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 806)
        let anchor = CGRect(x: 1000, y: 877, width: 24, height: 23)
        let result = PanelGeometry.frame(anchor: anchor, visibleFrame: visible)
        expectContained(result, in: visible.insetBy(dx: 8, dy: 8))
        #expect(result.size == CGSize(width: 480, height: 560))
        #expect(result.midX == anchor.midX)
        #expect(result.maxY <= anchor.minY - 6)
    }

    @Test(arguments: [CGFloat(0), 8, 1408, 1416])
    func clampsAtBothHorizontalEdges(anchorX: CGFloat) {
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 806)
        let result = PanelGeometry.frame(anchor: CGRect(x: anchorX, y: 877, width: 24, height: 23),
                                         visibleFrame: visible)
        expectContained(result, in: visible.insetBy(dx: 8, dy: 8))
        #expect(result.size == CGSize(width: 480, height: 560))
    }

    @Test func negativeOriginSecondaryDisplayUsesItsOwnBounds() {
        let visible = CGRect(x: -1920, y: -240, width: 1920, height: 994)
        let anchor = CGRect(x: -36, y: 756, width: 24, height: 24)
        let result = PanelGeometry.frame(anchor: anchor, visibleFrame: visible)
        expectContained(result, in: visible.insetBy(dx: 8, dy: 8))
        #expect(result.maxX < 0)
        #expect(result.maxY == visible.maxY - 8)
    }

    @Test func verticallyArrangedDisplayDoesNotAssumeZeroScreenOrigin() {
        let visible = CGRect(x: 0, y: 1042, width: 1920, height: 994)
        let anchor = CGRect(x: 1700, y: 2038, width: 24, height: 24)
        let result = PanelGeometry.frame(anchor: anchor, visibleFrame: visible)
        expectContained(result, in: visible.insetBy(dx: 8, dy: 8))
        #expect(result.minY > 982)
    }

    @Test func safeAreaIntersectsVisibleFrameWithoutDoubleSubtracting() {
        let visible = CGRect(x: 0, y: 70, width: 1512, height: 890)
        let safe = CGRect(x: 0, y: 0, width: 1512, height: 900)
        let result = PanelGeometry.frame(anchor: CGRect(x: 1400, y: 960, width: 24, height: 22),
                                         visibleFrame: visible, safeAreaFrame: safe)
        expectContained(result, in: visible.intersection(safe).insetBy(dx: 8, dy: 8))
        #expect(result.maxY == 892)
        let alreadySafe = CGRect(x: 0, y: 70, width: 1512, height: 830)
        let second = PanelGeometry.frame(anchor: CGRect(x: 1400, y: 960, width: 24, height: 22),
                                         visibleFrame: alreadySafe, safeAreaFrame: safe)
        #expect(second == result)
    }

    @Test func shrinksOversizedPanelToSmallScreen() {
        let visible = CGRect(x: 300, y: 200, width: 420, height: 400)
        let result = PanelGeometry.frame(anchor: CGRect(x: 650, y: 601, width: 24, height: 24),
                                         visibleFrame: visible, preferredSize: CGSize(width: 480, height: 560))
        expectContained(result, in: visible.insetBy(dx: 8, dy: 8))
        #expect(result.width < 480)
        #expect(result.height < 560)
    }

    @Test(arguments: [CGRect(x: -10000, y: -10000, width: 24, height: 24),
                      CGRect(x: 100000, y: 100000, width: 24, height: 24),
                      CGRect(x: CGFloat.infinity, y: CGFloat.infinity, width: 24, height: 24)])
    func hiddenOrInvalidStatusAnchorCannotPushPanelOffscreen(anchor: CGRect) {
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 806)
        let result = PanelGeometry.frame(anchor: anchor, visibleFrame: visible)
        expectContained(result, in: visible.insetBy(dx: 8, dy: 8))
    }
}
