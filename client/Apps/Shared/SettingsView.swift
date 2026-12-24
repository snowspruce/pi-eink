import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    @State private var showLogoutConfirm = false
    @State private var cacheMessage: String?
    @State private var isClearingCache = false

    var body: some View {
        NavigationStack {
            Form {
                appearanceSection
                accountSection
                aboutSection
                logoutSection
            }
            .navigationTitle(settings.t("settings.title"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(settings.t("common.done")) { dismiss() }
                }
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
