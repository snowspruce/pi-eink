import SwiftUI
import PiKit

extension Notification.Name {
    static let piRefreshProjects = Notification.Name("piRefreshProjects")
}

#if os(macOS)
import AppKit

/// macOS menu bar commands: full File / Edit (system) / View / Session / Window / Help
/// coverage. Shortcuts come from `MacMenuSpec` (asserted against the live `NSMenu` by
/// the runtime probe), and session/window actions are routed through focused scene
/// values so a command only ever targets the key window. `⌘,` is intentionally left to
/// the `Settings` scene (no custom binding, no duplicate).
struct MacCommands: Commands {
    let app: AppModel
    let settings: AppSettings
    @FocusedValue(\.macWindowCommands) private var windowCommands
    @FocusedValue(\.macSessionCommands) private var sessionCommands
    @FocusedValue(\.macComposerCommands) private var composerCommands
    @Environment(\.openWindow) private var openWindow

    private func t(_ key: String) -> String {
        MacStrings.string(key, language: settings.effectiveLanguage)
    }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(t("mac.menu.checkForUpdates")) {
                MacUpdater.shared.checkForUpdates()
            }
        }

        CommandGroup(replacing: .newItem) {
            Button(t("mac.menu.newSession")) {
                windowCommands?.newSession()
            }
            .keyboardShortcut(MacMenuSpec.newSession.keyEquivalent, modifiers: MacMenuSpec.newSession.modifiers)
            .disabled(windowCommands == nil || !app.canWrite)

            Button(t("mac.menu.newWindow")) {
                openWindow(id: MacWindowID.main)
            }
            .keyboardShortcut(MacMenuSpec.newWindow.keyEquivalent, modifiers: MacMenuSpec.newWindow.modifiers)

            Divider()

            Button(t("mac.menu.openWeb")) {
                NSWorkspace.shared.open(app.serverURL)
            }
            .keyboardShortcut(MacMenuSpec.openWeb.keyEquivalent, modifiers: MacMenuSpec.openWeb.modifiers)
            .disabled(!app.isPaired)
        }

        CommandGroup(after: .toolbar) {
            Button(t("mac.menu.toggleSidebar")) {
                if let toggle = windowCommands?.toggleSidebar {
                    toggle()
                } else {
                    MacSidebarToggler.toggle()
                }
            }
            .keyboardShortcut(MacMenuSpec.toggleSidebar.keyEquivalent, modifiers: MacMenuSpec.toggleSidebar.modifiers)

            Divider()

            Button(t("mac.menu.refresh")) {
                if let refresh = windowCommands?.refresh {
                    refresh()
                }
                if let refresh = sessionCommands?.refresh {
                    refresh()
                }
                if windowCommands == nil && sessionCommands == nil {
                    NotificationCenter.default.post(name: .piRefreshProjects, object: nil)
                }
            }
            .keyboardShortcut(MacMenuSpec.refresh.keyEquivalent, modifiers: MacMenuSpec.refresh.modifiers)

            Button(t("mac.menu.focusSearch")) {
                windowCommands?.focusSearch()
            }
            .keyboardShortcut(MacMenuSpec.focusSearch.keyEquivalent, modifiers: MacMenuSpec.focusSearch.modifiers)
            .disabled(windowCommands == nil)
        }

        CommandMenu(t("mac.menu.session")) {
            Button(t("mac.menu.send")) {
                composerCommands?.send()
            }
            .keyboardShortcut(MacMenuSpec.send.keyEquivalent, modifiers: MacMenuSpec.send.modifiers)
            .disabled(composerCommands?.canSend != true)

            Button(t("mac.menu.stop")) {
                sessionCommands?.stop()
            }
            .keyboardShortcut(MacMenuSpec.stop.keyEquivalent, modifiers: MacMenuSpec.stop.modifiers)
            .disabled(sessionCommands?.canStop != true)

            Button(t("mac.menu.continue")) {
                sessionCommands?.continueSession()
            }
            .disabled(sessionCommands?.canContinue != true)

            Divider()

            Button(t("mac.menu.queue")) {
                sessionCommands?.toggleQueue()
            }
            .disabled(sessionCommands == nil)

            Button(t("mac.menu.copyLink")) {
                if let copy = sessionCommands?.copyLink {
                    copy()
                } else {
                    windowCommands?.copyLink()
                }
            }
            .keyboardShortcut(MacMenuSpec.copyLink.keyEquivalent, modifiers: MacMenuSpec.copyLink.modifiers)
            .disabled(!(sessionCommands != nil || windowCommands?.hasSession == true))

            Button(t("mac.menu.openInNewWindow")) {
                if let open = sessionCommands?.openInNewWindow {
                    open()
                } else {
                    windowCommands?.openInNewWindow()
                }
            }
            .keyboardShortcut(MacMenuSpec.openInNewWindow.keyEquivalent, modifiers: MacMenuSpec.openInNewWindow.modifiers)
            .disabled(!(sessionCommands != nil || windowCommands?.hasSession == true))

            Divider()

            ForEach(0..<MacMenuSpec.jumpCount, id: \.self) { index in
                Button(String(format: t("mac.menu.sessionN"), index + 1)) {
                    windowCommands?.jump(index)
                }
                .keyboardShortcut(MacMenuSpec.jump(index).keyEquivalent, modifiers: MacMenuSpec.jump(index).modifiers)
                .disabled(windowCommands == nil || (windowCommands?.jumpCount ?? 0) <= index)
            }
        }

        CommandGroup(replacing: .help) {
            Button(t("mac.menu.helpOpenWeb")) {
                NSWorkspace.shared.open(app.serverURL)
            }
            .disabled(!app.isPaired)
        }
    }
}

/// Menu bar extra: pairing status, recent sessions (open in their own window), main
/// window / refresh / settings / quit.
struct MacMenuBarContent: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @ObservedObject private var recent = MacRecentSessionsStore.shared

    private func t(_ key: String) -> String {
        MacStrings.string(key, language: settings.effectiveLanguage)
    }

    var body: some View {
        Text(app.isPaired ? settings.t("mac.paired") : settings.t("mac.unpaired"))
        if app.isPaired {
            Text(app.deviceName)
            Text(app.serverURL.absoluteString)
        }

        Divider()

        Text(t("mac.running.title"))
        if app.runningSessions.isEmpty {
            Text(t("mac.running.empty"))
        } else {
            ForEach(app.runningSessions, id: \.id) { session in
                Button(runningSessionLabel(session)) {
                    openWindow(id: MacWindowID.session, value: session.id)
                    NSApp.activate(ignoringOtherApps: true)
                }

                Button("\(t("mac.menu.stop")) · \(runningSessionLabel(session))") {
                    performRunningAction("stop", session: session)
                }
                .disabled(!canActOnRunningSession(session))

                Button("\(t("mac.menu.continue")) · \(runningSessionLabel(session))") {
                    performRunningAction("continue", session: session)
                }
                .disabled(!canActOnRunningSession(session))
            }
        }

        Divider()

        Text(t("mac.recent.title"))
        if recent.items.isEmpty {
            Text(t("mac.recent.empty"))
        } else {
            ForEach(recent.items, id: \.id) { item in
                Button(sessionLabel(item)) {
                    openWindow(id: MacWindowID.session, value: item.id)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
        }

        Divider()

        Button(settings.t("mac.openWindow")) {
            openWindow(id: MacWindowID.main)
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }) {
                window.makeKeyAndOrderFront(nil)
            }
        }

        Button(settings.t("home.refresh")) {
            NotificationCenter.default.post(name: .piRefreshProjects, object: nil)
        }

        Button(settings.t("mac.settings")) {
            openSettings()
            NSApp.activate(ignoringOtherApps: true)
        }

        Divider()

        Button(settings.t("mac.quit")) {
            NSApp.terminate(nil)
        }
    }

    private func sessionLabel(_ item: MacRecentSession) -> String {
        displayTitle(item.title)
    }

    private func runningSessionLabel(_ session: MacRunningSession) -> String {
        displayTitle(session.title)
    }

    private func displayTitle(_ raw: String) -> String {
        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? settings.t("project.untitled") : title
    }

    /// MenuBarExtra running-session actions reuse `SessionViewModel.performAction`
    /// (same path as the Session menu); disabled for read-only caps, sessions without
    /// a live bridge, an in-flight action, or a view model that is already gone.
    private func canActOnRunningSession(_ session: MacRunningSession) -> Bool {
        guard session.live, !app.isReadOnly else { return false }
        guard let vm = app.runningSessionViewModel(id: session.id) else { return false }
        return vm.busyAction == nil
    }

    private func performRunningAction(_ action: String, session: MacRunningSession) {
        guard let vm = app.runningSessionViewModel(id: session.id) else { return }
        Task { await vm.performAction(action) }
    }
}
#endif
