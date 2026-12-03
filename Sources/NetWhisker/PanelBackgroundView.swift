import AppKit

/// Masks the native material as well as the layer-backed content it contains.
@MainActor final class PanelBackgroundView: NSVisualEffectView {
    static let cornerRadius: CGFloat = 16

    private static let roundedMask: NSImage = {
        let radius = cornerRadius
        let image = NSImage(size: NSSize(width: radius * 2 + 1, height: radius * 2 + 1), flipped: false) { bounds in
            NSColor.white.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureMaterial()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureMaterial()
    }

    func configureHosting(_ hosting: NSView) {
        hosting.wantsLayer = true
        hosting.clipsToBounds = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layer?.cornerRadius = Self.cornerRadius
        hosting.layer?.masksToBounds = true
    }

    private func configureMaterial() {
        material = .popover
        blendingMode = .behindWindow
        state = .active
        // AppKit's material mask is separate from the layer/subview clipping.
        // As the window's contentView, this mask also defines its native shadow.
        maskImage = Self.roundedMask
        wantsLayer = true
        clipsToBounds = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.cornerRadius = Self.cornerRadius
        layer?.masksToBounds = true
    }
}
