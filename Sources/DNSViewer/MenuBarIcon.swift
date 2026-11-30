import AppKit

/// DNS Viewer's own D-and-node mark, drawn once as a resolution-independent
/// 18-point template. AppKit supplies the menu bar's light/dark/selected tint.
@MainActor
enum MenuBarIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let outline = NSBezierPath()
            outline.lineWidth = 1.7
            outline.lineCapStyle = .round
            outline.lineJoinStyle = .round
            outline.move(to: NSPoint(x: 3.25, y: 2.75))
            outline.line(to: NSPoint(x: 7.25, y: 2.75))
            outline.curve(to: NSPoint(x: 14.75, y: 9),
                          controlPoint1: NSPoint(x: 11.65, y: 2.75),
                          controlPoint2: NSPoint(x: 14.75, y: 5.15))
            outline.curve(to: NSPoint(x: 7.25, y: 15.25),
                          controlPoint1: NSPoint(x: 14.75, y: 12.85),
                          controlPoint2: NSPoint(x: 11.65, y: 15.25))
            outline.line(to: NSPoint(x: 3.25, y: 15.25))
            outline.close()
            outline.stroke()

            let query = NSBezierPath()
            query.lineWidth = 1.7
            query.lineCapStyle = .round
            query.move(to: NSPoint(x: 3.5, y: 9))
            query.line(to: NSPoint(x: 7.2, y: 9))
            query.stroke()
            NSBezierPath(ovalIn: NSRect(x: 6.8, y: 7.3, width: 3.4, height: 3.4)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "DNS Viewer"
        return image
    }()
}
