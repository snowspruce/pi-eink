import SwiftUI

struct StatusBadge: View {
    let text: String
    let color: Color
    @Environment(\.appScale) private var scale

    var body: some View {
        Text(text)
            .font(piFont(11, weight: .semibold, scale: scale))
            .padding(.horizontal, DSSpacing.sm)
            .padding(.vertical, DSSpacing.xxs)
            .foregroundStyle(color)
            .background(color.opacity(0.14))
            .clipShape(Capsule())
    }
}

struct LiveBadge: View {
    let text: String
    @Environment(\.appScale) private var scale

    var body: some View {
        HStack(spacing: DSSpacing.xs) {
            Circle()
                .fill(Color.piSuccess)
                .frame(width: 6, height: 6)
            Text(text)
                .font(piFont(11, weight: .bold, scale: scale))
                .foregroundStyle(Color.piSuccess)
        }
        .padding(.horizontal, DSSpacing.sm)
        .padding(.vertical, DSSpacing.xxs)
        .background(Color.piSuccess.opacity(0.14))
        .clipShape(Capsule())
    }
}

/// Compact numeric notification count. Single digits stay circular; two digits and
/// "99+" grow as a capsule. Uses audited on-tint contrast (never raw white-on-amber),
/// and is decorative for accessibility because the owning control includes the count
/// in its accessibility label.
struct CountBadge: View {
    let count: Int
    var tint: Color = .piWarning
    var onTint: Color = .piOnWarning
    var maxCount: Int = 99

    @Environment(\.appScale) private var scale

    private var label: String {
        count > maxCount ? "\(maxCount)+" : "\(count)"
    }

    var body: some View {
        Text(label)
            .font(piFont(10, weight: .bold, scale: scale))
            .monospacedDigit()
            .foregroundStyle(onTint)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, label.count > 1 ? 5 : 4)
            .frame(minWidth: 16, minHeight: 16)
            .background(tint)
            .clipShape(Capsule())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}
