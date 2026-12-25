import SwiftUI

/// Frozen generic card container: padded content on `piSurface` with continuous
/// corners and no border/overlay (DESIGN.md). Use this instead of repeating
/// `.padding(...).background(...).clipShape(...)`.
struct DSCard<Content: View>: View {
    var background: Color = .piSurface
    var padding: CGFloat = DSSpacing.lg
    var cornerRadius: CGFloat = DSRadius.card
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dsSurface(background, cornerRadius: cornerRadius)
    }
}
