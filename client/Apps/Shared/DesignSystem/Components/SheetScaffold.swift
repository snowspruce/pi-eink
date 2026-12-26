import SwiftUI

/// Shared sheet chrome: NavigationStack, page background, optional cancel/done toolbar,
/// and an optional trailing toolbar item. Keeps Queue / Settings / Model picker / Bg log
/// visually identical and makes new sheets consistent by construction.
struct DSSheetScaffold<Content: View>: View {
    let title: String
    var cancelTitle: String? = nil
    var cancelIdentifier: String = ""
    var doneTitle: String? = nil
    var doneIdentifier: String = ""
    var onDone: (() -> Void)? = nil
    var trailing: AnyView? = nil

    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    @Environment(\.appScale) private var scale

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DSSpacing.xs) {
                if let cancelTitle {
                    Button(cancelTitle) { dismiss() }
                        .buttonStyle(DSQuietButtonStyle(tint: .piTextSecondary, scale: scale, size: .compact))
                        .padding(.leading, DSSpacing.xs)
                        .accessibilityIdentifier(cancelIdentifier)
                }
                Text(title)
                    .font(piFont(17, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.leading, cancelTitle == nil ? DSSpacing.gutter : 0)
                    .accessibilityIdentifier("sheet.title")
                Spacer(minLength: DSSpacing.sm)
                if let trailing {
                    trailing
                }
                if let doneTitle {
                    // Primary dismissal reads at body-strong weight, same tier as the
                    // title, instead of a weak 13pt link.
                    Button(doneTitle) {
                        if let onDone { onDone() } else { dismiss() }
                    }
                    .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .regular))
                    .accessibilityIdentifier(doneIdentifier)
                }
            }
            .padding(.top, DSSpacing.xs)
            .frame(minHeight: DSHitTarget.minimum)
            // Required layout divider: scrolled sheet content would otherwise slide
            // directly under the title, reading as one merged block.
            Rectangle()
                .fill(Color.piSeparator)
                .frame(height: 0.5)
                .accessibilityHidden(true)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.piBackground.ignoresSafeArea())
    }
}
