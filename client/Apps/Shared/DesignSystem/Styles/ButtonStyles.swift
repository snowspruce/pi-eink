import SwiftUI

/// Borderless text action button used in the compact bottom bar. Deliberately neutral
/// (no tinted pill backgrounds) so session controls read as quiet secondary actions and
/// the unified composer stays the single visual focus; 44pt hit target is preserved.
struct DSTextActionButtonStyle: ButtonStyle {
    let scale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(piFont(13, weight: .regular, scale: scale))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(configuration.isPressed ? Color.piAccent : Color.piTextSecondary)
            .padding(.horizontal, DSSpacing.sm)
            .frame(minWidth: DSHitTarget.minimum, minHeight: DSHitTarget.minimum)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}


/// Standard button sizes for cards / forms. Visual heights stay compact (28–40pt) while
/// transparent vertical padding keeps the tappable area at the 44pt HIG minimum.
enum DSButtonSize {
    case inline
    case compact
    case regular

    var visualHeight: CGFloat {
        switch self {
        case .inline: return 28
        case .compact: return 32
        case .regular: return 40
        }
    }

    var hitPadding: CGFloat {
        switch self {
        case .inline: return DSSpacing.md
        case .compact: return DSSpacing.sm
        case .regular: return DSSpacing.xxs
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .inline: return DSSpacing.md
        case .compact: return DSSpacing.lg
        case .regular: return DSSpacing.gutter
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .inline: return 12.5
        case .compact: return 13
        case .regular: return 15
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .inline, .compact: return DSRadius.sm
        case .regular: return DSRadius.field
        }
    }
}

/// Filled semantic button (primary/destructive/success). `onTint` is mandatory so text
/// contrast never depends on inherited `.foregroundStyle` (use `Color.piOnAccent` etc).
struct DSFilledButtonStyle: ButtonStyle {
    let tint: Color
    let onTint: Color
    let scale: CGFloat
    var size: DSButtonSize = .compact
    var fillsWidth: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(piFont(size.fontSize, weight: .semibold, scale: scale))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .foregroundStyle(onTint)
            .padding(.horizontal, size.horizontalPadding)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: size.visualHeight)
            .background(tint.opacity(configuration.isPressed ? 0.82 : 1))
            .clipShape(RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous))
            .padding(.vertical, size.hitPadding)
            .contentShape(Rectangle())
    }
}

/// Neutral secondary button on card / sheet surfaces (no border).
struct DSSecondaryButtonStyle: ButtonStyle {
    let scale: CGFloat
    var size: DSButtonSize = .compact
    var fillsWidth: Bool = false
    var foreground: Color = .piTextPrimary

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(piFont(size.fontSize, weight: .semibold, scale: scale))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .foregroundStyle(foreground)
            .padding(.horizontal, size.horizontalPadding)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: size.visualHeight)
            .background(
                configuration.isPressed
                    ? Color.piSeparator.opacity(0.55)
                    : Color.piElevated
            )
            .clipShape(RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous))
            .padding(.vertical, size.hitPadding)
            .contentShape(Rectangle())
    }
}

/// Text-only quiet action for dense card rows (日志 / 编辑 / 删除 / 取消).
struct DSQuietButtonStyle: ButtonStyle {
    let tint: Color
    let scale: CGFloat
    var size: DSButtonSize = .inline

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(piFont(size.fontSize, weight: .medium, scale: scale))
            .lineLimit(1)
            .foregroundStyle(tint.opacity(configuration.isPressed ? 0.72 : 1))
            .padding(.horizontal, size.horizontalPadding)
            .frame(height: size.visualHeight)
            .padding(.vertical, size.hitPadding)
            .contentShape(Rectangle())
    }
}
