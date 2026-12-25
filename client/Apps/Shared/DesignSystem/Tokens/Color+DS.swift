import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Frozen semantic palette (DesignSystem token). Do not add raw hex colors outside this
/// file — see DESIGN.md.
///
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
    // On-color pairs guarantee >= 4.5:1 against their filled background in BOTH modes:
    // dark blue accent in light mode takes white text; light blue accent in dark mode
    // takes dark text (never white-on-light-blue).
    static let onAccent = PiColorPair(light: 0xFFFFFF, dark: 0x0B1F33)
    static let success = PiColorPair(light: 0x15722F, dark: 0x4CD964)
    static let onSuccess = PiColorPair(light: 0xFFFFFF, dark: 0x063016)
    static let warning = PiColorPair(light: 0x9A4A00, dark: 0xFFB340)
    static let onWarning = PiColorPair(light: 0xFFFFFF, dark: 0x332000)
    static let danger = PiColorPair(light: 0xB3261E, dark: 0xFF6961)
    static let onDanger = PiColorPair(light: 0xFFFFFF, dark: 0x3A0B08)
    static let info = PiColorPair(light: 0x0B57D0, dark: 0x64B5F6)

    static let contrastTokens: [(name: String, pair: PiColorPair)] = [
        ("secondary", secondaryText),
        ("success", success),
        ("warning", warning),
        ("danger", danger),
        ("info", info),
    ]

    /// Filled-button background/foreground pairs; both modes must clear WCAG AA 4.5:1.
    static let buttonPairs: [(name: String, background: PiColorPair, foreground: PiColorPair)] = [
        ("accent", accent, onAccent),
        ("success", success, onSuccess),
        ("warning", warning, onWarning),
        ("danger", danger, onDanger),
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
    /// Foreground on a filled semantic surface; contrast-audited in both modes.
    static var piOnAccent: Color { PiPalette.onAccent.color }
    static var piOnSuccess: Color { PiPalette.onSuccess.color }
    static var piOnWarning: Color { PiPalette.onWarning.color }
    static var piOnDanger: Color { PiPalette.onDanger.color }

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

    static func backgroundHex(dark: Bool, surface: Bool) -> UInt32 {
        if dark { return surface ? 0x2C2C2E : 0x1C1C1E }
        return surface ? 0xF2F2F7 : 0xFFFFFF
    }

    static func minimumRatio(for pair: PiColorPair, dark: Bool) -> Double {
        let fg = pair.hex(dark: dark)
        let background = ratio(fg, backgroundHex(dark: dark, surface: false))
        let surface = ratio(fg, backgroundHex(dark: dark, surface: true))
        return min(background, surface)
    }

    static func buttonRatio(background: PiColorPair, foreground: PiColorPair, dark: Bool) -> Double {
        ratio(foreground.hex(dark: dark), background.hex(dark: dark))
    }
}
