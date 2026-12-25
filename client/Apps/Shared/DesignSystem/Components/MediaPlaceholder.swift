import SwiftUI

/// Shared placeholder tile for conversation images / loading / failure states.
struct DSMediaPlaceholder: View {
    var icon: DSIcon? = nil
    var showsProgress: Bool = false
    let text: String
    var detail: String? = nil
    var action: (() -> Void)? = nil
    var accessibilityLabel: String? = nil
    var identifier: String? = nil

    var body: some View {
        Group {
            if let action {
                Button(action: action) { tile }
                    .buttonStyle(.plain)
            } else {
                tile
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel ?? text)
        .accessibilityIdentifier(identifier ?? "")
    }

    private var tile: some View {
        VStack(spacing: DSSpacing.md) {
            if showsProgress {
                ProgressView()
            } else if let icon {
                DSIconView(icon: icon, size: .title)
            }
            Text(text)
                .font(.caption)
                .foregroundStyle(Color.piTextSecondary)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(Color.piTextSecondary)
            }
        }
        .foregroundStyle(Color.piTextSecondary)
        .frame(width: 220, height: 150)
        .contentShape(Rectangle())
        .dsSurface(Color.piElevated, cornerRadius: DSRadius.cardCompact)
    }
}
