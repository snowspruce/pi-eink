import SwiftUI

/// Shared floating toast banner. The flow/logic stays in `Toast.swift`; this is the
/// visual primitive (surface, shadow token, icon sizing, accessibility combine).
struct DSToastView: View {
    let text: String
    let icon: DSIcon
    let color: Color
    @Environment(\.appScale) private var scale

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DSSpacing.md) {
            DSIconView(icon: icon, size: .regular)
                .foregroundStyle(color)
            Text(text)
                .font(piFont(15, scale: scale))
                .foregroundStyle(Color.piTextPrimary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DSSpacing.lg)
        .padding(.vertical, DSSpacing.cardInset)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: DSRadius.cardCompact, style: .continuous))
        .dsShadow(DSShadow.floating)
        .padding(.horizontal, DSSpacing.gutter)
        .padding(.top, DSSpacing.md)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }
}
