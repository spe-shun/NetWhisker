import SwiftUI

enum WhiskerPalette {
    static let ink = Color(red: 0.075, green: 0.239, blue: 0.231)
    static let mint = Color(red: 0.663, green: 0.957, blue: 0.784)
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.663, green: 0.957, blue: 0.784, alpha: 1)
            : NSColor(srgbRed: 0.075, green: 0.360, blue: 0.300, alpha: 1)
    })
}

struct WhiskerBadge: View {
    var size: CGFloat = 32

    var body: some View {
        WhiskerMark()
            .fill(WhiskerPalette.mint)
            .padding(size * 0.17)
            .frame(width: size, height: size)
            .background(WhiskerPalette.ink, in: RoundedRectangle(cornerRadius: size * 0.29))
            .accessibilityHidden(true)
    }
}

struct NetworkEmblem: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(WhiskerPalette.accent)
            .frame(width: 44, height: 44)
            .background(WhiskerPalette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
            .accessibilityHidden(true)
    }
}

struct MonitorSurface: View {
    var accent: Color = .clear

    var body: some View {
        RoundedRectangle(cornerRadius: 16)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .fill(LinearGradient(colors: [accent.opacity(0.10), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.08), lineWidth: 1) }
    }
}

struct QuerySettingPicker: View {
    let title: String
    let id: String
    let options: [Int]
    @Binding var selection: Int
    let format: (Int) -> String

    var body: some View {
        HStack {
            Text(title).font(.callout)
            Spacer()
            Picker(title, selection: $selection) {
                ForEach(options, id: \.self) { Text(format($0)).tag($0) }
            }
            .labelsHidden().frame(width: 96)
            .accessibilityIdentifier(id)
        }
    }
}
