import SwiftUI

/// Shared status banner (connection / readonly / resume / inline errors).
struct DSBanner: View {
    let icon: DSIcon
    let text: String
    var color: Color = .piTextSecondary
    var showsProgress: Bool = false
    var retryTitle: String? = nil
    var retryIdentifier: String = ""
    var retryHint: String? = nil
    var onRetry: (() -> Void)? = nil
    var identifier: String? = nil
    var accessibilityLabel: String? = nil
    @Environment(\.appScale) private var scale

    var body: some View {
        HStack(spacing: DSSpacing.md) {
            if showsProgress {
                ProgressView()
                    .controlSize(.small)
            } else {
                DSIconView(icon: icon, size: .regular)
                    .foregroundStyle(color)
            }
            Text(text)
                .font(piFont(12, scale: scale))
                .foregroundStyle(color)
                .lineLimit(2)
            Spacer(minLength: 0)
            if let retryTitle, let onRetry {
                Button {
                    PlatformHaptics.play(.light, tag: "banner.retry")
                    onRetry()
                } label: {
                    Text(retryTitle)
                        .font(piFont(12, weight: .semibold, scale: scale))
                        .frame(minHeight: DSHitTarget.minimum)
                        .padding(.horizontal, DSSpacing.sm)
                }
                .buttonStyle(.plain)
                .foregroundStyle(color)
                .accessibilityLabel(retryTitle)
                .accessibilityHint(retryHint ?? "")
                .accessibilityIdentifier(retryIdentifier)
            }
        }
        .padding(.horizontal, DSSpacing.lg)
        .frame(minHeight: DSHitTarget.minimum)
        .frame(maxWidth: .infinity)
        .background(color.opacity(0.10))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel ?? text)
        .accessibilityIdentifier(identifier ?? "")
    }
}
