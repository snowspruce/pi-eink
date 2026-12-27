import SwiftUI
import PiKit

/// Rename sheet for a session: edits the custom title (pi `session_info` name) through
/// `POST /api/v1/sessions/<id>/title`. Leaving the field empty clears the custom name so
/// the pickers fall back to the default title (the last question). Save errors are shown
/// inline (the session toast sits behind this sheet and would be invisible).
struct SessionRenameSheet: View {
    let initialTitle: String
    let onSave: (String) async -> String?

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        DSSheetScaffold(
            title: settings.t("session.rename.title"),
            cancelTitle: settings.t("common.cancel"),
            cancelIdentifier: "session.rename.cancel",
            doneTitle: settings.t("session.rename.save"),
            doneIdentifier: "session.rename.save",
            onDone: { submit() }
        ) {
            VStack(alignment: .leading, spacing: DSSpacing.md) {
                DSInputField(
                    text: $text,
                    placeholder: settings.t("session.rename.placeholder"),
                    icon: .pencil,
                    error: errorMessage,
                    identifier: "session.rename.input",
                    submitLabel: .done,
                    onSubmit: { submit() }
                )
                if let errorMessage {
                    Text(errorMessage)
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piDanger)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("session.rename.error")
                } else if saving {
                    HStack(spacing: DSSpacing.sm) {
                        ProgressView().controlSize(.small)
                        Text(settings.t("session.rename.saving"))
                            .font(piFont(12, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                    }
                    .accessibilityIdentifier("session.rename.saving")
                }
                Text(settings.t("session.rename.hint"))
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                Spacer(minLength: 0)
            }
            .padding(DSSpacing.gutter)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.piBackground.ignoresSafeArea())
        }
        .onAppear { text = initialTitle }
    }

    private func submit() {
        guard !saving else { return }
        saving = true
        errorMessage = nil
        Task {
            let error = await onSave(text)
            saving = false
            if let error {
                errorMessage = error
            } else {
                dismiss()
            }
        }
    }
}
