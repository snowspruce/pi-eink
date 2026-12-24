import SwiftUI
import PiKit

@main
struct PiApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var app: AppModel

    init() {
        let settings = AppSettings()
        _settings = StateObject(wrappedValue: settings)
        _app = StateObject(wrappedValue: AppModel(settings: settings))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(settings)
        }
        #if os(macOS)
        .defaultSize(width: 620, height: 780)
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
