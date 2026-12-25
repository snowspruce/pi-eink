import SwiftUI
import PiKit

struct SettingsView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    @State private var showLogoutConfirm = false
    @State private var cacheMessage: String?
    @State private var isClearingCache = false
    @State private var rootsText = ""
    @State private var rootsMessage: String?
    @State private var rootsMessageIsError = false
    @State private var isLoadingRoots = false
    @State private var isSavingRoots = false
    @State private var hasLoadedRoots = false
    @State private var devices: [DeviceInfo] = []
    @State private var devicesMessage: String?
    @State private var devicesMessageIsError = false
    @State private var isLoadingDevices = false
    @State private var hasLoadedDevices = false
    @State private var busyDeviceId: String?
    @State private var revokeTarget: DeviceInfo?
    @State private var showRevokeConfirm = false
    @State private var toast: ToastMessage?

    var body: some View {
        NavigationStack {
            Form {
                appearanceSection
                projectRootsSection
                devicesSection
                accountSection
                aboutSection
                logoutSection
            }
            .scrollContentBackground(.hidden)
            .background(Color.piBackground.ignoresSafeArea())
            .navigationTitle(settings.t("settings.title"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(settings.t("common.done")) { dismiss() }
                        .accessibilityIdentifier("settings.done")
                }
            }
            .toastOverlay($toast)
            .task {
                await loadRootsIfNeeded()
                await loadDevicesIfNeeded()
            }
            .alert(
                settings.t("settings.devices.revokeConfirm"),
                isPresented: $showRevokeConfirm,
                presenting: revokeTarget
            ) { device in
                Button(settings.t("settings.devices.revoke"), role: .destructive) {
                    Task { await revoke(device) }
                }
                Button(settings.t("common.cancel"), role: .cancel) {
                    revokeTarget = nil
                }
            } message: { device in
                Text(device.name.isEmpty ? shortDeviceId(device.id) : device.name)
            }
            .confirmationDialog(
                settings.t("settings.logoutConfirm"),
                isPresented: $showLogoutConfirm,
                titleVisibility: .visible
            ) {
                Button(settings.t("settings.changeServer"), role: .destructive) {
                    app.logout()
                    dismiss()
                }
                Button(settings.t("common.cancel"), role: .cancel) {}
            }
        }
    }

    private var appearanceSection: some View {
        Section {
            Picker(settings.t("settings.theme"), selection: $settings.theme) {
                ForEach(AppTheme.allCases) { theme in
                    Text(settings.themeTitle(theme)).tag(theme)
                }
            }
            Picker(settings.t("settings.language"), selection: $settings.language) {
                ForEach(AppLanguage.allCases) { language in
                    Text(settings.languageTitle(language)).tag(language)
                }
            }
            Picker(settings.t("settings.fontScale"), selection: $settings.fontScale) {
                ForEach(AppSettings.fontScaleOptions, id: \.self) { value in
                    Text(settings.fontScaleTitle(value)).tag(value)
                }
            }
        } header: {
            Text(settings.t("settings.appearance"))
        }
    }

    private var accountSection: some View {
        Section {
            LabeledContent(settings.t("settings.server")) {
                Text(app.serverURL.absoluteString)
                    .font(.footnote.monospaced())
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            LabeledContent(settings.t("settings.deviceName")) {
                Text(app.deviceName)
                    .foregroundStyle(Color.piTextSecondary)
            }
            if let deviceId = app.deviceId, !deviceId.isEmpty {
                LabeledContent(settings.t("settings.deviceId")) {
                    Text(deviceId)
                        .font(.footnote.monospaced())
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
            Button {
                showLogoutConfirm = true
            } label: {
                Label(settings.t("settings.changeServer"), systemImage: "arrow.triangle.2.circlepath")
                    .frame(minHeight: 44)
            }
            .accessibilityLabel(settings.t("settings.changeServer"))
        } header: {
            Text(settings.t("settings.account"))
        }
    }

    private var projectRootsSection: some View {
        Section {
            TextEditor(text: $rootsText)
                .font(.footnote.monospaced())
                .frame(minHeight: 96)
                .disabled(app.isReadOnly)
                .accessibilityIdentifier("settings.roots.editor")
                .overlay(alignment: .topLeading) {
                    if rootsText.isEmpty {
                        Text(settings.t("settings.roots.placeholder"))
                            .font(.footnote.monospaced())
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
            if let rootsMessage {
                Text(rootsMessage)
                    .font(.caption)
                    .foregroundStyle(rootsMessageIsError ? Color.red : Color.secondary)
                    .accessibilityIdentifier("settings.roots.message")
            }
            Button {
                Task { await saveRoots() }
            } label: {
                HStack {
                    Label(settings.t("settings.roots.save"), systemImage: "checkmark.circle")
                    if isSavingRoots {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .frame(minHeight: 44)
            }
            .disabled(isSavingRoots || app.isReadOnly)
            .accessibilityIdentifier("settings.roots.save")
        } header: {
            Text(settings.t("settings.roots.title"))
        } footer: {
            Text(settings.t("settings.roots.hint"))
        }
    }

    private var devicesSection: some View {
        Section {
            if devices.isEmpty {
                if isLoadingDevices {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(settings.t("common.loading"))
                            .foregroundStyle(Color.piTextSecondary)
                    }
                } else if devicesMessage == nil {
                    Text(settings.t("settings.devices.empty"))
                        .font(.footnote)
                        .foregroundStyle(Color.piTextSecondary)
                        .accessibilityIdentifier("settings.devices.empty")
                }
            } else {
                ForEach(devices) { device in
                    deviceRow(device)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("settings.device.\(device.id)")
                }
            }
            if let devicesMessage {
                Text(devicesMessage)
                    .font(.caption)
                    .foregroundStyle(devicesMessageIsError ? Color.red : Color.secondary)
                    .accessibilityIdentifier("settings.devices.message")
            }
            Button {
                Task { await loadDevices() }
            } label: {
                HStack {
                    Label(settings.t("settings.devices.refresh"), systemImage: "arrow.clockwise")
                    if isLoadingDevices {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .frame(minHeight: 44)
            }
            .disabled(isLoadingDevices || busyDeviceId != nil)
            .accessibilityIdentifier("settings.devices.refresh")
        } header: {
            Text(settings.t("settings.devices.title"))
        }
    }

    private func deviceRow(_ device: DeviceInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(device.name.isEmpty ? shortDeviceId(device.id) : device.name)
                    .font(.body)
                if device.current {
                    Text(settings.t("settings.devices.current"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12))
                        .clipShape(Capsule())
                        .accessibilityIdentifier("settings.device.current.\(device.id)")
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Text(shortDeviceId(device.id))
                    .font(.caption.monospaced())
                    .foregroundStyle(Color.piTextSecondary)
                Text(verbatim: "·")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Text(device.canWrite ? settings.t("settings.devices.capsFull") : settings.t("settings.devices.capsReadonly"))
                    .font(.caption)
                    .foregroundStyle(Color.piTextSecondary)
                    .accessibilityIdentifier("settings.device.capsLabel.\(device.id)")
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                if !device.current {
                    Button {
                        Task { await toggleCaps(device) }
                    } label: {
                        HStack(spacing: 4) {
                            if busyDeviceId == device.id {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                            Text(settings.t("settings.devices.capsToggle"))
                        }
                        .font(.caption)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 6)
                    }
                    .buttonStyle(.bordered)
                    .disabled(busyDeviceId != nil || isLoadingDevices || app.isReadOnly)
                    .accessibilityLabel(settings.t("settings.devices.capsToggle"))
                    .accessibilityIdentifier("settings.device.caps.\(device.id)")
                }

                Spacer(minLength: 0)

                if !device.current {
                    Button(role: .destructive) {
                        revokeTarget = device
                        showRevokeConfirm = true
                    } label: {
                        Label(settings.t("settings.devices.revoke"), systemImage: "trash")
                            .font(.caption)
                            .frame(minHeight: 44)
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.bordered)
                    .disabled(busyDeviceId != nil || isLoadingDevices || app.isReadOnly)
                    .accessibilityLabel(settings.t("settings.devices.revoke"))
                    .accessibilityIdentifier("settings.device.revoke.\(device.id)")
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var aboutSection: some View {
        Section {
            Button {
                Task { await clearCache() }
            } label: {
                HStack {
                    Label(settings.t("settings.clearCache"), systemImage: "trash")
                    if isClearingCache {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .frame(minHeight: 44)
            }
            .disabled(isClearingCache)
            if let cacheMessage {
                Text(cacheMessage)
                    .font(.caption)
                    .foregroundStyle(Color.piTextSecondary)
            }
            LabeledContent(settings.t("settings.version")) {
                Text(verbatim: appVersion)
                    .foregroundStyle(Color.piTextSecondary)
            }
        } header: {
            Text(settings.t("settings.about"))
        }
    }

    private var logoutSection: some View {
        Section {
            Button(role: .destructive) {
                app.logout()
                dismiss()
            } label: {
                Label(settings.t("settings.logout"), systemImage: "rectangle.portrait.and.arrow.right")
                    .frame(minHeight: 44)
            }
            .accessibilityLabel(settings.t("settings.logout"))
        }
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    private func loadRootsIfNeeded() async {
        guard !hasLoadedRoots, !isLoadingRoots else { return }
        isLoadingRoots = true
        defer { isLoadingRoots = false }
        do {
            let page = try await app.api.projectsPage(limit: 1)
            rootsText = page.roots.joined(separator: "\n")
            rootsMessage = nil
            rootsMessageIsError = false
            hasLoadedRoots = true
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            rootsMessage = APIErrorMessage.describe(error, settings: settings)
            rootsMessageIsError = true
        }
    }

    private func saveRoots() async {
        let paths = rootsText
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !paths.isEmpty else {
            let message = settings.t("settings.roots.empty")
            rootsMessage = message
            rootsMessageIsError = true
            return
        }
        guard !isSavingRoots else { return }
        isSavingRoots = true
        defer { isSavingRoots = false }
        do {
            let saved = try await app.api.setProjectRoots(paths)
            rootsText = saved.joined(separator: "\n")
            rootsMessage = settings.t("settings.roots.saved")
            rootsMessageIsError = false
            toast = ToastMessage(text: settings.t("settings.roots.saved"), style: .success)
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            let message = APIErrorMessage.describe(error, settings: settings)
            rootsMessage = message
            rootsMessageIsError = true
            toast = ToastMessage(text: message, style: .error)
        }
    }

    private func shortDeviceId(_ id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 8 { return trimmed }
        return String(trimmed.prefix(8))
    }

    private func loadDevicesIfNeeded() async {
        guard !hasLoadedDevices, !isLoadingDevices else { return }
        await loadDevices()
    }

    private func loadDevices() async {
        guard !isLoadingDevices, busyDeviceId == nil else { return }
        isLoadingDevices = true
        defer { isLoadingDevices = false }
        do {
            devices = try await app.api.devices()
            hasLoadedDevices = true
            devicesMessage = nil
            devicesMessageIsError = false
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            let detail = APIErrorMessage.describe(error, settings: settings)
            devicesMessage = "\(settings.t("settings.devices.loadFailed")): \(detail)"
            devicesMessageIsError = true
        }
    }

    private func toggleCaps(_ device: DeviceInfo) async {
        guard busyDeviceId == nil else { return }
        let next = device.canWrite ? "readonly" : "full"
        busyDeviceId = device.id
        defer { busyDeviceId = nil }
        do {
            let updated = try await app.api.setDeviceCaps(id: device.id, caps: next)
            if let index = devices.firstIndex(where: { $0.id == device.id }) {
                devices[index] = updated
            } else {
                devices.append(updated)
            }
            let label = updated.canWrite
                ? settings.t("settings.devices.capsFull")
                : settings.t("settings.devices.capsReadonly")
            let message = "\(settings.t("settings.devices.capsUpdated")): \(label)"
            devicesMessage = message
            devicesMessageIsError = false
            toast = ToastMessage(text: message, style: .success)
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            let message = APIErrorMessage.describe(error, settings: settings)
            devicesMessage = message
            devicesMessageIsError = true
            toast = ToastMessage(text: message, style: .error)
        }
    }

    private func revoke(_ device: DeviceInfo) async {
        guard busyDeviceId == nil else { return }
        revokeTarget = nil
        busyDeviceId = device.id
        defer { busyDeviceId = nil }
        do {
            let result = try await app.api.revokeDevice(id: device.id)
            guard result.ok else {
                let message = result.msg.isEmpty
                    ? settings.t("settings.devices.revokeFailed")
                    : result.msg
                devicesMessage = message
                devicesMessageIsError = true
                toast = ToastMessage(text: message, style: .error)
                return
            }
            if let refreshed = try? await app.api.devices() {
                devices = refreshed
            } else {
                devices.removeAll { $0.id == device.id }
            }
            let message = settings.t("settings.devices.revoked")
            devicesMessage = message
            devicesMessageIsError = false
            toast = ToastMessage(text: message, style: .success)
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            let message = APIErrorMessage.describe(error, settings: settings)
            devicesMessage = message
            devicesMessageIsError = true
            toast = ToastMessage(text: message, style: .error)
        }
    }

    private func clearCache() async {
        isClearingCache = true
        defer { isClearingCache = false }
        do {
            try await app.cache.clearAll()
            cacheMessage = settings.t("settings.cacheCleared")
        } catch {
            cacheMessage = error.localizedDescription
        }
    }
}
