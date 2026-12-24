import SwiftUI
import PiKit

extension Notification.Name {
    static let piRefreshProjects = Notification.Name("piRefreshProjects")
}

#if os(macOS)
import AppKit

/// macOS 菜单栏命令：移除「新建窗口」，新增 Pi 菜单。
struct MacCommands: Commands {
    let app: AppModel
    let settings: AppSettings

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}

        CommandMenu("Pi") {
            Button(settings.t("home.refresh")) {
                NotificationCenter.default.post(name: .piRefreshProjects, object: nil)
            }
            .keyboardShortcut("r", modifiers: .command)

            Button(settings.t("mac.openWeb")) {
                NSWorkspace.shared.open(app.serverURL)
            }
            .disabled(!app.isPaired)

            Divider()

            SettingsLink {
                Text("\(settings.t("home.settings"))…")
            }
            .keyboardShortcut(",", modifiers: .command)
        }
    }
}

/// 菜单栏常驻面板内容。
struct MacMenuBarContent: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Text(app.isPaired ? settings.t("mac.paired") : settings.t("mac.unpaired"))
        if app.isPaired {
            Text(app.deviceName)
            Text(app.serverURL.absoluteString)
        }

        Divider()

        Button(settings.t("mac.openWindow")) {
            openWindow(id: "main")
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
}
#endif
