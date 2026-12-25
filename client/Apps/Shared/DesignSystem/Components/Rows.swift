import SwiftUI

/// Shared section header for lists/sheets (Queue, model picker, forms).
struct DSSectionHeader: View {
    let title: String
    @Environment(\.appScale) private var scale

    var body: some View {
        Text(title)
            .font(piFont(11, weight: .semibold, scale: scale))
            .foregroundStyle(Color.piTextSecondary)
            .textCase(nil)
    }
}

/// Standard selectable/content row: optional icon, title, subtitle, trailing content.
/// Designed to be wrapped in a Button/NavigationLink; visual height stays 44pt.
struct DSListRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var icon: DSIcon? = nil
    var iconColor: Color = .piTextSecondary
    var showsChevron: Bool = false
    @Environment(\.appScale) private var scale
    @ViewBuilder let trailing: () -> Trailing

    init(
        title: String,
        subtitle: String? = nil,
        icon: DSIcon? = nil,
        iconColor: Color = .piTextSecondary,
        showsChevron: Bool = false,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.iconColor = iconColor
        self.showsChevron = showsChevron
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: DSSpacing.md) {
            if let icon {
                DSIconView(icon: icon, size: .regular)
                    .foregroundStyle(iconColor)
            }
            VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                Text(title)
                    .font(piFont(15, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineLimit(2)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            trailing()
            if showsChevron {
                DSIconView(icon: .chevronRight, size: .tiny)
                    .foregroundStyle(Color.piTextSecondary)
            }
        }
        .frame(minHeight: DSHitTarget.minimum)
        .contentShape(Rectangle())
    }
}

extension DSListRow where Trailing == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        icon: DSIcon? = nil,
        iconColor: Color = .piTextSecondary,
        showsChevron: Bool = false
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            icon: icon,
            iconColor: iconColor,
            showsChevron: showsChevron,
            trailing: { EmptyView() }
        )
    }
}

/// Label + trailing content form row (Settings / sheets).
struct DSFormRow<Content: View>: View {
    let label: String
    @Environment(\.appScale) private var scale
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DSSpacing.md) {
            Text(label)
                .font(piFont(15, scale: scale))
                .foregroundStyle(Color.piTextPrimary)
            Spacer(minLength: 0)
            content()
        }
        .frame(minHeight: DSHitTarget.minimum)
    }
}
