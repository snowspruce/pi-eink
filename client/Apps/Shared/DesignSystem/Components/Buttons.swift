import SwiftUI

/// Frozen text action button for the session bottom bar (keeps `action.<id>`
/// accessibility identifiers expected by the XCUITest gates).
struct DSActionButton: View {
    let action: String
    let title: String
    let tint: Color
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
        .buttonStyle(DSPillTextButtonStyle(tint: tint, scale: scale))
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(title)
        .accessibilityHint(hint)
        .accessibilityIdentifier("action.\(action)")
    }
}
