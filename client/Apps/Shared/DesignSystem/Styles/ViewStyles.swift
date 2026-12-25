import SwiftUI

/// Standard rounded surface (background + continuous clip). Replaces ad-hoc
/// `.background(...).clipShape(RoundedRectangle(...))` pairs in feature views.
struct DSSurfaceModifier: ViewModifier {
    let background: Color
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Field surface used by text inputs (no decorative stroke; DESIGN.md forbids borders).
struct DSFieldModifier: ViewModifier {
    let minHeight: CGFloat
    let horizontalPadding: CGFloat
    let cornerRadius: CGFloat
    let background: Color

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: minHeight)
            .dsSurface(background, cornerRadius: cornerRadius)
    }
}

extension View {
    func dsSurface(
        _ background: Color = .piSurface,
        cornerRadius: CGFloat = DSRadius.card
    ) -> some View {
        modifier(DSSurfaceModifier(background: background, cornerRadius: cornerRadius))
    }

    func dsField(
        minHeight: CGFloat = DSHitTarget.minimum,
        horizontalPadding: CGFloat = DSSpacing.lg,
        cornerRadius: CGFloat = DSRadius.field,
        background: Color = .piSurface
    ) -> some View {
        modifier(DSFieldModifier(
            minHeight: minHeight,
            horizontalPadding: horizontalPadding,
            cornerRadius: cornerRadius,
            background: background
        ))
    }
}
