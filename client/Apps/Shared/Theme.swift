import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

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

private struct PiReduceMotionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Effective Reduce Motion flag: system setting plus the DEBUG `PI_E2E_REDUCE_MOTION`
    /// override injected by `ReduceMotionBridge` in `PiApp.swift`.
    var piReduceMotion: Bool {
        get { self[PiReduceMotionKey.self] }
        set { self[PiReduceMotionKey.self] = newValue }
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

// MARK: - Semantic colors

/// Light/dark hex pair used for contrast-audited semantic colors. The probe in
/// `PiApp.swift` resolves these against the real system backgrounds so the XCUITest
/// gate can assert WCAG AA (>= 4.5:1) without inspecting pixels.
struct PiColorPair {
    let light: UInt32
    let dark: UInt32

    func hex(dark isDark: Bool) -> UInt32 { isDark ? dark : light }

    var color: Color {
        #if os(iOS)
        return Color(uiColor: UIColor { traits in
            UIColor(piHex: self.hex(dark: traits.userInterfaceStyle == .dark))
        })
        #else
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(piHex: self.hex(dark: isDark))
        })
        #endif
    }
}

enum PiPalette {
    // Web phone palette (viewer/server.py PHONE_CSS / PHONE_DARK_CSS): light body
    // #fff with #f2f2f7 surfaces; dark body deep charcoal #1c1c1e (never pure black).
    static let background = PiColorPair(light: 0xFFFFFF, dark: 0x1C1C1E)
    static let surface = PiColorPair(light: 0xF7F7FA, dark: 0x2C2C2E)
    static let elevated = PiColorPair(light: 0xF2F2F7, dark: 0x242426)
    static let codeBackground = PiColorPair(light: 0xF2F2F7, dark: 0x242426)
    static let inlineCodeBackground = PiColorPair(light: 0xECECF0, dark: 0x2C2C2E)
    static let separator = PiColorPair(light: 0xD1D1D6, dark: 0x38383A)
    static let primaryText = PiColorPair(light: 0x1C1C1E, dark: 0xECECF0)
    static let secondaryText = PiColorPair(light: 0x6C6C70, dark: 0x98989D)
    static let accent = PiColorPair(light: 0x0066CC, dark: 0x4DA3FF)
    static let success = PiColorPair(light: 0x15722F, dark: 0x4CD964)
    static let warning = PiColorPair(light: 0x9A4A00, dark: 0xFFB340)
    static let danger = PiColorPair(light: 0xB3261E, dark: 0xFF6961)
    static let info = PiColorPair(light: 0x0B57D0, dark: 0x64B5F6)

    static let contrastTokens: [(name: String, pair: PiColorPair)] = [
        ("secondary", secondaryText),
        ("success", success),
        ("warning", warning),
        ("danger", danger),
        ("info", info),
    ]
}

extension Color {
    static var piTextPrimary: Color { PiPalette.primaryText.color }
    /// Secondary information text that keeps WCAG AA contrast (unlike `.secondary`,
    /// which drops to ~3:1 on grouped backgrounds in light mode).
    static var piTextSecondary: Color { PiPalette.secondaryText.color }
    static var piSuccess: Color { PiPalette.success.color }
    static var piWarning: Color { PiPalette.warning.color }
    static var piDanger: Color { PiPalette.danger.color }
    static var piInfo: Color { PiPalette.info.color }
    static var piAccent: Color { PiPalette.accent.color }

    /// Screen background behind lists and the transcript (web phone: #fff / #1c1c1e).
    static var piBackground: Color { PiPalette.background.color }

    /// Card / bubble / input surface (web phone: #f7f7fa / #2c2c2e).
    static var piSurface: Color { PiPalette.surface.color }

    /// More recessed surface for notes, cards and quote/table headers (#f2f2f7 / #242426).
    static var piElevated: Color { PiPalette.elevated.color }

    /// Code block / monospaced output background (#f2f2f7 / #242426).
    static var piCodeBackground: Color { PiPalette.codeBackground.color }

    /// Inline code wash (#ececf0 / #2c2c2e).
    static var piInlineCodeBackground: Color { PiPalette.inlineCodeBackground.color }

    /// Hairline separator (#d1d1d6 / #38383a).
    static var piSeparator: Color { PiPalette.separator.color }
}

#if os(iOS)
private extension UIColor {
    convenience init(piHex hex: UInt32) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        self.init(red: r, green: g, blue: b, alpha: 1)
    }
}
#else
private extension NSColor {
    convenience init(piHex hex: UInt32) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        self.init(srgbRed: r, green: g, blue: b, alpha: 1)
    }
}
#endif

/// WCAG 2.x relative luminance / contrast helpers for the accessibility gate.
enum PiContrast {
    static func luminance(hex: UInt32) -> Double {
        func channel(_ value: UInt32) -> Double {
            let c = Double(value & 0xFF) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let r = channel(hex >> 16)
        let g = channel(hex >> 8)
        let b = channel(hex)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(hex: a)
        let lb = luminance(hex: b)
        let hi = max(la, lb)
        let lo = min(la, lb)
        return (hi + 0.05) / (lo + 0.05)
    }

    #if os(iOS)
    private static func resolvedHex(_ color: UIColor, dark: Bool) -> UInt32 {
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let resolved = color.resolvedColor(with: traits)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ value: CGFloat) -> UInt32 {
            UInt32(max(0, min(255, (value * 255).rounded())))
        }
        return (byte(r) << 16) | (byte(g) << 8) | byte(b)
    }

    static func backgroundHex(dark: Bool, surface: Bool) -> UInt32 {
        if dark { return surface ? 0x2C2C2E : 0x1C1C1E }
        return surface ? 0xF2F2F7 : 0xFFFFFF
    }
    #else
    static func backgroundHex(dark: Bool, surface: Bool) -> UInt32 {
        if dark { return surface ? 0x2C2C2E : 0x1C1C1E }
        return surface ? 0xF2F2F7 : 0xFFFFFF
    }
    #endif

    static func minimumRatio(for pair: PiColorPair, dark: Bool) -> Double {
        let fg = pair.hex(dark: dark)
        let background = ratio(fg, backgroundHex(dark: dark, surface: false))
        let surface = ratio(fg, backgroundHex(dark: dark, surface: true))
        return min(background, surface)
    }
}

/// Responsive layout metrics: reading-column cap for iPad/landscape/split view and a
/// shorter composer editor in compact-height (landscape phone) layouts.
enum PiLayout {
    static let regularMaxContentWidth: CGFloat = 820
    static let compactLandscapeMaxContentWidth: CGFloat = 640
    static let compactBreakpoint: CGFloat = 520
    static let regularEditorMaxHeight: CGFloat = 120
    static let compactEditorMaxHeight: CGFloat = 72

    static func contentMaxWidth(
        width: CGFloat,
        height: CGFloat,
        horizontalSizeClass: UserInterfaceSizeClass?,
        verticalSizeClass: UserInterfaceSizeClass?
    ) -> CGFloat {
        guard width > 0 else { return .infinity }
        if horizontalSizeClass == .regular {
            return min(width, regularMaxContentWidth)
        }
        if verticalSizeClass == .compact || width > compactBreakpoint {
            return min(width, compactLandscapeMaxContentWidth)
        }
        return width
    }

    static func bottomPanelMaxWidth(
        horizontalSizeClass: UserInterfaceSizeClass?,
        verticalSizeClass: UserInterfaceSizeClass?
    ) -> CGFloat? {
        if verticalSizeClass == .compact { return compactLandscapeMaxContentWidth }
        if horizontalSizeClass == .regular { return regularMaxContentWidth }
        return nil
    }

    static func editorMaxHeight(verticalSizeClass: UserInterfaceSizeClass?) -> CGFloat {
        verticalSizeClass == .compact ? compactEditorMaxHeight : regularEditorMaxHeight
    }
}

/// Haptic feedback with a deterministic DEBUG probe sink so XCUITests can prove the
/// intent fired on simulator (where the taptic engine is a no-op).
enum PlatformHaptics {
    enum Impact {
        case selection
        case light
        case medium
        case heavy
        case success
        case warning
        case error
    }

    @MainActor
    static func play(_ impact: Impact, tag: String) {
        #if DEBUG
        HapticProbe.shared.record(tag)
        #endif
        #if os(iOS)
        switch impact {
        case .selection:
            UISelectionFeedbackGenerator().selectionChanged()
        case .light:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .medium:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .heavy:
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        case .success:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
        #else
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        #endif
    }
}

#if DEBUG
/// Test-only probe (`PI_E2E_A11Y_PROBE=1` / `PI_E2E_HAPTIC_PROBE=1`) recording the
/// last haptic tag so XCUITests can assert feedback intent.
@MainActor
final class HapticProbe: ObservableObject {
    static let enabled: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["PI_E2E_A11Y_PROBE"] == "1" || env["PI_E2E_HAPTIC_PROBE"] == "1"
    }()

    static let shared = HapticProbe()

    @Published var lastTag: String = "none"
    @Published var count: Int = 0

    func record(_ tag: String) {
        lastTag = tag
        count += 1
    }
}
#endif


// MARK: - Reusable small views

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.14))
            .clipShape(Capsule())
    }
}

struct LiveBadge: View {
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Color.green)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color.green)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.green.opacity(0.14))
        .clipShape(Capsule())
    }
}

struct LoadingStateView: View {
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.regular)
                .tint(.accentColor)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Color.piTextSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("state.loading")
    }
}

struct ErrorStateView: View {
    let message: String
    let retryTitle: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title2)
                .foregroundStyle(Color.piWarning)
                .accessibilityHidden(true)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Color.piTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                PlatformHaptics.play(.light, tag: "retry")
                onRetry()
            } label: {
                Label(retryTitle, systemImage: "arrow.clockwise")
                    .frame(minHeight: 44)
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(retryTitle)
            .accessibilityIdentifier("state.retry")
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("state.error")
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundStyle(Color.piTextSecondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            if !message.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Color.piTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message.isEmpty ? title : "\(title). \(message)")
        .accessibilityIdentifier("state.empty")
    }
}

// MARK: - Platform helpers

enum PlatformPasteboard {
    static func copy(_ string: String) {
        #if os(iOS)
        UIPasteboard.general.string = string
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        #endif
    }
}

/// Opens external links in the platform browser (Safari / default browser) instead of
/// an in-app web view. Only browser-like schemes are accepted.
enum PlatformURL {
    static let allowedSchemes: Set<String> = ["http", "https", "mailto", "tel"]

    static func isExternal(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return allowedSchemes.contains(scheme)
    }

    @discardableResult
    static func openExternal(_ url: URL) -> Bool {
        guard isExternal(url) else { return false }
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
        return true
    }
}

#if DEBUG
/// Test-only sink (`PI_E2E_URL_PROBE=1`) so XCUITests can assert that a link was routed
/// to the system browser opener without leaving the app.
@MainActor
final class ExternalLinkProbe: ObservableObject {
    static let enabled: Bool = {
        (ProcessInfo.processInfo.environment["PI_E2E_URL_PROBE"] ?? "") == "1"
    }()

    static let shared = ExternalLinkProbe()

    @Published var lastURL: String = ""

    func record(_ url: URL) {
        lastURL = url.absoluteString
    }
}
#endif

/// Runs a state change with animation unless Reduce Motion is enabled.
func piWithAnimation(_ reduceMotion: Bool, _ animation: Animation = .easeInOut(duration: 0.15), _ body: () -> Void) {
    if reduceMotion {
        body()
    } else {
        withAnimation(animation, body)
    }
}

extension View {
    /// Gives sheets a sensible minimum size on macOS without constraining iOS.
    @ViewBuilder
    func sheetSizing(minWidth: CGFloat = 420, minHeight: CGFloat = 480) -> some View {
        #if os(macOS)
        self.frame(minWidth: minWidth, minHeight: minHeight)
        #else
        self
        #endif
    }
}
