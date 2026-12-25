import SwiftUI

/// Frozen user chat bubble surface (matches Web mobile user accent tint, no border).
struct DSChatBubble<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(.horizontal, DSSpacing.lg)
            .padding(.vertical, 9)
            .background(Color.accentColor.opacity(0.13))
            .clipShape(RoundedRectangle(cornerRadius: DSRadius.card, style: .continuous))
    }
}
