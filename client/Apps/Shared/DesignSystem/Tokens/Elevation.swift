import SwiftUI

/// Centralized elevation/scrim values for the few allowed floating surfaces
/// (toast, jump-to-bottom control, modal scrim). Avoids scattering raw shadow/scrim
/// numbers across feature views.
enum DSShadow {
    struct Spec {
        let color: Color
        let radius: CGFloat
        let x: CGFloat
        let y: CGFloat
    }

    static let floating = Spec(color: Color.black.opacity(0.18), radius: 6, x: 0, y: 2)
    static let modal = Spec(color: Color.black.opacity(0.18), radius: 12, x: 0, y: 2)
}

enum DSOverlay {
    static let scrim = Color.black.opacity(0.35)
}

extension View {
    func dsShadow(_ spec: DSShadow.Spec) -> some View {
        shadow(color: spec.color, radius: spec.radius, x: spec.x, y: spec.y)
    }
}
