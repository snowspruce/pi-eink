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
