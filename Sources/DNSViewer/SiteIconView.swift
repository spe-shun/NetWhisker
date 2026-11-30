import AppKit
import SwiftUI
import DNSViewerCore

/// Website artwork is separate from manual DNS/IP queries. A draft never triggers a request.
struct SiteIconView: View {
    let domain: String?
    @State private var image: NSImage?
    @State private var loadedDomain: String?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9).fill(Color(nsColor: .controlBackgroundColor))
            if let image, loadedDomain == domain {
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
        .task(id: domain) {
            image = nil
            loadedDomain = nil
            guard let domain else { return }
            let data = try? await SiteIconLoader.shared.icon(for: domain)
            guard !Task.isCancelled else { return }
            loadedDomain = domain
            image = data.flatMap(NSImage.init(data:))
        }
    }
}
