import SwiftUI

/// Static, decorative artwork. It does not describe a DNS forwarding path.
struct NetworkEmblem: View {
    let symbol: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: backgroundColors, startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().trim(from: 0.04, to: 0.39).stroke(.white.opacity(ringOpacity), lineWidth: 0.8)
                .frame(width: 34, height: 34).rotationEffect(.degrees(-32))
            Circle().trim(from: 0.54, to: 0.89).stroke(.white.opacity(ringOpacity), lineWidth: 0.8)
                .frame(width: 34, height: 34).rotationEffect(.degrees(-32))
            Circle().fill(.white).frame(width: 3, height: 3).offset(x: -13, y: -10)
            Circle().fill(.white).frame(width: 3, height: 3).offset(x: 13, y: 10)
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white).symbolRenderingMode(.hierarchical)
        }
        .frame(width: 46, height: 46)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(.white.opacity(contrast == .increased ? 0.6 : 0.2), lineWidth: 0.75))
        .accessibilityHidden(true)
    }
    private var ringOpacity: Double { contrast == .increased || reduceTransparency ? 0.75 : 0.38 }
    private var backgroundColors: [Color] {
        let blue = Color(red: 0.16, green: 0.34, blue: scheme == .dark ? 0.72 : 0.82)
        if reduceTransparency || contrast == .increased { return [blue, blue] }
        return [blue, Color(red: 0.12, green: scheme == .dark ? 0.49 : 0.60, blue: 0.68)]
    }
}

struct DomainGlyph: View {
    let domain: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tileColor)
            if identity == 0 {
                Text("G").font(.system(size: 21, weight: .bold, design: .rounded))
                    .foregroundStyle(contrast == .increased ? AnyShapeStyle(Color.primary) : AnyShapeStyle(AngularGradient(colors: [.blue, .green, .yellow, .red, .blue], center: .center)))
            } else if let symbol {
                Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(inkColor).symbolRenderingMode(.hierarchical)
            } else {
                Text(String(host.first ?? "?").uppercased()).font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(inkColor)
            }
        }
        .frame(width: 32, height: 32)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(outlineColor, lineWidth: contrast == .increased ? 1 : 0.5))
        .accessibilityHidden(true)
    }
    private var host: String {
        let host = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    private var identity: Int? {
        ["google.com", "youtube.com", "github.com", "chatgpt.com", "baidu.com", "bilibili.com", "sankuai.com"]
            .firstIndex { host == $0 || host.hasSuffix("." + $0) }
    }
    private var symbol: String? {
        guard let identity else { return nil }
        return ["", "play.rectangle.fill", "chevron.left.forwardslash.chevron.right", "sparkles", "pawprint.fill", "play.tv", "book.closed.fill"][identity]
    }
    private var rgb: (Double, Double, Double) {
        let palette = [(0.24, 0.42, 0.78), (0.77, 0.32, 0.30), (0.46, 0.39, 0.68), (0.21, 0.55, 0.48),
                       (0.33, 0.43, 0.77), (0.66, 0.35, 0.51), (0.58, 0.45, 0.23)]
        let stableIndex = host.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        return palette[identity ?? Int(stableIndex % UInt64(palette.count))]
    }
    private var inkColor: Color {
        if contrast == .increased { return .primary }
        let (r, g, b) = rgb
        return scheme == .dark ? Color(red: 0.35 + r * 0.65, green: 0.35 + g * 0.65, blue: 0.35 + b * 0.65) : Color(red: r, green: g, blue: b)
    }
    private var tileColor: Color {
        let (r, g, b) = rgb
        let base = scheme == .dark ? 0.10 : 0.93
        let scale = scheme == .dark ? (reduceTransparency ? 0.16 : 0.13) : 0.06
        return Color(red: base + r * scale, green: base + g * scale, blue: base + b * scale)
    }
    private var outlineColor: Color {
        Color(white: contrast == .increased ? (scheme == .dark ? 0.60 : 0.48) : (scheme == .dark ? 0.28 : 0.87))
    }
}
