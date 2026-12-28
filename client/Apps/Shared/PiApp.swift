import SwiftUI
import PiKit
#if os(iOS)
import UIKit
#endif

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
        #if os(macOS)
        // Touch the shared Sparkle updater at launch so automatic checks start even
        // before the user opens the app menu.
        _ = MacUpdater.shared
        #endif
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
        .defaultSize(width: 1120, height: 760)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            MacCommands(app: app, settings: settings)
        }
        #endif

        #if os(macOS)
        /// One window per session (`openWindow(id: "session", value: <id>)`); the system
        /// restores the open session windows on relaunch via value-based scene restoration.
        WindowGroup(id: MacWindowID.session, for: String.self) { $sessionId in
            RootView(sessionWindowId: sessionId)
                .environmentObject(app)
                .environmentObject(settings)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active || phase == .background {
                        app.scheduleBackgroundRefresh()
                    }
                }
        }
        .defaultSize(width: 760, height: 840)
        #endif

        #if os(macOS)
        Settings {
            SettingsView()
                .environmentObject(app)
                .environmentObject(settings)
        }

        MenuBarExtra("Pi", systemImage: DSIcon.terminal.systemName) {
            MacMenuBarContent()
                .environmentObject(app)
                .environmentObject(settings)
        }
        #endif
    }
}

struct RootView: View {
    /// macOS: non-nil when hosted in a value-based session window.
    var sessionWindowId: String? = nil

    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dynamicTypeSize) private var systemDynamicTypeSize

    /// Dynamic Type boundary: system sizes above `.accessibility3` are clamped so the
    /// layout stays usable, and the in-app size slider multiplies the bounded factor.
    private var boundedDynamicType: DynamicTypeSize {
        min(effectiveSystemDynamicType, .accessibility3)
    }

    private var effectiveSystemDynamicType: DynamicTypeSize {
        #if DEBUG
        if let override = A11yDebugOverrides.dynamicTypeSize {
            return override
        }
        #endif
        return systemDynamicTypeSize
    }

    private var effectiveScale: CGFloat {
        PiFontMetrics.effectiveScale(
            appScale: CGFloat(settings.fontScale),
            dynamicTypeSize: boundedDynamicType
        )
    }

    var body: some View {
        ReduceMotionBridge {
            Group {
                if app.isPaired {
                    #if os(macOS)
                    if let sessionWindowId, !sessionWindowId.isEmpty {
                        MacSessionWindowView(sessionId: sessionWindowId)
                    } else {
                        HomeView(api: app.api)
                            .id(app.sessionGeneration)
                    }
                    #else
                    HomeView(api: app.api)
                        .id(app.sessionGeneration)
                    #endif
                } else {
                    PairView()
                }
            }
            .overlay(alignment: .topLeading) { debugProbeOverlay }
        }
        .frame(minWidth: minWindowWidth, minHeight: minWindowHeight)
        #if os(macOS)
        .background(MacWindowChrome())
        #endif
        .preferredColorScheme(settings.theme.colorScheme)
        .dynamicTypeSize(boundedDynamicType)
        .environment(\.appScale, effectiveScale)
        .tint(Color.piAccent)
        .onOpenURL { url in
            app.handleIncomingURL(url)
        }
        .task(id: app.isPaired) {
            if app.isPaired {
                app.scheduleBackgroundRefresh()
                await app.refreshMe()
                #if os(iOS)
                app.syncPushRegistration()
                #endif
            }
        }
        .task {
            #if DEBUG
            #if os(macOS)
            MacProbe.scheduleIfRequested()
            #endif
            #endif
        }
    }

    @ViewBuilder
    private var debugProbeOverlay: some View {
        #if DEBUG
        A11yProbeOverlay()
        #endif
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

/// Bridges the system Reduce Motion setting into `\.piReduceMotion`, with a DEBUG-only
/// override (`PI_E2E_REDUCE_MOTION=1`) so the XCUITest gate can prove animations fall
/// back to static frames on simulator.
private struct ReduceMotionBridge<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    private var effective: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["PI_E2E_REDUCE_MOTION"] == "1" {
            return true
        }
        #endif
        return systemReduceMotion
    }

    var body: some View {
        content.environment(\.piReduceMotion, effective)
    }
}

#if DEBUG
/// DEBUG-only test hooks (`PI_E2E_DYNAMIC_TYPE=accessibility5` etc) mirroring the
/// existing fixture env pattern so UI tests can exercise the Dynamic Type boundary
/// without changing the simulator's system setting.
enum A11yDebugOverrides {
    static var dynamicTypeSize: DynamicTypeSize? {
        guard let raw = ProcessInfo.processInfo.environment["PI_E2E_DYNAMIC_TYPE"] else { return nil }
        switch raw {
        case "xSmall": return .xSmall
        case "small": return .small
        case "medium": return .medium
        case "large": return .large
        case "xLarge": return .xLarge
        case "xxLarge": return .xxLarge
        case "xxxLarge": return .xxxLarge
        case "accessibility1": return .accessibility1
        case "accessibility2": return .accessibility2
        case "accessibility3": return .accessibility3
        case "accessibility4": return .accessibility4
        case "accessibility5": return .accessibility5
        default: return nil
        }
    }
}

/// Hidden accessibility/layout probe (`PI_E2E_A11Y_PROBE=1` etc). XCUITests read its
/// `accessibilityLabel` values to assert layout caps, Dynamic Type clamping, contrast
/// token ratios, Reduce Motion and haptic feedback without pixel inspection.
private struct A11yProbeOverlay: View {
    static let enabled: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["PI_E2E_A11Y_PROBE"] == "1"
            || env["PI_E2E_LAYOUT_PROBE"] == "1"
            || env["PI_E2E_HAPTIC_PROBE"] == "1"
            || env["PI_E2E_MARKDOWN_CACHE_PROBE"] == "1"
    }()

    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    @Environment(\.appScale) private var appScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.piReduceMotion) private var reduceMotion
    @ObservedObject private var haptics = HapticProbe.shared

    var body: some View {
        if Self.enabled {
            GeometryReader { geo in
                VStack(alignment: .leading, spacing: 0) {
                    probe("debug.layout", layoutValue(size: geo.size))
                    probe("debug.reduceMotion", reduceMotion ? "1" : "0")
                    probe("debug.haptic", haptics.lastTag)
                    if ProcessInfo.processInfo.environment["PI_E2E_MARKDOWN_CACHE_PROBE"] == "1" {
                        // Cache counters change without SwiftUI state; a periodic refresh
                        // keeps the probe label current while the test changes scale.
                        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                            probe("debug.markdownCache", MarkdownRenderCache.debugSummary())
                        }
                    }
                    probe("code.contrast.light", String(format: "%.2f", CodeHighlighter.minimumContrast(dark: false)))
                    probe("code.contrast.dark", String(format: "%.2f", CodeHighlighter.minimumContrast(dark: true)))
                    probe("a11y.bg.light", String(format: "%06X", PiContrast.backgroundHex(dark: false, surface: false)))
                    probe("a11y.bg.dark", String(format: "%06X", PiContrast.backgroundHex(dark: true, surface: false)))
                    probe("a11y.bg.surfaceLight", String(format: "%06X", PiContrast.backgroundHex(dark: false, surface: true)))
                    probe("a11y.bg.surfaceDark", String(format: "%06X", PiContrast.backgroundHex(dark: true, surface: true)))
                    probe("a11y.bg.elevatedLight", String(format: "%06X", PiContrast.elevatedHex(dark: false)))
                    probe("a11y.bg.elevatedDark", String(format: "%06X", PiContrast.elevatedHex(dark: true)))
                    probe("a11y.font.category", String(describing: dynamicTypeSize))
                    probe("a11y.font.scale", String(format: "%.2f", Double(appScale)))
                    probe(
                        "a11y.font.body",
                        String(format: "%.2f", Double(PiFontMetrics.fontSize(base: 15, scale: appScale)))
                    )
                    probe(
                        "a11y.font.code",
                        String(format: "%.2f", Double(PiFontMetrics.fontSize(base: 12.5, scale: appScale, design: .monospaced)))
                    )
                    ForEach(Array(PiPalette.buttonPairs.enumerated()), id: \.offset) { item in
                        probe(
                            "a11y.button.\(item.element.name).light",
                            String(format: "%.2f", PiContrast.buttonRatio(
                                background: item.element.background,
                                foreground: item.element.foreground,
                                dark: false
                            ))
                        )
                        probe(
                            "a11y.button.\(item.element.name).dark",
                            String(format: "%.2f", PiContrast.buttonRatio(
                                background: item.element.background,
                                foreground: item.element.foreground,
                                dark: true
                            ))
                        )
                    }
                    ForEach(Array(PiPalette.contrastTokens.enumerated()), id: \.offset) { item in
                        probe(
                            "a11y.contrast.\(item.element.name).light",
                            String(format: "%.2f", PiContrast.minimumRatio(for: item.element.pair, dark: false))
                        )
                        probe(
                            "a11y.contrast.\(item.element.name).dark",
                            String(format: "%.2f", PiContrast.minimumRatio(for: item.element.pair, dark: true))
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .allowsHitTesting(false)
            }
        }
    }

    private func probe(_ identifier: String, _ value: String) -> some View {
        Text(value)
            .font(.system(size: 1))
            .frame(width: 1, height: 1)
            .opacity(0.01)
            .allowsHitTesting(false)
            .accessibilityLabel(value)
            .accessibilityIdentifier(identifier)
    }

    private func layoutValue(size: CGSize) -> String {
        let orientation = size.width > size.height ? "landscape" : "portrait"
        let content = Int(
            PiLayout.contentMaxWidth(
                width: size.width,
                height: size.height,
                horizontalSizeClass: hSize,
                verticalSizeClass: vSize
            ).rounded()
        )
        let editorMax = Int(PiLayout.editorMaxHeight(verticalSizeClass: vSize))
        return "idiom=\(platformIdiom());h=\(sizeClassValue(hSize));v=\(sizeClassValue(vSize));orientation=\(orientation);width=\(Int(size.width.rounded()));height=\(Int(size.height.rounded()));content=\(content);editorMax=\(editorMax)"
    }

    private func sizeClassValue(_ sizeClass: UserInterfaceSizeClass?) -> String {
        switch sizeClass {
        case .some(.regular): return "regular"
        case .some(.compact): return "compact"
        default: return "none"
        }
    }

    private func platformIdiom() -> String {
        #if os(iOS)
        switch UIDevice.current.userInterfaceIdiom {
        case .pad: return "pad"
        case .phone: return "phone"
        default: return "ios"
        }
        #else
        return "mac"
        #endif
    }
}
#endif
