import SwiftUI

/// Standard single-line input: optional leading icon, plain text/secure field, clear
/// button, read-only state and inline error. Covers placeholder/clear/readonly so new
/// forms do not rebuild the field surface ad hoc.
struct DSInputField: View {
    @Binding var text: String
    let placeholder: String
    var icon: DSIcon? = nil
    var isSecure: Bool = false
    var background: Color = .piSurface
    var showsClear: Bool = true
    var error: String? = nil
    var errorIdentifier: String? = nil
    var readOnly: Bool = false
    var identifier: String? = nil
    var accessibilityLabel: String? = nil
    var clearAccessibilityLabel: String? = nil
    var submitLabel: SubmitLabel = .done
    var onSubmit: (() -> Void)? = nil

    @Environment(\.appScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            HStack(spacing: DSSpacing.md) {
                if let icon {
                    DSIconView(icon: icon, size: .small)
                        .foregroundStyle(Color.piTextSecondary)
                }
                Group {
                    if isSecure {
                        SecureField(placeholder, text: $text)
                    } else {
                        TextField(placeholder, text: $text)
                    }
                }
                .textFieldStyle(.plain)
                .font(piFont(15, scale: scale))
                .foregroundStyle(Color.piTextPrimary)
                .submitLabel(submitLabel)
                .onSubmit { onSubmit?() }
                .disabled(readOnly)
                .accessibilityIdentifier(identifier ?? "")
                .accessibilityLabel(Text(accessibilityLabelText))
                .accessibilityHint(Text(error ?? ""))
                if showsClear, !readOnly, !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        DSIconView(icon: .closeCircleFill, size: .regular)
                            .foregroundStyle(Color.piTextSecondary)
                            .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(clearAccessibilityLabel ?? accessibilityLabelText)
                }
            }
            .padding(.horizontal, DSSpacing.lg)
            .frame(minHeight: DSHitTarget.minimum)
            .dsSurface(background, cornerRadius: DSRadius.field)
            if let error, !error.isEmpty {
                Text(error)
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piDanger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(errorIdentifier ?? "")
            }
        }
    }

    private var accessibilityLabelText: String {
        accessibilityLabel ?? placeholder
    }
}
