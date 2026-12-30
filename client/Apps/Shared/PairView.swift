import SwiftUI
import PiKit

struct PairView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    @State private var pairingCode: String = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @FocusState private var isCodeFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DSSpacing.xl) {
                header
                if app.needsRepairForE2EE {
                    repairBanner
                }
                setupGuide
                codeSection
                hintRow
            }
            .padding(.horizontal, DSSpacing.xl)
            .padding(.vertical, DSSpacing.xxl)
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color.piBackground.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .onAppear { consumePendingPairingCode(app.pendingPairingCode) }
        .onChange(of: app.pendingPairingCode) { _, newValue in
            consumePendingPairingCode(newValue)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            HStack(spacing: DSSpacing.cardInset) {
                DSIconView(icon: .terminalFill, size: .title)
                    .foregroundStyle(Color.piAccent)
                Text(settings.t("pair.title"))
                    .font(piFont(22, weight: .bold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
            }
            Text(settings.t("pair.subtitle"))
                .font(piFont(15, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, DSSpacing.sm)
    }

    private var repairBanner: some View {
        DSBanner(
            icon: .warningFill,
            text: settings.t("pair.error.repairNeeded"),
            color: .piWarning,
            identifier: "pair.repairNeeded"
        )
    }

    private var setupGuide: some View {
        DSCard(padding: DSSpacing.md) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                Text(settings.t("pair.setup.title"))
                    .font(piFont(12, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                ForEach(["pair.setup.step1", "pair.setup.step2", "pair.setup.step3"], id: \.self) { key in
                    Text(settings.t(key))
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let url = URL(string: "https://eink.blueberry.cafe/support.html") {
                    Link(destination: url) {
                        Text(settings.t("pair.setup.help"))
                            .font(piFont(12, weight: .semibold, scale: scale))
                            .foregroundStyle(Color.piAccent)
                            .frame(minHeight: DSHitTarget.minimum, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("pair.setup.help")
                }
            }
        }
        .accessibilityIdentifier("pair.setup")
    }

    private var codeSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            DSLabel(title: settings.t("pair.code.title"), icon: .keyFill, size: .small)
                .font(piFont(12, weight: .semibold, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
            field(title: settings.t("pair.code.field"), icon: .lock) {
                TextField(settings.t("pair.code.placeholder"), text: $pairingCode, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(2...5)
                    .autocorrectionDisabled()
                    .focused($isCodeFocused)
                    .submitLabel(.done)
                    .onSubmit { submit() }
                    .accessibilityIdentifier("pair.code")
                    .accessibilityLabel(settings.t("pair.code.title"))
            }
            if let errorMessage {
                errorBox(errorMessage)
            }
            submitButton
        }
        .accessibilityIdentifier("pair.code.section")
    }

    private var submitButton: some View {
        Button {
            submit()
        } label: {
            HStack(spacing: DSSpacing.md) {
                if isSubmitting {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(isSubmitting ? settings.t("pair.code.submitting") : settings.t("pair.code.submit"))
            }
        }
        .buttonStyle(DSFilledButtonStyle(
            tint: .piAccent,
            onTint: .piOnAccent,
            scale: scale,
            size: .regular,
            fillsWidth: true
        ))
        .disabled(isSubmitting || pairingCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityLabel(settings.t("pair.code.submit"))
        .accessibilityIdentifier("pair.code.submit")
    }

    private var hintRow: some View {
        HStack(alignment: .top, spacing: DSSpacing.sm) {
            DSIconView(icon: .lock, size: .small)
                .foregroundStyle(Color.piTextSecondary)
            Text(settings.t("pair.hint"))
                .font(piFont(12, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field<Content: View>(
        title: String,
        icon: DSIcon,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSLabel(title: title, icon: icon, size: .small)
                .font(piFont(12, weight: .semibold, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
            content()
                .font(piFont(16, scale: scale))
                .dsField(minHeight: 48, horizontalPadding: DSSpacing.lg)
        }
    }

    private func errorBox(_ message: String) -> some View {
        DSBanner(icon: .warningFill, text: message, color: .piDanger,
                 accessibilityLabel: message)
    }

    private func consumePendingPairingCode(_ code: String?) {
        guard let raw = code?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return }
        pairingCode = raw
        app.pendingPairingCode = nil
    }

    private func submit() {
        guard !isSubmitting else { return }
        isCodeFocused = false
        errorMessage = nil
        let codeValue = pairingCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !codeValue.isEmpty else {
            errorMessage = settings.t("pair.error.invalidPairingCode")
            return
        }
        isSubmitting = true
        Task {
            do {
                try await app.pair(pairingCode: codeValue)
            } catch {
                errorMessage = app.describePairError(error)
            }
            isSubmitting = false
        }
    }
}
