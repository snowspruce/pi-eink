import SwiftUI

/// Restores the left-edge swipe-back gesture on pages that hide the native navigation
/// bar for the compact DS header. A thin transparent leading-edge strip owns the drag
/// so vertical scrolling elsewhere is untouched.
private struct EdgeSwipeBackModifier: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    var onBack: (() -> Void)? = nil

    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            Color.clear
                .frame(width: 24)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 12, coordinateSpace: .global)
                        .onEnded { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            guard dx > 80, abs(dx) > abs(dy) * 1.5 else { return }
                            if let onBack { onBack() } else { dismiss() }
                        }
                )
        }
    }
}

extension View {
    func edgeSwipeBack(onBack: (() -> Void)? = nil) -> some View {
        modifier(EdgeSwipeBackModifier(onBack: onBack))
    }
}
