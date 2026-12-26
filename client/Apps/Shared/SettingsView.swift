import SwiftUI
import PiKit

struct SessionMaintenance {
    let canReload: Bool
    let isBusy: Bool
    let isReloading: Bool
    let onReload: () -> Void
}

struct SettingsView: View {
    var sessionMaintenance: SessionMaintenance? = nil
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appScale) private var scale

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
    @State private var versionInfo: VersionInfo?
    @State private var versionError: String?
    @State private var versionMessage: String?
    @State private var isLoadingVersion = false
    @State private var isReloadingIdle = false
    @State private var hasLoadedVersion = false

    var body: some View {
        DSSheetScaffold(
            title: settings.t("settings.title"),
            doneTitle: settings.t("common.done"),
            doneIdentifier: "settings.done"
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.xl) {
                    appearanceSection
                    versionSection
                    if let sessionMaintenance {
                        sessionSection(sessionMaintenance)
                    }
                    projectRootsSection
                    devicesSection
                    #if os(iOS)
                    notificationsSection
                    #endif
                    accountSection
                    aboutSection
                    logoutSection
                }
                .padding(.horizontal, DSSpacing.gutter)
                .padding(.top, DSSpacing.xs)
                .padding(.bottom, DSSpacing.xxl)
            }
            .toastOverlay($toast)
            .task { await loadRootsIfNeeded() }
            .task { await loadDevicesIfNeeded() }
            .task { await loadVersionIfNeeded() }
            #if os(iOS)
            .task { await app.refreshPushStatus() }
            #endif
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
        VStack(alignment: .leading, spacing: 0) {
            DSSectionHeader(title: settings.t("settings.appearance"))
            menuRow(title: settings.t("settings.theme"), value: settings.themeTitle(settings.theme)) {
                ForEach(AppTheme.allCases) { theme in
                    Button(settings.themeTitle(theme)) { settings.theme = theme }
                }
            }
            menuRow(title: settings.t("settings.language"), value: settings.languageTitle(settings.language)) {
                ForEach(AppLanguage.allCases) { language in
                    Button(settings.languageTitle(language)) { settings.language = language }
                }
            }
            menuRow(title: settings.t("settings.fontScale"), value: settings.fontScaleTitle(settings.fontScale)) {
                ForEach(AppSettings.fontScaleOptions, id: \.self) { value in
                    Button(settings.fontScaleTitle(value)) { settings.fontScale = value }
                }
            }
        }
    }

    private func menuRow<MenuContent: View>(
        title: String,
        value: String,
        @ViewBuilder menu: () -> MenuContent
    ) -> some View {
        Menu {
            menu()
        } label: {
            DSFormRow(label: title) {
                HStack(spacing: DSSpacing.xs) {
                    Text(value)
                        .font(piFont(13, weight: .medium, scale: scale))
                        .foregroundStyle(Color.piAccent)
                    DSIconView(icon: .chevronUpDown, size: .tiny)
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            DSSectionHeader(title: settings.t("settings.account"))
            DSFormRow(label: settings.t("settings.server")) {
                Text(app.serverURL.absoluteString)
                    .font(piFont(13, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            DSFormRow(label: settings.t("settings.deviceName")) {
                Text(app.deviceName)
                    .font(piFont(13, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
            }
            if let deviceId = app.deviceId, !deviceId.isEmpty {
                DSFormRow(label: settings.t("settings.deviceId")) {
                    Text(deviceId)
                        .font(piFont(13, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
            Button {
                showLogoutConfirm = true
            } label: {
                DSLabel(title: settings.t("settings.changeServer"), icon: .arrowTriangleSwap)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .compact))
            .accessibilityLabel(settings.t("settings.changeServer"))
        }
    }

    private var versionSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSSectionHeader(title: settings.t("settings.version.title"))
            DSFormRow(label: settings.t("settings.version.app")) {
                Text(verbatim: appVersion)
                    .font(piFont(13, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .accessibilityIdentifier("settings.version.app")
            }
            if isLoadingVersion && versionInfo == nil {
                HStack(spacing: DSSpacing.sm) {
                    ProgressView().controlSize(.small)
                    Text(settings.t("common.loading"))
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                }
            } else if let info = versionInfo {
                DSFormRow(label: settings.t("settings.version.viewer")) {
                    Text(verbatim: info.viewerRev.isEmpty ? "API v\(info.apiVersion)" : info.viewerRev)
                        .font(piFont(13, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("settings.version.viewer")
                }
                DSFormRow(label: settings.t("settings.version.bridgeProtocol")) {
                    Text(verbatim: "v\(info.bridgeProtocol)")
                        .font(piFont(13, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .accessibilityIdentifier("settings.version.bridgeProtocol")
                }
                if appVersionOutdated(minimum: info.minAppVersion) {
                    DSBanner(
                        icon: .warning,
                        text: String(format: settings.t("settings.version.app.outdated"), info.minAppVersion),
                        color: .piWarning,
                        identifier: "settings.version.appOutdated"
                    )
                }
                let stale = info.sessions.filter(\.legacy)
                let busy = stale.filter(\.busy)
                let reloadable = stale.filter { !$0.busy && $0.canReload }
                if stale.isEmpty {
                    Text(String(format: settings.t("settings.version.sessionsOk"), info.sessions.count))
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .accessibilityIdentifier("settings.version.sessionsOk")
                } else {
                    Text(String(format: settings.t("settings.version.sessionsStale"), stale.count))
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piWarning)
                        .accessibilityIdentifier("settings.version.sessionsStale")
                    Button {
                        Task { await reloadIdleSessions() }
                    } label: {
                        HStack(spacing: DSSpacing.sm) {
                            if isReloadingIdle {
                                ProgressView().controlSize(.small)
                            } else {
                                DSIconView(icon: .refresh, size: .small)
                            }
                            Text(isReloadingIdle
                                 ? settings.t("settings.version.reloading")
                                 : settings.t("settings.version.reloadIdle"))
                                .font(piFont(13, weight: .semibold, scale: scale))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(Color.piAccent)
                        .frame(minHeight: DSHitTarget.minimum)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isReloadingIdle || reloadable.isEmpty || app.isReadOnly)
                    .accessibilityIdentifier("settings.version.reloadIdle")
                    if !busy.isEmpty {
                        Text(String(format: settings.t("settings.version.busySkips"), busy.count))
                            .font(piFont(12, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .accessibilityIdentifier("settings.version.busySkips")
                    }
                }
                if let versionMessage {
                    Text(versionMessage)
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .accessibilityIdentifier("settings.version.message")
                }
            } else if let versionError {
                Text(versionError)
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piDanger)
                    .accessibilityIdentifier("settings.version.error")
            }
            Button {
                Task { await loadVersionInfo() }
            } label: {
                DSLabel(title: settings.t("settings.version.refresh"), icon: .refresh)
            }
            .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .compact))
            .disabled(isLoadingVersion)
            .accessibilityIdentifier("settings.version.refresh")
        }
    }

    private func appVersionOutdated(minimum: String) -> Bool {
        let current = versionParts(appShortVersion)
        let required = versionParts(minimum)
        guard !required.isEmpty, !current.isEmpty else { return false }
        for index in 0..<max(current.count, required.count) {
            let lhs = index < current.count ? current[index] : 0
            let rhs = index < required.count ? required[index] : 0
            if lhs != rhs { return lhs < rhs }
        }
        return false
    }

    private func versionParts(_ raw: String) -> [Int] {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        return cleaned.split(separator: ".").map { part in
            Int(part.prefix { $0.isNumber }) ?? 0
        }
    }

    private var appShortVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    private func loadVersionIfNeeded() async {
        guard !hasLoadedVersion, !isLoadingVersion else { return }
        await loadVersionInfo()
    }

    private func loadVersionInfo() async {
        guard !isLoadingVersion else { return }
        isLoadingVersion = true
        versionError = nil
        defer { isLoadingVersion = false }
        do {
            versionInfo = try await app.api.versionInfo()
            hasLoadedVersion = true
        } catch let error as APIError where error.statusCode == 404 {
            versionError = settings.t("settings.version.serverOld")
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            versionError = APIErrorMessage.describe(error, settings: settings)
        }
    }

    private func reloadIdleSessions() async {
        guard !isReloadingIdle else { return }
        isReloadingIdle = true
        versionMessage = nil
        defer { isReloadingIdle = false }
        do {
            let result = try await app.api.reloadIdleSessions()
            versionMessage = String(
                format: settings.t("settings.version.reloadResult"),
                result.reloaded.count, result.skipped.count, result.failed.count
            )
            toast = ToastMessage(text: versionMessage ?? "", style: result.failed.isEmpty ? .success : .error)
            if !result.reloaded.isEmpty {
                // The bridge schedules its reload after replying; poll until the
                // reloaded sessions report the new protocol (or give up quickly).
                for _ in 0..<8 {
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    await loadVersionInfo()
                    if let info = versionInfo,
                       info.sessions.filter({ result.reloaded.contains($0.id) && $0.legacy }).isEmpty {
                        break
                    }
                }
            }
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            let message = APIErrorMessage.describe(error, settings: settings)
            versionError = message
            toast = ToastMessage(text: message, style: .error)
        }
    }

    private func sessionSection(_ maintenance: SessionMaintenance) -> some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            DSSectionHeader(title: settings.t("settings.session"))
            Button {
                maintenance.onReload()
            } label: {
                DSListRow(
                    title: settings.t("settings.session.reload"),
                    subtitle: maintenance.isBusy
                        ? settings.t("settings.session.busy")
                        : settings.t("settings.session.reloadHint"),
                    icon: .refresh,
                    iconColor: .piAccent
                ) {
                    if maintenance.isReloading {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(maintenance.isBusy || maintenance.isReloading || !maintenance.canReload)
            .accessibilityLabel(settings.t("settings.session.reload"))
            .accessibilityIdentifier("settings.session.reload")
        }
    }

    private var projectRootsSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSSectionHeader(title: settings.t("settings.roots.title"))
            TextEditor(text: $rootsText)
                .font(piFont(13, design: .monospaced, scale: scale))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 96)
                .dsField(minHeight: 96, horizontalPadding: DSSpacing.md, background: .piSurface)
                .disabled(app.isReadOnly)
                .accessibilityIdentifier("settings.roots.editor")
                .overlay(alignment: .topLeading) {
                    if rootsText.isEmpty {
                        Text(settings.t("settings.roots.placeholder"))
                            .font(piFont(13, design: .monospaced, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .padding(.top, DSSpacing.md)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
            if let rootsMessage {
                Text(rootsMessage)
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(rootsMessageIsError ? Color.piDanger : Color.piTextSecondary)
                    .accessibilityIdentifier("settings.roots.message")
            }
            Button {
                Task { await saveRoots() }
            } label: {
                HStack(spacing: DSSpacing.sm) {
                    DSLabel(title: settings.t("settings.roots.save"), icon: .checkmarkCircle)
                    if isSavingRoots {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .compact))
            .disabled(isSavingRoots || app.isReadOnly)
            .accessibilityIdentifier("settings.roots.save")
            Text(settings.t("settings.roots.hint"))
                .font(piFont(12, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
        }
    }

    #if os(iOS)
    private var notificationsSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSSectionHeader(title: settings.t("settings.push.title"))
            DSFormRow(label: settings.t("settings.push.status")) {
                Text(pushStatusText)
                    .font(piFont(13, scale: scale))
                    .foregroundStyle(pushStatusColor)
                    .accessibilityIdentifier("settings.push.status")
            }
            Button {
                app.requestPushAuthorization()
            } label: {
                DSLabel(title: settings.t("settings.push.request"), icon: .bellBadge)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .compact))
            .disabled(!app.isPaired || app.isReadOnly)
            .accessibilityLabel(settings.t("settings.push.request"))
            .accessibilityIdentifier("settings.push.request")
            Button {
                app.disablePush()
            } label: {
                DSLabel(title: settings.t("settings.push.disable"), icon: .close)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(DSQuietButtonStyle(tint: .piDanger, scale: scale, size: .compact))
            .disabled(app.pushStatus == .disabled)
            .accessibilityLabel(settings.t("settings.push.disable"))
            .accessibilityIdentifier("settings.push.disable")
        }
    }

    private var pushStatusText: String {
        if app.isReadOnly { return settings.t("settings.push.status.readonly") }
        switch app.pushStatus {
        case .unknown: return settings.t("settings.push.status.unknown")
        case .notDetermined: return settings.t("settings.push.status.notDetermined")
        case .denied: return settings.t("settings.push.status.denied")
        case .authorized: return settings.t("settings.push.status.authorized")
        case .registered: return settings.t("settings.push.status.registered")
        case .failed: return settings.t("settings.push.status.failed")
        case .disabled: return settings.t("settings.push.status.disabled")
        }
    }

    private var pushStatusColor: Color {
        switch app.pushStatus {
        case .denied, .failed: return .piDanger
        case .registered: return .piSuccess
        default: return .piTextSecondary
        }
    }
    #endif

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSSectionHeader(title: settings.t("settings.devices.title"))
            if devices.isEmpty {
                if isLoadingDevices {
                    HStack(spacing: DSSpacing.md) {
                        ProgressView()
                            .controlSize(.small)
                        Text(settings.t("common.loading"))
                            .font(piFont(13, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                    }
                    .frame(minHeight: DSHitTarget.minimum)
                } else if devicesMessage == nil {
                    Text(settings.t("settings.devices.empty"))
                        .font(piFont(13, scale: scale))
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
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(devicesMessageIsError ? Color.piDanger : Color.piTextSecondary)
                    .accessibilityIdentifier("settings.devices.message")
            }
            Button {
                Task { await loadDevices() }
            } label: {
                HStack(spacing: DSSpacing.sm) {
                    DSLabel(title: settings.t("settings.devices.refresh"), icon: .refresh)
                    if isLoadingDevices {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .compact))
            .disabled(isLoadingDevices || busyDeviceId != nil)
            .accessibilityIdentifier("settings.devices.refresh")
        }
    }

    private func deviceRow(_ device: DeviceInfo) -> some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                Text(device.name.isEmpty ? shortDeviceId(device.id) : device.name)
                    .font(piFont(15, weight: .medium, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                if device.current {
                    Text(settings.t("settings.devices.current"))
                        .font(piFont(11, weight: .semibold, scale: scale))
                        .foregroundStyle(Color.piAccent)
                        .padding(.horizontal, DSSpacing.sm)
                        .padding(.vertical, DSSpacing.xxs)
                        .background(Color.piAccent.opacity(0.12))
                        .clipShape(Capsule())
                        .accessibilityIdentifier("settings.device.current.\(device.id)")
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: DSSpacing.sm) {
                Text(shortDeviceId(device.id))
                    .font(piFont(12, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                Text(verbatim: "·")
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                Text(device.canWrite ? settings.t("settings.devices.capsFull") : settings.t("settings.devices.capsReadonly"))
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .accessibilityIdentifier("settings.device.capsLabel.\(device.id)")
                Spacer(minLength: 0)
            }
            HStack(spacing: DSSpacing.md) {
                if !device.current {
                    Button {
                        Task { await toggleCaps(device) }
                    } label: {
                        HStack(spacing: DSSpacing.xs) {
                            if busyDeviceId == device.id {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                            Text(settings.t("settings.devices.capsToggle"))
                        }
                    }
                    .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .inline))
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
                        DSLabel(title: settings.t("settings.devices.revoke"), icon: .trash)
                    }
                    .buttonStyle(DSQuietButtonStyle(tint: .piDanger, scale: scale, size: .inline))
                    .disabled(busyDeviceId != nil || isLoadingDevices || app.isReadOnly)
                    .accessibilityLabel(settings.t("settings.devices.revoke"))
                    .accessibilityIdentifier("settings.device.revoke.\(device.id)")
                }
            }
        }
        .padding(.vertical, DSSpacing.xs)
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSSectionHeader(title: settings.t("settings.about"))
            Button {
                Task { await clearCache() }
            } label: {
                HStack(spacing: DSSpacing.sm) {
                    DSLabel(title: settings.t("settings.clearCache"), icon: .trash)
                    if isClearingCache {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .compact))
            .disabled(isClearingCache)
            if let cacheMessage {
                Text(cacheMessage)
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
            }
        }
    }

    private var logoutSection: some View {
        Button(role: .destructive) {
            app.logout()
            dismiss()
        } label: {
            DSLabel(title: settings.t("settings.logout"), icon: .logout)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(DSQuietButtonStyle(tint: .piDanger, scale: scale, size: .compact))
        .accessibilityLabel(settings.t("settings.logout"))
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
