import SwiftUI

struct LoadingStateView: View {
    let text: String
    @Environment(\.appScale) private var scale

    var body: some View {
        VStack(spacing: DSSpacing.cardInset) {
            ProgressView()
                .controlSize(.regular)
                .tint(Color.piAccent)
                .accessibilityHidden(true)
            Text(text)
                .font(piFont(15, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(DSSpacing.xxl)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("state.loading")
    }
}

struct ErrorStateView: View {
    let message: String
    let retryTitle: String
    let onRetry: () -> Void
    @Environment(\.appScale) private var scale

    var body: some View {
        VStack(spacing: DSSpacing.lg) {
            DSIconView(icon: .warning, size: .title)
                .foregroundStyle(Color.piWarning)
            Text(message)
                .font(piFont(15, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                PlatformHaptics.play(.light, tag: "retry")
                onRetry()
            } label: {
                DSLabel(title: retryTitle, icon: .refresh)
            }
            .buttonStyle(DSSecondaryButtonStyle(scale: scale, size: .compact))
            .accessibilityLabel(retryTitle)
            .accessibilityIdentifier("state.retry")
        }
        .frame(maxWidth: .infinity)
        .padding(DSSpacing.xxl)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("state.error")
    }
}

struct EmptyStateView: View {
    let icon: DSIcon
    let title: String
    let message: String
    @Environment(\.appScale) private var scale

    var body: some View {
        VStack(spacing: DSSpacing.md) {
            DSIconView(icon: icon, size: .hero)
                .foregroundStyle(Color.piTextSecondary)
            Text(title)
                .font(piFont(17, weight: .semibold, scale: scale))
                .multilineTextAlignment(.center)
            if !message.isEmpty {
                Text(message)
                    .font(piFont(15, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(DSSpacing.xxl)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message.isEmpty ? title : "\(title). \(message)")
        .accessibilityIdentifier("state.empty")
    }
}
