import SwiftUI
import PiKit

@main
struct PiApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var settings: AppSettings
    @StateObject private var app: AppModel

    init() {
        let settings = AppSettings()
        _settings = StateObject(wrappedValue: settings)
        _app = StateObject(wrappedValue: AppModel(settings: settings))
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                .environmentObject(app)
                .environmentObject(settings)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active || phase == .background {
                        app.scheduleBackgroundRefresh()
                    }
                }
        }
        #if os(macOS)
        .defaultSize(width: 620, height: 780)
        .commands {
            MacCommands(app: app, settings: settings)
        }
        #endif

        #if os(macOS)
        Settings {
            SettingsView()
                .environmentObject(app)
                .environmentObject(settings)
        }

        MenuBarExtra("Pi", systemImage: "terminal") {
            MacMenuBarContent()
                .environmentObject(app)
                .environmentObject(settings)
        }
        #endif
    }
}

struct RootView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Group {
            if app.isPaired {
                HomeView(api: app.api)
                    .id(app.sessionGeneration)
            } else {
                PairView()
            }
        }
        .frame(minWidth: minWindowWidth, minHeight: minWindowHeight)
        .preferredColorScheme(settings.theme.colorScheme)
        .dynamicTypeSize(settings.dynamicTypeSize)
        .environment(\.appScale, CGFloat(settings.fontScale))
        .tint(.accentColor)
        .onOpenURL { url in
            app.handleIncomingURL(url)
        }
        .task(id: app.isPaired) {
            if app.isPaired {
                app.scheduleBackgroundRefresh()
                await app.refreshMe()
            }
        }
    }

    private var minWindowWidth: CGFloat? {
        #if os(macOS)
        return 420
        #else
        return nil
        #endif
    }

    private var minWindowHeight: CGFloat? {
        #if os(macOS)
        return 520
        #else
        return nil
        #endif
    }
}
