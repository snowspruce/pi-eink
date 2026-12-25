import SwiftUI

/// Text pill action button used in compact bars (bottom session bar). Keeps the
/// lightweight text-first style; no icons, no border, 44pt hit height.
struct DSPillTextButtonStyle: ButtonStyle {
    let tint: Color
    let scale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(piFont(12, weight: .semibold, scale: scale))
            .lineLimit(1)
            .padding(.horizontal, DSSpacing.sm)
            .frame(minHeight: DSHitTarget.minimum)
            .foregroundStyle(tint)
            .background(tint.opacity(configuration.isPressed ? 0.18 : 0.11))
            .clipShape(RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}
