import SwiftUI

struct LoadingStateView: View {
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.regular)
                .tint(Color.piAccent)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Color.piTextSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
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
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title2)
                .foregroundStyle(Color.piWarning)
                .accessibilityHidden(true)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Color.piTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                PlatformHaptics.play(.light, tag: "retry")
                onRetry()
            } label: {
                Label(retryTitle, systemImage: "arrow.clockwise")
            }
            .buttonStyle(DSSecondaryButtonStyle(scale: scale, size: .compact))
            .accessibilityLabel(retryTitle)
            .accessibilityIdentifier("state.retry")
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("state.error")
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundStyle(Color.piTextSecondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            if !message.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Color.piTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message.isEmpty ? title : "\(title). \(message)")
        .accessibilityIdentifier("state.empty")
    }
}
