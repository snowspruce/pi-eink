import SwiftUI
import PiKit

/// Rename sheet for a session: edits the custom title (pi `session_info` name) through
/// `POST /api/v1/sessions/<id>/title`. Leaving the field empty clears the custom name so
/// the pickers fall back to the default title (the last question).
struct SessionRenameSheet: View {
    let initialTitle: String
    let onSave: (String) async -> Bool

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var saving = false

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
                    identifier: "session.rename.input",
                    submitLabel: .done,
                    onSubmit: { submit() }
                )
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
        Task {
            let ok = await onSave(text)
            saving = false
            if ok { dismiss() }
        }
    }
}
