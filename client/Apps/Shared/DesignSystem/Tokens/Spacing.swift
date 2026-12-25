import SwiftUI

/// Spacing / radius / hit-target tokens. Prefer these in new components; existing
/// feature files may still use the equivalent numeric literals until migrated.
enum DSSpacing {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let cardInset: CGFloat = 10
    static let lg: CGFloat = 12
    static let gutter: CGFloat = 16
    static let xl: CGFloat = 18
    static let xxl: CGFloat = 24
}

enum DSRadius {
    static let hairline: CGFloat = 1.5
    static let sm: CGFloat = 8
    static let field: CGFloat = 10
    static let code: CGFloat = 10
    static let cardCompact: CGFloat = 12
    static let card: CGFloat = 14
    static let sheet: CGFloat = 16
    static let pill: CGFloat = 24
}

enum DSHitTarget {
    static let minimum: CGFloat = 44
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
