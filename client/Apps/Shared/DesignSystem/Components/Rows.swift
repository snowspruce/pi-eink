import SwiftUI

/// Shared section header for lists/sheets (Queue, model picker, forms).
struct DSSectionHeader: View {
    let title: String
    @Environment(\.appScale) private var scale

    var body: some View {
        Text(title)
            .font(piFont(11, weight: .semibold, scale: scale))
            .tracking(0.4)
            .foregroundStyle(Color.piTextSecondary)
            .textCase(nil)
            .lineLimit(1)
    }
}

/// Standard selectable/content row: optional icon, title, subtitle, an optional
/// outcome/detail line, trailing content. Designed to be wrapped in a
/// Button/NavigationLink; visual height stays 44pt unless the lines need more.
struct DSListRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    /// Third line for an outcome/summary (13pt secondary, at most two lines).
    var detail: String? = nil
    /// Identifier for the detail line. Rows usually expose one combined element, so
    /// a row that wants the line addressable keeps its children
    /// (`accessibilityElement(children: .contain)`) and passes this.
    var detailIdentifier: String? = nil
    var icon: DSIcon? = nil
    var iconColor: Color = .piTextSecondary
    /// Destructive/danger rows pass `.piDanger`; everything else stays primary text.
    var titleColor: Color = .piTextPrimary
    var showsChevron: Bool = false
    var titleSize: CGFloat = 15
    var titleDesign: Font.Design = .default
    @Environment(\.appScale) private var scale
    @ViewBuilder let trailing: () -> Trailing

    init(
        title: String,
        subtitle: String? = nil,
        detail: String? = nil,
        detailIdentifier: String? = nil,
        icon: DSIcon? = nil,
        iconColor: Color = .piTextSecondary,
        titleColor: Color = .piTextPrimary,
        showsChevron: Bool = false,
        titleSize: CGFloat = 15,
        titleDesign: Font.Design = .default,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.detailIdentifier = detailIdentifier
        self.icon = icon
        self.iconColor = iconColor
        self.titleColor = titleColor
        self.showsChevron = showsChevron
        self.titleSize = titleSize
        self.titleDesign = titleDesign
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
                    .font(piFont(titleSize, weight: .medium, design: titleDesign, scale: scale))
                    .foregroundStyle(titleColor)
                    .lineLimit(2)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                }
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(piFont(13, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(2)
                        .accessibilityIdentifier(detailIdentifier ?? "")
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
        detail: String? = nil,
        detailIdentifier: String? = nil,
        icon: DSIcon? = nil,
        iconColor: Color = .piTextSecondary,
        titleColor: Color = .piTextPrimary,
        showsChevron: Bool = false,
        titleSize: CGFloat = 15,
        titleDesign: Font.Design = .default
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            detail: detail,
            detailIdentifier: detailIdentifier,
            icon: icon,
            iconColor: iconColor,
            titleColor: titleColor,
            showsChevron: showsChevron,
            titleSize: titleSize,
            titleDesign: titleDesign,
            trailing: { EmptyView() }
        )
    }
}

/// Menu-backed form row (Settings): label + accent value + chevron, 44pt target.
/// Replaces hand-built `Menu { } label: { DSFormRow... }` blocks so every picker row
/// has the same typography and affordance.
struct DSMenuRow<MenuContent: View>: View {
    let title: String
    let value: String
    @ViewBuilder let menu: () -> MenuContent
    @Environment(\.appScale) private var scale

    init(title: String, value: String, @ViewBuilder menu: @escaping () -> MenuContent) {
        self.title = title
        self.value = value
        self.menu = menu
    }

    var body: some View {
        Menu {
            menu()
        } label: {
            DSFormRow(label: title) {
                HStack(spacing: DSSpacing.xs) {
                    Text(value)
                        .font(piFont(13, weight: .medium, scale: scale))
                        .foregroundStyle(Color.piAccent)
                        .lineLimit(1)
                    DSIconView(icon: .chevronUpDown, size: .tiny)
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
        .frame(minHeight: 48)
    }
}
