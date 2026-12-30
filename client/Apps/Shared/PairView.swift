import SwiftUI
import PiKit

struct PairView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    @State private var pairingCode: String = ""
    @State private var server: String = ""
    @State private var masterToken: String = ""
    @State private var deviceName: String = ""
    @State private var isSubmittingCode = false
    @State private var isSubmittingManual = false
    @State private var isFetchingFingerprint = false
    @State private var codeErrorMessage: String?
    @State private var manualErrorMessage: String?
    @State private var fingerprintInfo: E2EEInfo?
    @State private var fingerprintCopied = false
    @State private var didPrefill = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case code
        case server
        case token
        case device
    }

    private var isBusy: Bool {
        isSubmittingCode || isSubmittingManual || isFetchingFingerprint
    }

    private var resolvedDeviceName: String {
        deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? AppModel.defaultDeviceName
            : deviceName
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DSSpacing.xl) {
                header
                if app.needsRepairForE2EE {
                    repairBanner
                }
                setupGuide
                codeSection
                manualSection
                hintRow
            }
            .padding(.horizontal, DSSpacing.xl)
            .padding(.vertical, DSSpacing.xxl)
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color.piBackground.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .onAppear { prefill() }
        .onChange(of: app.pendingPairingCode) { _, newValue in
            consumePendingPairingCode(newValue)
        }
        .onChange(of: server) { _, _ in
            // A fingerprint is only meaningful for the server it was fetched from.
            fingerprintInfo = nil
            manualErrorMessage = nil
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

    // MARK: - Recommended: pairing code

    private var codeSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            HStack(spacing: DSSpacing.sm) {
                DSLabel(title: settings.t("pair.code.title"), icon: .keyFill, size: .small)
                    .font(piFont(12, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                Text(settings.t("pair.code.recommended"))
                    .font(piFont(11, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piAccent)
                Spacer(minLength: 0)
            }
            field(title: settings.t("pair.code.field"), icon: .lock) {
                TextField(settings.t("pair.code.placeholder"), text: $pairingCode, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(2...5)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .code)
                    .submitLabel(.done)
                    .onSubmit { submitCode() }
                    .accessibilityIdentifier("pair.code")
                    .accessibilityLabel(settings.t("pair.code.title"))
            }
            if let codeErrorMessage {
                errorBox(codeErrorMessage)
            }
            codeSubmitButton
        }
        .accessibilityIdentifier("pair.code.section")
    }

    private var codeSubmitButton: some View {
        Button {
            submitCode()
        } label: {
            HStack(spacing: DSSpacing.md) {
                if isSubmittingCode {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(isSubmittingCode ? settings.t("pair.code.submitting") : settings.t("pair.code.submit"))
            }
        }
        .buttonStyle(DSFilledButtonStyle(
            tint: .piAccent,
            onTint: .piOnAccent,
            scale: scale,
            size: .regular,
            fillsWidth: true
        ))
        .disabled(isBusy || pairingCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityLabel(settings.t("pair.code.submit"))
        .accessibilityIdentifier("pair.code.submit")
    }

    // MARK: - Manual: server URL + master token + fingerprint confirmation

    private var manualSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            Text(settings.t("pair.manual.title"))
                .font(piFont(12, weight: .semibold, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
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
                    .onSubmit { submitManual() }
                    .accessibilityLabel(settings.t("pair.deviceName"))
            }
            fetchFingerprintButton
            if let info = fingerprintInfo {
                fingerprintCard(info)
            }
            if let manualErrorMessage {
                errorBox(manualErrorMessage)
            }
        }
        .accessibilityIdentifier("pair.manual.section")
    }

    private var fetchFingerprintButton: some View {
        Button {
            fetchFingerprint()
        } label: {
            HStack(spacing: DSSpacing.sm) {
                if isFetchingFingerprint {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    DSIconView(icon: .shieldFill, size: .small)
                }
                Text(isFetchingFingerprint
                     ? settings.t("pair.fingerprint.fetching")
                     : settings.t("pair.fingerprint.fetch"))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(DSSecondaryButtonStyle(scale: scale, size: .regular, fillsWidth: true))
        .disabled(isBusy || server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityLabel(settings.t("pair.fingerprint.fetch"))
        .accessibilityIdentifier("pair.fingerprint.fetch")
    }

    private func fingerprintCard(_ info: E2EEInfo) -> some View {
        DSCard(padding: DSSpacing.md) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                HStack(spacing: DSSpacing.sm) {
                    DSIconView(icon: .shieldFill, size: .small)
                        .foregroundStyle(Color.piAccent)
                    Text(settings.t("pair.fingerprint.title"))
                        .font(piFont(12, weight: .semibold, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                    Spacer(minLength: 0)
                    Button {
                        PlatformPasteboard.copy(info.fingerprint)
                        PlatformHaptics.play(.light, tag: "pair.fingerprint.copy")
                        fingerprintCopied = true
                        Task {
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            fingerprintCopied = false
                        }
                    } label: {
                        DSIconView(icon: fingerprintCopied ? .checkmark : .docOnDoc,
                                   size: .small, weight: .medium)
                            .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(fingerprintCopied ? Color.piSuccess : Color.piTextSecondary)
                    .accessibilityLabel(fingerprintCopied
                                        ? settings.t("common.copied")
                                        : settings.t("pair.fingerprint.copy"))
                    .accessibilityIdentifier("pair.fingerprint.copy")
                }
                Text(info.fingerprint)
                    .font(piFont(12, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pair.fingerprint.value")
                Text(settings.t("pair.fingerprint.instructions"))
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                confirmFingerprintButton
            }
        }
        .accessibilityIdentifier("pair.fingerprint.card")
    }

    private var confirmFingerprintButton: some View {
        Button {
            submitManual()
        } label: {
            HStack(spacing: DSSpacing.md) {
                if isSubmittingManual {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(isSubmittingManual
                     ? settings.t("pair.submitting")
                     : settings.t("pair.fingerprint.confirm"))
            }
        }
        .buttonStyle(DSFilledButtonStyle(
            tint: .piAccent,
            onTint: .piOnAccent,
            scale: scale,
            size: .regular,
            fillsWidth: true
        ))
        .disabled(isBusy || fingerprintInfo?.publicKeyData == nil)
        .accessibilityLabel(settings.t("pair.fingerprint.confirm"))
        .accessibilityIdentifier("pair.fingerprint.confirm")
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

    private func prefill() {
        guard !didPrefill else { return }
        didPrefill = true
        if server.isEmpty, !app.lastServerString.isEmpty {
            server = app.lastServerString
        }
        if deviceName.isEmpty {
            deviceName = app.deviceName.isEmpty ? AppModel.defaultDeviceName : app.deviceName
        }
        consumePendingPairingCode(app.pendingPairingCode)
    }

    private func consumePendingPairingCode(_ code: String?) {
        guard let raw = code?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return }
        pairingCode = raw
        app.pendingPairingCode = nil
    }

    private func submitCode() {
        guard !isBusy else { return }
        focusedField = nil
        codeErrorMessage = nil
        let codeValue = pairingCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !codeValue.isEmpty else {
            codeErrorMessage = settings.t("pair.error.invalidPairingCode")
            return
        }
        isSubmittingCode = true
        let nameValue = resolvedDeviceName
        Task {
            do {
                try await app.pair(pairingCode: codeValue, deviceName: nameValue)
                pairingCode = ""
            } catch {
                codeErrorMessage = app.describePairError(error)
            }
            isSubmittingCode = false
        }
    }

    private func fetchFingerprint() {
        guard !isBusy else { return }
        focusedField = nil
        manualErrorMessage = nil
        fingerprintInfo = nil
        let serverValue = server
        isFetchingFingerprint = true
        Task {
            do {
                let info = try await app.fetchServerE2EEInfo(serverInput: serverValue)
                // Discard results if the server field changed while the request was in flight.
                if server == serverValue {
                    fingerprintInfo = info
                }
            } catch {
                if server == serverValue {
                    manualErrorMessage = app.describePairError(error)
                }
            }
            isFetchingFingerprint = false
        }
    }

    private func submitManual() {
        guard !isBusy else { return }
        guard let confirmedKey = fingerprintInfo?.publicKeyData else {
            manualErrorMessage = settings.t("pair.fingerprint.required")
            return
        }
        focusedField = nil
        manualErrorMessage = nil
        isSubmittingManual = true
        let serverValue = server
        let tokenValue = masterToken
        let nameValue = resolvedDeviceName
        Task {
            do {
                try await app.pair(
                    serverInput: serverValue,
                    masterToken: tokenValue,
                    deviceName: nameValue,
                    confirmedPublicKey: confirmedKey
                )
                masterToken = ""
            } catch {
                manualErrorMessage = app.describePairError(error)
            }
            isSubmittingManual = false
        }
    }
}
