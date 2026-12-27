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


/// Functional fade tokens (header/footer edge masks + overflow rail fade). These are
/// the only permitted gradients in feature views; see DESIGN.md.
enum DSFade {
    /// Total height of the top/bottom chrome fade gradient (40pt: 24pt behind the
    /// header/panel controls + 16pt over transcript content).
    static let chromeHeight: CGFloat = 40
    /// How far the chrome fade extends behind the header/bottom panel controls;
    /// controls are drawn above the gradient so text/icons stay sharp.
    static let chromeOverlap: CGFloat = 24
    /// Length of the fade at the top/bottom of a scrollable input rail.
    static let railMaskLength: CGFloat = 24
}

/// Vertical background-to-transparent fade strip. `.topOpaque` is opaque at the top
/// (header edge fading out downwards); `.bottomOpaque` is opaque at the bottom
/// (bottom panel edge fading in from above).
struct DSVerticalFade: View {
    enum Orientation {
        case topOpaque
        case bottomOpaque
    }

    let orientation: Orientation
    let height: CGFloat

    var body: some View {
        LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            .frame(height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var stops: [Gradient.Stop] {
        switch orientation {
        case .topOpaque:
            return [
                .init(color: Color.piBackground, location: 0),
                .init(color: Color.piBackgroundTransparent, location: 1),
            ]
        case .bottomOpaque:
            return [
                .init(color: Color.piBackgroundTransparent, location: 0),
                .init(color: Color.piBackground, location: 1),
            ]
        }
    }
}

/// Session chrome fade layer: top navbar/banner gradient + bottom model/composer
/// gradient, positioned from measured root coordinates. Render ABOVE the transcript
/// content and BELOW safeAreaInset controls so bars stay on top of the gradient.
struct DSChromeFades: View {
    let headerBottom: CGFloat
    let bottomPanelTop: CGFloat

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if headerBottom > 0 {
                    DSVerticalFade(
                        orientation: .topOpaque,
                        height: DSFade.chromeHeight
                    )
                    .frame(width: proxy.size.width)
                    .offset(y: -DSFade.chromeOverlap)
                }
                if bottomPanelTop.isFinite, bottomPanelTop > 0 {
                    DSVerticalFade(
                        orientation: .bottomOpaque,
                        height: DSFade.chromeHeight
                    )
                    .frame(width: proxy.size.width)
                    .offset(
                        y: proxy.size.height
                            - (DSFade.chromeHeight - DSFade.chromeOverlap)
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct DSVerticalFadeMaskModifier: ViewModifier {
    let top: CGFloat
    let bottom: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if top <= 0 && bottom <= 0 {
            content
        } else {
            content.mask(
                GeometryReader { proxy in
                    let height = max(proxy.size.height, 1)
                    let topEnd = top > 0 ? min(max(top / height, 0), 0.5) : 0
                    let bottomStart = bottom > 0 ? max(min(1 - bottom / height, 1), 0.5) : 1
                    let stops: [Gradient.Stop] = {
                        var stops: [Gradient.Stop] = []
                        if top > 0 {
                            stops.append(.init(color: Color.piBackgroundTransparent, location: 0))
                            stops.append(.init(color: Color.piBackground, location: topEnd))
                        } else {
                            stops.append(.init(color: Color.piBackground, location: 0))
                        }
                        if bottom > 0 {
                            stops.append(.init(color: Color.piBackground, location: bottomStart))
                            stops.append(.init(color: Color.piBackgroundTransparent, location: 1))
                        } else {
                            stops.append(.init(color: Color.piBackground, location: 1))
                        }
                        return stops
                    }()
                    LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
                }
            )
        }
    }
}

extension View {
    /// Mask a scrollable minimap/rail layer so ticks fade in/out at the clipped edges.
    func dsVerticalFadeMask(top: CGFloat, bottom: CGFloat) -> some View {
        modifier(DSVerticalFadeMaskModifier(top: top, bottom: bottom))
    }
}
