import SwiftUI

/// Frozen text action button for the session bottom bar (keeps `action.<id>`
/// accessibility identifiers expected by the XCUITest gates).
struct DSActionButton: View {
    let action: String
    let title: String
    let scale: CGFloat
    let isBusy: Bool
    let disabled: Bool
    let hint: String
    let perform: () -> Void

    var body: some View {
        Button(action: perform) {
            HStack(spacing: 3) {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(title)
            }
        }
        .buttonStyle(DSTextActionButtonStyle(scale: scale))
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(title)
        .accessibilityHint(hint)
        .accessibilityIdentifier("action.\(action)")
    }
}

/// Borderless icon action for compact chrome (macOS headers/sidebars): 32pt visual
/// glyph in a 44pt hit target, with a quiet hover surface instead of a persistent pill.
/// Use for dense header actions that need a label/identifier but no text.
struct DSIconButton: View {
    let icon: DSIcon
    let label: String
    let identifier: String
    var tint: Color = .piTextPrimary
    var isDisabled: Bool = false
    var isBusy: Bool = false
    var isSelected: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    DSIconView(icon: icon, size: .control)
                }
            }
            .foregroundStyle(tint)
            .frame(width: 32, height: 32)
            .background(hovering && !isDisabled ? Color.piSurface : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
            .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier(identifier)
        .onHover { hovering = $0 }
        #if os(macOS)
        .help(label)
        #endif
    }
}
