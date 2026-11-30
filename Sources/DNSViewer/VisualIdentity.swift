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
