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
            VStack(alignment: .leading, spacing: 18) {
                header
                field(
                    title: settings.t("pair.server"),
                    icon: "globe"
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
                    icon: "key.fill"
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
                    icon: "iphone"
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
                Text(settings.t("pair.hint"))
                    .font(.footnote)
                    .foregroundStyle(Color.piTextSecondary)
            }
            .padding(20)
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color.piBackground.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .onAppear { prefill() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "terminal.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                Text(settings.t("pair.title"))
                    .font(piFont(24, weight: .bold, scale: scale))
            }
            Text(settings.t("pair.subtitle"))
                .font(.subheadline)
                .foregroundStyle(Color.piTextSecondary)
        }
        .padding(.top, 12)
    }

    private func field<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.piTextSecondary)
            content()
                .font(piFont(15, scale: scale))
                .padding(.horizontal, 12)
                .frame(minHeight: 46)
                .background(Color.piSurface)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.piSeparator.opacity(0.7), lineWidth: 1)
                )
        }
    }

    private func errorBox(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.red.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(message)
    }

    private var submitButton: some View {
        Button {
            submit()
        } label: {
            HStack(spacing: 8) {
                if isSubmitting {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(isSubmitting ? settings.t("pair.submitting") : settings.t("pair.submit"))
                    .font(piFont(16, weight: .semibold, scale: scale))
            }
            .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.borderedProminent)
        .disabled(isSubmitting || server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityLabel(settings.t("pair.submit"))
    }

    private func prefill() {
        guard !didPrefill else { return }
        didPrefill = true
        if server.isEmpty {
            server = app.lastServerString.isEmpty ? AppModel.defaultServerString : app.lastServerString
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
