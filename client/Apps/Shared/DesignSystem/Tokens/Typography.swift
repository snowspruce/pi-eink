import SwiftUI

// MARK: - App font scale

private struct AppScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var appScale: CGFloat {
        get { self[AppScaleKey.self] }
        set { self[AppScaleKey.self] = newValue }
    }
}

/// Dynamic Type boundary rules shared by every scaled font in the app.
/// `RootView` folds the system Dynamic Type category into `appScale` (capped at
/// `maxScale`) and also bounds the environment category at `.accessibility3`.
enum PiFontMetrics {
    static let minSize: CGFloat = 11
    static let maxBodySize: CGFloat = 34
    static let maxCodeSize: CGFloat = 20
    static let minScale: CGFloat = 0.85
    static let maxScale: CGFloat = 1.8

    static func dynamicFactor(for size: DynamicTypeSize) -> CGFloat {
        switch size {
        case .xSmall: return 0.85
        case .small: return 0.90
        case .medium: return 0.95
        case .large: return 1.0
        case .xLarge: return 1.08
        case .xxLarge: return 1.16
        case .xxxLarge: return 1.24
        case .accessibility1: return 1.35
        case .accessibility2: return 1.50
        case .accessibility3: return 1.65
        case .accessibility4: return 1.80
        case .accessibility5: return 1.95
        @unknown default: return 1.0
        }
    }

    static func effectiveScale(appScale: CGFloat, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let raw = appScale * dynamicFactor(for: dynamicTypeSize)
        return min(max(raw, minScale), maxScale)
    }

    static func fontSize(base: CGFloat, scale: CGFloat, design: Font.Design = .default) -> CGFloat {
        let upper = design == .monospaced ? maxCodeSize : maxBodySize
        return min(max(base * scale, minSize), upper)
    }
}

/// Font helper for text that should scale with the in-app size slider in addition to
/// the system Dynamic Type setting. The final size is clamped so small captions stay
/// readable (>= 11pt), code stays compact (<= 20pt) and body text never blows up past
/// the Dynamic Type boundary (<= 34pt).
func piFont(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default, scale: CGFloat) -> Font {
    .system(size: PiFontMetrics.fontSize(base: size, scale: scale, design: design), weight: weight, design: design)
}
