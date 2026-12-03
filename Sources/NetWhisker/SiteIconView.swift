import AppKit
import SwiftUI

/// Renders only the artwork supplied by the model.
struct SiteIconView: View {
    let domain: String?
    let png: Data?
    @State private var image: NSImage?
    @State private var loadedPNG: Data?

    var body: some View {
        ZStack {
            if let image, loadedPNG == png {
                Image(nsImage: image).resizable().interpolation(.high)
                    .scaledToFit().frame(width: 21, height: 21)
            } else {
                Image(systemName: domain == nil ? "plus" : "globe")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(WhiskerPalette.accent)
            }
        }
        .frame(width: 28, height: 28)
        .background(WhiskerPalette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityHidden(true)
        .onChange(of: png, initial: true) { _, data in
            loadedPNG = data
            image = data.flatMap(NSImage.init(data:))
        }
    }
}
