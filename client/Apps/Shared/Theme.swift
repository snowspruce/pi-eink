import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// Tokens (colors / typography / spacing / motion) live in DesignSystem/Tokens.
// Generic styles & components live in DesignSystem/Styles and DesignSystem/Components.
// This file only keeps platform helpers and transient infrastructure (haptics, URL
// opening, URL probes, sheet sizing). Haptics live in DesignSystem/PlatformHaptics.swift.
// See DESIGN.md and AGENTS.md before adding styles.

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
