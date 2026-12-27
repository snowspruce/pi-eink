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
    // Three-level surface system (semantic roles parity with Web phone): page background
    // -> card surface -> inset (code/input/options/table header). Code and inline-code
    // share the inset level so a card never stacks more than two shades. Dark surfaces
    // are neutral charcoal #161616/#242424/#1E1E1E (never pure black, no blue-tinted
    // Apple grays). Secondary text stays >= 4.5:1 on all three surfaces.
    // DESIGN.md token table and G8 assert these exact values — keep all three in sync.
    static let background = PiColorPair(light: 0xFFFFFF, dark: 0x161616)
    static let surface = PiColorPair(light: 0xF2F2F7, dark: 0x242424)
    static let elevated = PiColorPair(light: 0xECECF0, dark: 0x1E1E1E)
    static let codeBackground = PiColorPair(light: 0xECECF0, dark: 0x1E1E1E)
    static let inlineCodeBackground = PiColorPair(light: 0xECECF0, dark: 0x1E1E1E)
    // Table horizontal rules need stronger separation than quiet blockquote/compaction
    // hairlines (~2.8–4.1:1 against page/card/inset); documented in DESIGN.md.
    static let tableSeparator = PiColorPair(light: 0x8E8E93, dark: 0x7A7A7A)
    static let separator = PiColorPair(light: 0xD1D1D6, dark: 0x3A3A3A)
    static let primaryText = PiColorPair(light: 0x1C1C1E, dark: 0xECECEC)
    static let secondaryText = PiColorPair(light: 0x636366, dark: 0x9C9C9C)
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
        ("primary", primaryText),
        ("secondary", secondaryText),
        ("accent", accent),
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

    /// Screen background behind lists and the transcript (#fff / neutral charcoal #161616).
    static var piBackground: Color { PiPalette.background.color }

    /// Outer content card surface — all cards, notes, inputs (#f2f2f7 / #242424).
    static var piSurface: Color { PiPalette.surface.color }

    /// Single inset level inside a card: code/command blocks, input fields, option
    /// rows, table header (#ececf0 / #1e1e1e).
    static var piElevated: Color { PiPalette.elevated.color }

    /// Code block / monospaced output background (alias of the inset surface).
    static var piCodeBackground: Color { PiPalette.codeBackground.color }

    /// Inline code wash (alias of the inset surface).
    static var piInlineCodeBackground: Color { PiPalette.inlineCodeBackground.color }

    /// Hairline separator for quiet rules (#d1d1d6 / #3a3a3a).
    static var piSeparator: Color { PiPalette.separator.color }

    /// Stronger horizontal rule for Markdown tables (#8e8e93 / #7a7a7a).
    static var piTableSeparator: Color { PiPalette.tableSeparator.color }

    /// Functional fade endpoint: same hue as page background with zero alpha, so
    /// background-to-transparent gradients never blend through black/gray.
    static var piBackgroundTransparent: Color { PiPalette.background.color.opacity(0) }
    /// Semi-transparent user-input minimap ticks (inactive/active). Decorative
    /// markers intentionally use alpha; text contrast rules do not apply to them.
    static var piRailMarker: Color { PiPalette.secondaryText.color.opacity(0.45) }
    static var piRailMarkerActive: Color { PiPalette.accent.color.opacity(0.9) }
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

    /// Derived from `PiPalette` so probes can never drift from the rendered tokens.
    static func backgroundHex(dark: Bool, surface: Bool) -> UInt32 {
        (surface ? PiPalette.surface : PiPalette.background).hex(dark: dark)
    }

    static func elevatedHex(dark: Bool) -> UInt32 {
        PiPalette.elevated.hex(dark: dark)
    }

    static func minimumRatio(for pair: PiColorPair, dark: Bool) -> Double {
        let fg = pair.hex(dark: dark)
        let background = ratio(fg, backgroundHex(dark: dark, surface: false))
        let surface = ratio(fg, backgroundHex(dark: dark, surface: true))
        let inset = ratio(fg, elevatedHex(dark: dark))
        return min(background, surface, inset)
    }

    static func buttonRatio(background: PiColorPair, foreground: PiColorPair, dark: Bool) -> Double {
        ratio(foreground.hex(dark: dark), background.hex(dark: dark))
    }
}
