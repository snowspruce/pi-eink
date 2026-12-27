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

/// Unified capsule status badge for live projects/sessions. Leading dot and label
/// share `.center` alignment so the dot always sits before the text and vertically
/// centered, regardless of Dynamic Type / app scale.
struct LiveBadge: View {
    let text: String
    var color: Color = .piSuccess
    @Environment(\.appScale) private var scale

    var body: some View {
        HStack(alignment: .center, spacing: DSSpacing.xs) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(piFont(11, weight: .bold, scale: scale))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, DSSpacing.sm)
        .padding(.vertical, DSSpacing.xxs)
        .background(color.opacity(0.14))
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
