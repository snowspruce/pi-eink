import SwiftUI

#if os(macOS)
import AppKit
import PiKit
import UniformTypeIdentifiers

extension AppSettings {
    /// macOS desktop-shell string lookup (`MacStrings` keeps the desktop copy separate
    /// from the shared `Localization.swift` table).
    func mt(_ key: String) -> String {
        MacStrings.string(key, language: effectiveLanguage)
    }
}

extension MacShortcut {
    var modifiers: EventModifiers {
        var value: EventModifiers = []
        if command { value.insert(.command) }
        if shift { value.insert(.shift) }
        if option { value.insert(.option) }
        if control { value.insert(.control) }
        return value
    }

    var keyEquivalent: KeyEquivalent {
        KeyEquivalent(Character(key))
    }
}

// MARK: - Focused scene commands (menu routing to the key window only)

/// Window-scoped actions published by the master-detail window
/// (`MacHomeView.focusedSceneValue`). The focused scene value belongs to the key window,
/// so menu commands never act on a background window.
struct MacWindowCommandActions {
    var refresh: () -> Void
    var focusSearch: () -> Void
    var newSession: () -> Void
    var toggleSidebar: () -> Void = {}
    var jump: (Int) -> Void
    var jumpCount: Int
    var copyLink: () -> Void
    var openInNewWindow: () -> Void
    var hasSession: Bool
}

/// Session-scoped actions published by `SessionView` on macOS (works in both the
/// master-detail window and standalone session windows).
struct MacSessionCommandActions {
    var sessionId: String
    var canStop: Bool
    var canContinue: Bool
    var stop: () -> Void
    var continueSession: () -> Void
    var toggleQueue: () -> Void
    var copyLink: () -> Void
    var openInNewWindow: () -> Void
    var refresh: () -> Void
}

/// Composer-scoped action published by `ComposerView` on macOS so ⌘↩ only ever sends
/// the key window's own input (same `canSend` / `send()` path as the send button).
struct MacComposerCommandActions {
    var canSend: Bool
    var send: () -> Void
}

private struct MacWindowCommandsKey: FocusedValueKey {
    typealias Value = MacWindowCommandActions
}

private struct MacSessionCommandsKey: FocusedValueKey {
    typealias Value = MacSessionCommandActions
}

private struct MacComposerCommandsKey: FocusedValueKey {
    typealias Value = MacComposerCommandActions
}

extension FocusedValues {
    var macWindowCommands: MacWindowCommandActions? {
        get { self[MacWindowCommandsKey.self] }
        set { self[MacWindowCommandsKey.self] = newValue }
    }

    var macSessionCommands: MacSessionCommandActions? {
        get { self[MacSessionCommandsKey.self] }
        set { self[MacSessionCommandsKey.self] = newValue }
    }

    var macComposerCommands: MacComposerCommandActions? {
        get { self[MacComposerCommandsKey.self] }
        set { self[MacComposerCommandsKey.self] = newValue }
    }
}

/// Configures the hosting NSWindow for the quiet-console chrome: transparent titlebar
/// with traffic lights kept, hidden title text, and no system toolbar (the sidebar
/// toggle / refresh / new-session actions live in the in-page headers instead of glass
/// toolbar capsules). Applied from RootView so both the main window and standalone
/// session windows get the same chrome.
struct MacWindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        ChromeView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? ChromeView else { return }
        view.configureIfNeeded()
    }

    final class ChromeView: NSView {
        private var configuredWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureIfNeeded()
            DispatchQueue.main.async { [weak self] in self?.configureIfNeeded() }
        }

        func configureIfNeeded() {
            guard let window, window != configuredWindow || window.toolbar != nil else { return }
            configuredWindow = window
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.toolbar = nil
        }
    }
}

enum MacSidebarToggler {
    /// Toggles the sidebar of the key window only (never a background window): SwiftUI's
    /// `NavigationSplitView` is hosted by an `NSSplitViewController` that is not part of
    /// the responder chain, so locate it in the key window and call `toggleSidebar(_:)`
    /// directly before falling back to the responder chain.
    static func toggle() {
        if let split = keyWindowSplitViewController() {
            split.toggleSidebar(nil)
            return
        }
        let action = #selector(NSSplitViewController.toggleSidebar(_:))
        if NSApp.sendAction(action, to: nil, from: nil) { return }
        NSApp.keyWindow?.firstResponder?.tryToPerform(action, with: nil)
    }

    static func keyWindowSplitViewController() -> NSSplitViewController? {
        guard let key = NSApp.keyWindow ?? NSApp.mainWindow,
              let root = key.contentViewController else { return nil }
        return firstSplitViewController(in: root)
    }

    static func firstSplitViewController(in controller: NSViewController?) -> NSSplitViewController? {
        guard let controller else { return nil }
        if let split = controller as? NSSplitViewController { return split }
        for child in controller.children {
            if let found = firstSplitViewController(in: child) { return found }
        }
        return nil
    }
}

// MARK: - Cross-window scene commands (standalone session window → main window)

enum MacSceneCommand: Equatable {
    case newSession
    case focusSearch
}

/// Pending command requested from a window that cannot host the sidebar (standalone
/// session window). The main window consumes it on receive or when it appears, so \⌘N
/// and \⌘K work in every macOS window.
@MainActor
enum MacSceneCommandRouter {
    private static var pending: MacSceneCommand?

    static func request(_ command: MacSceneCommand) {
        pending = command
        NotificationCenter.default.post(name: .piSceneCommandRequested, object: nil)
    }

    static func consume() -> MacSceneCommand? {
        defer { pending = nil }
        return pending
    }

    static func reset() {
        pending = nil
    }
}

extension Notification.Name {
    static let piSceneCommandRequested = Notification.Name("piSceneCommandRequested")
}

@MainActor
final class MacRecentSessionsStore: ObservableObject {
    static let shared = MacRecentSessionsStore()

    private static let storageKey = "pi.mac.recentSessions"

    @Published private(set) var items: [MacRecentSession] = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.items = MacRecentSessions.decode(defaults.data(forKey: Self.storageKey))
    }

    func record(id: String, title: String) {
        let merged = MacRecentSessions.merge(items, id: id, title: title)
        guard merged != items else { return }
        items = merged
        if let data = MacRecentSessions.encode(merged) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

/// Weak owner handle for one on-screen `SessionView` registered in the MenuBarExtra
/// running-session list. Holding the view model weakly prevents the registry from
/// extending a session's lifetime; actions still go through `performAction`.
@MainActor
final class MacRunningSessionOwner {
    weak var viewModel: SessionViewModel?
    var session: MacRunningSession

    init(viewModel: SessionViewModel, session: MacRunningSession) {
        self.viewModel = viewModel
        self.session = session
    }
}

#if DEBUG
/// DEBUG-only runtime probe (`PI_E2E_MAC_PROBE=<path>`): dumps the live `NSMenu` tree,
/// window list, split-view/outline view hierarchy and the `MacLogicSelfCheck` results
/// as JSON so `scripts/gates/g7_macos_desktop.py` can assert the real app's menus,
/// shortcuts and NavigationSplitView without accessibility permissions.
enum MacProbe {
    private static var started = false

    @MainActor
    static func scheduleIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["PI_E2E_MAC_PROBE"], !path.isEmpty, !started else { return }
        started = true
        let delay = Double(env["PI_E2E_MAC_PROBE_DELAY"] ?? "") ?? 3.5
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let payload = snapshot()
            let url = URL(fileURLWithPath: path)
            do {
                let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
                try data.write(to: url, options: .atomic)
            } catch {
                if let data = try? JSONSerialization.data(withJSONObject: ["error": error.localizedDescription]) {
                    try? data.write(to: url, options: .atomic)
                }
            }
        }
    }

    @MainActor
    static func snapshot() -> [String: Any] {
        // `open -n` can leave the isolated probe copy inactive (e.g. right after a
        // headless gate run), which used to make NSApp.keyWindow nil and the sidebar
        // checks see zero rows. Bring the main window forward before sampling.
        focusProbeWindow()
        let menus = dumpMainMenu()
        let entries = flatten(menus)
        let audit: [String: Any] = [
            "duplicates": MacShortcutAudit.duplicateShortcuts(entries),
            "missing": MacShortcutAudit.missingRequirements(entries),
            "settingsCount": MacShortcutAudit.settingsShortcutCount(entries),
            "customReserved": MacShortcutAudit.customReservedViolations(entries),
        ]
        let logicFailures = MacLogicSelfCheck.run()
        var payload: [String: Any] = [
            "menus": menus,
            "audit": audit,
            "windows": windowInfo(),
            "splitView": splitViewInfo() ?? NSNull(),
            "logicFailures": logicFailures,
            "requiredShortcuts": MacMenuSpec.required.map {
                ["actionId": $0.actionId, "shortcut": $0.shortcut.normalized]
            },
        ]
        payload["sidebarToggle"] = sidebarToggleProbe()
        payload["commandRouting"] = commandRoutingProbe()
        return payload
    }

    @MainActor
    private static func focusProbeWindow() {
        let app = NSApplication.shared
        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        app.unhide(nil)
        app.activate(ignoringOtherApps: true)
        // Another GUI process (e.g. a simulator run from a parallel workstream) can hold
        // the foreground for a few seconds after launch; keep retrying instead of
        // sampling a key-window-less app and failing every focused-scene assertion.
        for _ in 0..<150 {
            let candidates = app.windows.filter {
                $0.isVisible && !($0 is NSPanel) && $0.contentViewController != nil
            }
            let window = candidates.first { $0.title == "Pi" }
                ?? candidates.first { $0.frame.width >= 600 }
                ?? candidates.first
            window?.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            if app.isActive && app.keyWindow != nil { break }
        }
    }

    private static var probeLanguage: String {
        Locale.preferredLanguages.first?.hasPrefix("en") == true ? "en" : "zh"
    }

    /// Fires the real "Toggle Sidebar" menu item and reports whether the key window's
    /// split view sidebar collapsed (then toggles it back to leave the layout unchanged).
    @MainActor
    private static func sidebarToggleProbe() -> [String: Any] {
        let title = MacStrings.string("mac.menu.toggleSidebar", language: probeLanguage)
        guard let item = findMenuItem(title: title), let action = item.action else {
            return ["found": false, "title": title]
        }
        let before = sidebarCollapsed()
        NSApp.sendAction(action, to: item.target, from: item)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let after = sidebarCollapsed()
        NSApp.sendAction(action, to: item.target, from: item)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let restored = sidebarCollapsed()
        return [
            "found": true,
            "title": title,
            "before": before as Any,
            "after": after as Any,
            "restored": restored as Any,
        ]
    }

    @MainActor
    private static func sidebarCollapsed() -> Bool? {
        guard let key = NSApp.keyWindow ?? NSApp.mainWindow,
              let root = key.contentViewController else { return nil }
        if let split = firstSplitViewController(in: root) {
            return split.splitViewItems.first?.isCollapsed
        }
        if let split = firstSplitView(in: root.view) {
            let subviews = split.arrangedSubviews
            guard let sidebar = subviews.first else { return nil }
            if subviews.count < 2 { return true }
            if sidebar.isHidden { return true }
            if split.isSubviewCollapsed(sidebar) { return true }
            return sidebar.frame.width <= 1
        }
        return nil
    }

    /// Fires the live menu items for focus-search and refresh to prove the focused
    /// scene values route commands to the key window (first responder lands on the
    /// sidebar search field, refresh keeps the window alive).
    @MainActor
    private static func commandRoutingProbe() -> [String: Any] {
        let focusTitle = MacStrings.string("mac.menu.focusSearch", language: probeLanguage)
        let item = findMenuItem(title: focusTitle)
        let hasAction = item?.action != nil
        let hasTarget = item?.target != nil
        if let item, let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
            // Let SwiftUI install the first responder before sampling it.
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        let responder = NSApp.keyWindow?.firstResponder
        let responderClass = responder.map { String(describing: type(of: $0)) } ?? ""
        return [
            "focusMenuItemFound": item != nil,
            "focusMenuItemTitle": item?.title ?? "",
            "focusMenuHasAction": hasAction,
            "focusMenuHasTarget": hasTarget,
            "firstResponder": responderClass,
            "firstResponderIsText": responder is NSTextView,
        ]
    }

    @MainActor
    private static func findMenuItem(title: String) -> NSMenuItem? {
        func search(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if item.title == title { return item }
                if let submenu = item.submenu, let found = search(submenu) { return found }
            }
            return nil
        }
        guard let main = NSApp.mainMenu else { return nil }
        return search(main)
    }

    @MainActor
    static func dumpMainMenu() -> [[String: Any]] {
        guard let main = NSApp.mainMenu else { return [] }
        return main.items.map { item in
            var node: [String: Any] = ["title": item.title]
            if let submenu = item.submenu {
                node["items"] = dumpItems(submenu)
            }
            return node
        }
    }

    @MainActor
    static func dumpItems(_ menu: NSMenu) -> [[String: Any]] {
        // Ask SwiftUI's menu delegate to populate/validate the items (the state a real
        // menu open would produce) before reading titles, shortcuts and enabled state.
        if let delegate = menu.delegate {
            delegate.menuNeedsUpdate?(menu)
            delegate.menuWillOpen?(menu)
        }
        menu.update()
        return menu.items.map { item in
            var node: [String: Any] = ["title": item.title, "separator": item.isSeparatorItem]
            if let shortcut = normalizedShortcut(item) {
                node["shortcut"] = shortcut
                node["enabled"] = item.isEnabled
            }
            if item.action != nil {
                node["hasAction"] = true
            }
            if let submenu = item.submenu {
                node["items"] = dumpItems(submenu)
            }
            return node
        }
    }

    /// Canonical shortcut form matching `MacShortcut.normalized` (`⌃⌥⇧⌘` + lowercase key).
    @MainActor
    static func normalizedShortcut(_ item: NSMenuItem) -> String? {
        let key = item.keyEquivalent
        guard !key.isEmpty else { return nil }
        let mask = item.keyEquivalentModifierMask
        var text = ""
        if mask.contains(.control) { text += "⌃" }
        if mask.contains(.option) { text += "⌥" }
        if mask.contains(.shift) { text += "⇧" }
        if mask.contains(.command) { text += "⌘" }
        if key.count == 1 {
            return text + key.lowercased()
        }
        return text + key
    }

    private static func customTitles() -> Set<String> {
        var titles = Set<String>()
        for key in [
            "mac.menu.newSession", "mac.menu.newWindow", "mac.menu.openWeb",
            "mac.menu.openInNewWindow", "mac.menu.toggleSidebar", "mac.menu.refresh",
            "mac.menu.focusSearch", "mac.menu.stop", "mac.menu.continue", "mac.menu.queue",
            "mac.menu.send", "mac.menu.copyLink", "mac.menu.helpOpenWeb",
            "mac.menu.checkForUpdates",
        ] {
            titles.formUnion(MacStrings.values(key))
        }
        return titles
    }

    private static func sessionJumpTitles() -> [String] {
        MacStrings.values("mac.menu.sessionN").map { value in
            value.components(separatedBy: "%d").first ?? value
        }
    }

    @MainActor
    private static func flatten(_ menus: [[String: Any]]) -> [MacMenuEntry] {
        let custom = customTitles()
        let jumpPrefixes = sessionJumpTitles().filter { !$0.isEmpty }
        var out: [MacMenuEntry] = []
        for menu in menus {
            let menuTitle = menu["title"] as? String ?? ""
            guard let items = menu["items"] as? [[String: Any]] else { continue }
            for item in items {
                guard let shortcut = item["shortcut"] as? String else { continue }
                let title = item["title"] as? String ?? ""
                let isCustom = custom.contains(title) || jumpPrefixes.contains { title.hasPrefix($0) }
                out.append(MacMenuEntry(menu: menuTitle, title: title, shortcut: shortcut, isCustom: isCustom))
            }
        }
        return out
    }

    @MainActor
    private static func windowInfo() -> [String: Any] {
        let windows = NSApp.windows.filter { !($0 is NSPanel) }
        let visible = windows.filter(\.isVisible)
        return [
            "count": windows.count,
            "visibleCount": visible.count,
            "visibleTitles": visible.map { $0.title },
            "allTitles": windows.map { $0.title },
            "isActive": NSApp.isActive,
            "keyWindowTitle": NSApp.keyWindow?.title ?? "",
            "mainWindowTitle": NSApp.mainWindow?.title ?? "",
        ]
    }

    @MainActor
    private static func splitViewInfo() -> [String: Any]? {
        let candidates = NSApp.windows.filter { !($0 is NSPanel) && $0.contentViewController != nil }
        let ordered = candidates.sorted { ($0.isVisible ? 0 : 1) < ($1.isVisible ? 0 : 1) }
        var diagnostic: [[String: Any]] = []
        for window in ordered {
            guard let root = window.contentViewController else { continue }
            let splitView = firstSplitView(in: root.view)
            diagnostic.append([
                "root": String(describing: type(of: root)),
                "outline": firstOutlineView(in: root.view) != nil,
                "splitView": splitView.map { String(describing: type(of: $0)) } ?? "",
                "splitSubviews": splitView?.arrangedSubviews.count ?? 0,
            ])
            if let split = firstSplitViewController(in: root) {
                return [
                    "found": true,
                    "kind": "splitViewController",
                    "columns": split.splitViewItems.count,
                    "sidebarOutline": firstOutlineView(in: split.view) != nil,
                    "sidebarCollapsed": split.splitViewItems.first?.isCollapsed ?? false,
                    "windowTitle": window.title,
                ]
            }
            if let split = splitView {
                return [
                    "found": true,
                    "kind": "splitView",
                    "columns": split.arrangedSubviews.count,
                    "sidebarOutline": firstOutlineView(in: split) != nil,
                    "windowTitle": window.title,
                ]
            }
        }
        return ["found": false, "windows": diagnostic]
    }

    @MainActor
    private static func firstSplitView(in view: NSView?) -> NSSplitView? {
        guard let view else { return nil }
        if let split = view as? NSSplitView { return split }
        for subview in view.subviews {
            if let found = firstSplitView(in: subview) { return found }
        }
        return nil
    }

    @MainActor
    private static func firstSplitViewController(in controller: NSViewController?) -> NSSplitViewController? {
        guard let controller else { return nil }
        if let split = controller as? NSSplitViewController { return split }
        for child in controller.children {
            if let found = firstSplitViewController(in: child) { return found }
        }
        return nil
    }

    @MainActor
    private static func firstOutlineView(in view: NSView?) -> NSOutlineView? {
        guard let view else { return nil }
        if let outline = view as? NSOutlineView { return outline }
        for subview in view.subviews {
            if let found = firstOutlineView(in: subview) { return found }
        }
        return nil
    }
}
#endif

extension View {
    /// Binds session-scoped menu commands to the focused scene (key window).
    func macSessionFocusedCommands(_ actions: MacSessionCommandActions) -> some View {
        focusedSceneValue(\.macSessionCommands, actions)
    }

    /// Binds composer-scoped menu commands to the focused scene (key window).
    func macComposerFocusedCommands(_ actions: MacComposerCommandActions) -> some View {
        focusedSceneValue(\.macComposerCommands, actions)
    }
}

#else

/// iOS placeholder so shared views (`SessionView`) can call the macOS focused-command
/// hook without conditional modifiers; it is a no-op outside macOS.
struct MacSessionCommandActions {
    var sessionId: String = ""
    var canStop: Bool = false
    var canContinue: Bool = false
    var stop: () -> Void = {}
    var continueSession: () -> Void = {}
    var toggleQueue: () -> Void = {}
    var copyLink: () -> Void = {}
    var openInNewWindow: () -> Void = {}
    var refresh: () -> Void = {}
}

/// iOS placeholder so shared views (`ComposerView`) can publish the macOS ⌘↩ command
/// without conditional modifiers; it is a no-op outside macOS.
struct MacComposerCommandActions {
    var canSend: Bool = false
    var send: () -> Void = {}
}

extension View {
    func macSessionFocusedCommands(_ actions: MacSessionCommandActions) -> some View {
        self
    }

    func macComposerFocusedCommands(_ actions: MacComposerCommandActions) -> some View {
        self
    }
}
#endif
