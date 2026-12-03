import AppKit
import SwiftUI
import NetWhiskerCore

/// Displays saved artwork only. Network acquisition belongs to the model's add/refresh actions.
struct SiteIconView: View {
    let domain: String?
    let png: Data?
    @State private var image: NSImage?
    @State private var loadedPNG: Data?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9).fill(Color(nsColor: .controlBackgroundColor))
            if let image, loadedPNG == png {
                Image(nsImage: image).resizable().interpolation(.high)
                    .scaledToFit().frame(width: 22, height: 22)
            } else {
                Image(systemName: "globe").font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 32, height: 32)
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
        .accessibilityHidden(true)
        .onChange(of: png, initial: true) { _, data in
            loadedPNG = data
            image = data.flatMap(NSImage.init(data:))
        }
    }
}
