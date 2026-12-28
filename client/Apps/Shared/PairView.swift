import SwiftUI

struct PairView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    @State private var server: String = ""
    @State private var masterToken: String = ""
    @State private var deviceName: String = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var didPrefill = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case server
        case token
        case device
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DSSpacing.xl) {
                header
                setupGuide
                field(
                    title: settings.t("pair.server"),
                    icon: .globe
                ) {
                    TextField(settings.t("pair.server.placeholder"), text: $server)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focusedField, equals: .server)
                        .onSubmit { focusedField = .token }
                        .accessibilityLabel(settings.t("pair.server"))
                }
                field(
                    title: settings.t("pair.token"),
                    icon: .keyFill
                ) {
                    SecureField(settings.t("pair.token.placeholder"), text: $masterToken)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focusedField, equals: .token)
                        .onSubmit { focusedField = .device }
                        .accessibilityLabel(settings.t("pair.token"))
                }
                field(
                    title: settings.t("pair.deviceName"),
                    icon: .phone
                ) {
                    TextField(settings.t("pair.deviceName.placeholder"), text: $deviceName)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($focusedField, equals: .device)
                        .onSubmit { submit() }
                        .accessibilityLabel(settings.t("pair.deviceName"))
                }
                if let errorMessage {
                    errorBox(errorMessage)
                }
                submitButton
                HStack(alignment: .top, spacing: DSSpacing.sm) {
                    DSIconView(icon: .lock, size: .small)
                        .foregroundStyle(Color.piTextSecondary)
                    Text(settings.t("pair.hint"))
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, DSSpacing.xl)
            .padding(.vertical, DSSpacing.xxl)
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color.piBackground.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .onAppear { prefill() }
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

    private var submitButton: some View {
        Button {
            submit()
        } label: {
            HStack(spacing: DSSpacing.md) {
                if isSubmitting {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(isSubmitting ? settings.t("pair.submitting") : settings.t("pair.submit"))
            }
        }
        .buttonStyle(DSFilledButtonStyle(
            tint: .piAccent,
            onTint: .piOnAccent,
            scale: scale,
            size: .regular,
            fillsWidth: true
        ))
        .disabled(isSubmitting || server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityLabel(settings.t("pair.submit"))
    }

    private func prefill() {
        guard !didPrefill else { return }
        didPrefill = true
        if server.isEmpty, !app.lastServerString.isEmpty {
            server = app.lastServerString
        }
        if deviceName.isEmpty {
            deviceName = app.deviceName.isEmpty ? AppModel.defaultDeviceName : app.deviceName
        }
    }

    private func submit() {
        guard !isSubmitting else { return }
        focusedField = nil
        errorMessage = nil
        isSubmitting = true
        let serverValue = server
        let tokenValue = masterToken
        let nameValue = deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? AppModel.defaultDeviceName
            : deviceName
        Task {
            do {
                try await app.pair(serverInput: serverValue, masterToken: tokenValue, deviceName: nameValue)
            } catch {
                errorMessage = app.describePairError(error)
            }
            isSubmitting = false
        }
    }
}
