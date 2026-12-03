import SwiftUI

/// The three whiskers and sample point from the application icon.
struct WhiskerMark: Shape {
    func path(in rect: CGRect) -> Path {
        let bounds = CGRect(x: 22, y: 27, width: 84, height: 69)
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        let transform = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -bounds.midX, y: -bounds.midY)
        return Self.outline.applying(transform)
    }

    private static let outline: Path = {
        var path = Path()

        path.move(to: .init(x: 24.1, y: 65.8))
        path.addCurve(to: .init(x: 25.2, y: 57.8), control1: .init(x: 21.7, y: 63.6), control2: .init(x: 22.3, y: 60.1))
        path.addCurve(to: .init(x: 59.2, y: 40.2), control1: .init(x: 36.0, y: 49.1), control2: .init(x: 47.9, y: 43.0))
        path.addLine(to: .init(x: 65.9, y: 31.6))
        path.addQuadCurve(to: .init(x: 69.6, y: 29.9), control: .init(x: 67.3, y: 29.9))
        path.addLine(to: .init(x: 88.4, y: 29.9))
        path.addQuadCurve(to: .init(x: 90.1, y: 31.3), control: .init(x: 90.1, y: 29.9))
        path.addQuadCurve(to: .init(x: 88.4, y: 32.9), control: .init(x: 90.1, y: 32.8))
        path.addLine(to: .init(x: 71.7, y: 34.2))
        path.addLine(to: .init(x: 64.6, y: 44.5))
        path.addQuadCurve(to: .init(x: 62.0, y: 46.4), control: .init(x: 63.7, y: 45.9))
        path.addCurve(to: .init(x: 31.1, y: 65.8), control1: .init(x: 47.7, y: 51.2), control2: .init(x: 38.7, y: 59.5))
        path.addQuadCurve(to: .init(x: 24.1, y: 65.8), control: .init(x: 27.4, y: 68.9))
        path.closeSubpath()

        path.addEllipse(in: CGRect(x: 94.6, y: 27.3, width: 7.8, height: 7.8))

        path.move(to: .init(x: 28.4, y: 80.4))
        path.addCurve(to: .init(x: 27.9, y: 72.6), control1: .init(x: 25.5, y: 79.4), control2: .init(x: 24.4, y: 75.5))
        path.addCurve(to: .init(x: 103.1, y: 54.4), control1: .init(x: 45.6, y: 58.9), control2: .init(x: 73.0, y: 53.1))
        path.addQuadCurve(to: .init(x: 103.4, y: 55.4), control: .init(x: 105.6, y: 54.6))
        path.addCurve(to: .init(x: 33.4, y: 79.6), control1: .init(x: 77.8, y: 58.9), control2: .init(x: 54.2, y: 64.0))
        path.addQuadCurve(to: .init(x: 28.4, y: 80.4), control: .init(x: 31.0, y: 81.6))
        path.closeSubpath()

        path.move(to: .init(x: 35.3, y: 94.8))
        path.addCurve(to: .init(x: 32.4, y: 88.2), control1: .init(x: 32.0, y: 94.9), control2: .init(x: 30.3, y: 91.0))
        path.addCurve(to: .init(x: 96.0, y: 82.8), control1: .init(x: 46.7, y: 73.3), control2: .init(x: 74.9, y: 73.4))
        path.addQuadCurve(to: .init(x: 95.7, y: 83.6), control: .init(x: 98.4, y: 83.9))
        path.addCurve(to: .init(x: 39.3, y: 93.3), control1: .init(x: 73.5, y: 79.2), control2: .init(x: 54.1, y: 79.2))
        path.addQuadCurve(to: .init(x: 35.3, y: 94.8), control: .init(x: 37.4, y: 95.0))
        path.closeSubpath()
        return path
    }()
}
