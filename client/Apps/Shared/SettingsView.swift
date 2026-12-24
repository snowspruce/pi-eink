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
    @State private var toast: ToastMessage?

    var body: some View {
        NavigationStack {
            Form {
                appearanceSection
                projectRootsSection
                accountSection
                aboutSection
                logoutSection
            }
            .navigationTitle(settings.t("settings.title"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(settings.t("common.done")) { dismiss() }
                        .accessibilityIdentifier("settings.done")
                }
            }
            .toastOverlay($toast)
            .task { await loadRootsIfNeeded() }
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
            Toggle(settings.t("settings.showThinking"), isOn: $settings.showThinking)
        } header: {
            Text(settings.t("settings.appearance"))
        }
    }

    private var accountSection: some View {
        Section {
            LabeledContent(settings.t("settings.server")) {
                Text(app.serverURL.absoluteString)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            LabeledContent(settings.t("settings.deviceName")) {
                Text(app.deviceName)
                    .foregroundStyle(.secondary)
            }
            if let deviceId = app.deviceId, !deviceId.isEmpty {
                LabeledContent(settings.t("settings.deviceId")) {
                    Text(deviceId)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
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
            .disabled(isSavingRoots)
            .accessibilityIdentifier("settings.roots.save")
        } header: {
            Text(settings.t("settings.roots.title"))
        } footer: {
            Text(settings.t("settings.roots.hint"))
        }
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
                    .foregroundStyle(.secondary)
            }
            LabeledContent(settings.t("settings.version")) {
                Text(verbatim: appVersion)
                    .foregroundStyle(.secondary)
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
