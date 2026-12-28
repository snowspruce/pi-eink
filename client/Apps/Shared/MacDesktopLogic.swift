#if os(macOS)
import Foundation

// macOS desktop shell pure logic (sidebar selection / window restore codec, menu +
// shortcut spec and audit, drag-drop link resolution, recent sessions). No SwiftUI or
// PiKit dependency so `scripts/gates/g7_macos_desktop.py` can compile this file with a
// standalone harness and assert every rule without an Xcode test target.

// MARK: - Window / scene identifiers

enum MacWindowID {
    static let main = "main"
    static let session = "session"
}

// MARK: - Sidebar selection + window restore codec

/// Sidebar selection for the macOS master-detail window. `storageKey` is persisted with
/// `@SceneStorage` so window restoration reopens on the same project/session.
enum MacSelection: Hashable, Codable, Equatable {
    case workbench
    case project(path: String)
    case session(id: String, title: String)

    var sessionId: String? {
        if case .session(let id, _) = self { return id }
        return nil
    }

    var projectPath: String? {
        if case .project(let path) = self { return path }
        return nil
    }

    var title: String {
        switch self {
        case .workbench: return "Workbench"
        case .project(let path): return path
        case .session(_, let title): return title
        }
    }

    /// JSON string (stable across launches, no delimiter collisions for paths that
    /// contain `:` / `|`).
    var storageKey: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self),
              let text = String(data: data, encoding: .utf8)
        else {
            return ""
        }
        return text
    }

    init?(storageKey: String) {
        let trimmed = storageKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        guard let decoded = try? JSONDecoder().decode(MacSelection.self, from: data) else { return nil }
        switch decoded {
        case .workbench:
            break
        case .project(let path):
            guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        case .session(let id, _):
            guard MacSessionID.isValid(id) else { return nil }
        }
        self = decoded
    }
}

/// Mirrors `PiKit.DeepLink` session id rules (charset / length / no traversal) without
/// importing PiKit, so dropped links are validated before they reach the sidebar.
enum MacSessionID {
    static let maxLength = 128
    static let allowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
    )

    static func isValid(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == raw, trimmed.count <= maxLength else { return false }
        guard trimmed != ".", trimmed != ".." else { return false }
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}

// MARK: - Detail identity (project switch must never reuse state)

enum MacDetailIdentity {
    /// Identity for the project detail pane. `MacHomeView` applies this as `.id(...)` so
    /// switching projects in the sidebar recreates `MacProjectPane` (its `sessions` /
    /// `error` state and `.task`) instead of showing the previous project's sessions.
    static func project(path: String) -> String {
        "project:\(path)"
    }

    static let workbench = "workbench"
}

// MARK: - Session link builder (share / copy / drop)

enum MacSessionLink {
    /// Builds `<server>/?s=<sessionId>` (trims trailing slashes, percent-encodes the id).
    static func url(serverURL: URL, sessionId: String) -> URL? {
        guard MacSessionID.isValid(sessionId) else { return nil }
        var base = serverURL.absoluteString
        while base.hasSuffix("/") {
            base.removeLast()
        }
        guard var components = URLComponents(string: base + "/") else { return nil }
        components.queryItems = [URLQueryItem(name: "s", value: sessionId)]
        return components.url
    }
}

// MARK: - Sidebar ordering / ⌘1–⌘9 jump

enum MacSidebarItem: Hashable, Equatable {
    case project(path: String, name: String, live: Bool)
    case tempSession(id: String, title: String)

    var selection: MacSelection {
        switch self {
        case .project(let path, _, _):
            return .project(path: path)
        case .tempSession(let id, let title):
            return .session(id: id, title: title)
        }
    }
}

enum MacSidebarOrder {
    /// Sidebar order = projects (live first, then localized name/path, stable) followed
    /// by temp sessions. The sidebar renders this order and `⌘1`–`⌘9` map onto its first
    /// nine entries.
    static func orderedProjectIndices(projects: [(path: String, name: String, live: Bool)]) -> [Int] {
        projects.enumerated().sorted { lhs, rhs in
            if lhs.element.live != rhs.element.live { return lhs.element.live }
            let l = lhs.element.name.lowercased()
            let r = rhs.element.name.lowercased()
            if l != r { return l < r }
            if lhs.element.path != rhs.element.path { return lhs.element.path < rhs.element.path }
            return lhs.offset < rhs.offset
        }.map(\.offset)
    }

    static func items(
        projects: [(path: String, name: String, live: Bool)],
        tempSessions: [(id: String, title: String)]
    ) -> [MacSidebarItem] {
        let order = orderedProjectIndices(projects: projects)
        let projectItems = order.map { index -> MacSidebarItem in
            let item = projects[index]
            return .project(path: item.path, name: item.name, live: item.live)
        }
        let tempItems = tempSessions.map { MacSidebarItem.tempSession(id: $0.id, title: $0.title) }
        return projectItems + tempItems
    }

    /// 0-based index for `⌘1`–`⌘9`; out-of-range indices return nil so the menu item
    /// is disabled instead of jumping to the wrong row.
    static func selection(forIndex index: Int, items: [MacSidebarItem]) -> MacSelection? {
        guard index >= 0, index < min(items.count, 9) else { return nil }
        return items[index].selection
    }
}

// MARK: - Shortcuts + menu spec / audit

struct MacShortcut: Equatable, Hashable {
    let key: String
    var command: Bool = true
    var shift: Bool = false
    var option: Bool = false
    var control: Bool = false

    /// Canonical text form shared with the runtime `NSMenu` dump (`⌃⌥⇧⌘` order).
    var normalized: String {
        var text = ""
        if control { text += "⌃" }
        if option { text += "⌥" }
        if shift { text += "⇧" }
        if command { text += "⌘" }
        return text + key.lowercased()
    }

    static func command(_ key: String, shift: Bool = false, option: Bool = false, control: Bool = false) -> MacShortcut {
        MacShortcut(key: key, command: true, shift: shift, option: option, control: control)
    }
}

struct MacMenuRequirement: Equatable {
    let actionId: String
    let shortcut: MacShortcut
    let titleKey: String
}

/// Canonical macOS menu shortcut table. `MacCommands` builds its items from these
/// values and the runtime probe asserts the live `NSMenu` matches them.
enum MacMenuSpec {
    static let newSession = MacShortcut.command("n")
    static let newWindow = MacShortcut.command("n", shift: true)
    static let openWeb = MacShortcut.command("o", shift: true)
    static let refresh = MacShortcut.command("r")
    static let focusSearch = MacShortcut.command("k")
    static let toggleSidebar = MacShortcut.command("s", control: true)
    static let stop = MacShortcut.command(".")
    /// Return key equivalent is `"\r"` (NSMenu renders `↩`); `↩` itself would never bind.
    static let send = MacShortcut.command("\r")
    static let copyLink = MacShortcut.command("c", option: true)
    static let openInNewWindow = MacShortcut.command("o", option: true)

    static func jump(_ index: Int) -> MacShortcut {
        MacShortcut.command("\(index + 1)")
    }

    static let jumpCount = 9

    static let required: [MacMenuRequirement] = [
        MacMenuRequirement(actionId: "file.newSession", shortcut: newSession, titleKey: "mac.menu.newSession"),
        MacMenuRequirement(actionId: "file.newWindow", shortcut: newWindow, titleKey: "mac.menu.newWindow"),
        MacMenuRequirement(actionId: "file.openWeb", shortcut: openWeb, titleKey: "mac.menu.openWeb"),
        MacMenuRequirement(actionId: "view.refresh", shortcut: refresh, titleKey: "mac.menu.refresh"),
        MacMenuRequirement(actionId: "view.focusSearch", shortcut: focusSearch, titleKey: "mac.menu.focusSearch"),
        MacMenuRequirement(actionId: "view.toggleSidebar", shortcut: toggleSidebar, titleKey: "mac.menu.toggleSidebar"),
        MacMenuRequirement(actionId: "session.send", shortcut: send, titleKey: "mac.menu.send"),
        MacMenuRequirement(actionId: "session.stop", shortcut: stop, titleKey: "mac.menu.stop"),
        MacMenuRequirement(actionId: "session.copyLink", shortcut: copyLink, titleKey: "mac.menu.copyLink"),
        MacMenuRequirement(actionId: "session.openInNewWindow", shortcut: openInNewWindow, titleKey: "mac.menu.openInNewWindow"),
    ] + (0..<jumpCount).map {
        MacMenuRequirement(actionId: "session.jump.\($0 + 1)", shortcut: jump($0), titleKey: "mac.menu.sessionN")
    }

    /// Owned by the system (App/Edit/Window menus and the automatic `Settings… ⌘,`
    /// item); custom menus must never re-bind them.
    static let systemReserved: Set<String> = ["⌘q", "⌘h", "⌘m", "⌘w", "⌘,", "⌘z", "⌘x", "⌘c", "⌘v", "⌘a"]

    /// `⌘,` must come from the `Settings` scene exactly once (no custom duplicate).
    static let settingsShortcut = "⌘,"
}

struct MacMenuEntry: Equatable {
    let menu: String
    let title: String
    let shortcut: String?
    let isCustom: Bool
}

enum MacShortcutAudit {
    /// Any enabled shortcut bound twice is a violation (two menu items would fight).
    static func duplicateShortcuts(_ entries: [MacMenuEntry]) -> [String] {
        var counts: [String: Int] = [:]
        for entry in entries {
            guard let shortcut = entry.shortcut, !shortcut.isEmpty else { continue }
            counts[shortcut, default: 0] += 1
        }
        return counts.filter { $0.value > 1 }.map(\.key).sorted()
    }

    static func missingRequirements(_ entries: [MacMenuEntry]) -> [String] {
        let present = Set(entries.compactMap(\.shortcut))
        return MacMenuSpec.required
            .filter { !present.contains($0.shortcut.normalized) }
            .map(\.actionId)
    }

    static func settingsShortcutCount(_ entries: [MacMenuEntry]) -> Int {
        entries.filter { $0.shortcut == MacMenuSpec.settingsShortcut }.count
    }

    static func customReservedViolations(_ entries: [MacMenuEntry]) -> [String] {
        entries.compactMap { entry in
            guard entry.isCustom, let shortcut = entry.shortcut,
                  MacMenuSpec.systemReserved.contains(shortcut) else { return nil }
            return "\(entry.menu)/\(entry.title) \(shortcut)"
        }
    }
}

// MARK: - Drag & drop link resolution

enum MacDropOutcome: Equatable {
    case openSession(id: String)
    case ignore
}

enum MacDropResolver {
    /// Resolves dropped URLs / strings: `piapp://session/<id>` deep links and web viewer
    /// links `<server>/?s=<id>` navigate to that session, everything else is ignored.
    /// When `allowedHosts` is provided, web links must point at the configured server host
    /// (a random page carrying `?s=<id>` is not a session link).
    static func resolve(
        urls: [URL],
        strings: [String],
        allowedHosts: Set<String>? = nil
    ) -> MacDropOutcome {
        for url in urls {
            if let outcome = outcome(for: url, allowedHosts: allowedHosts) { return outcome }
        }
        for raw in strings {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let url = URL(string: trimmed) else { continue }
            if let outcome = outcome(for: url, allowedHosts: allowedHosts) { return outcome }
        }
        return .ignore
    }

    static func outcome(for url: URL, allowedHosts: Set<String>? = nil) -> MacDropOutcome? {
        if let id = sessionId(fromDeepLink: url) { return .openSession(id: id) }
        if let id = sessionId(fromWebLink: url, allowedHosts: allowedHosts) { return .openSession(id: id) }
        return nil
    }

    static func sessionId(fromDeepLink url: URL) -> String? {
        guard url.scheme?.lowercased() == "piapp",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let host = (components.host ?? "").lowercased()
        let segments = components.percentEncodedPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        let rawId: String?
        if host == "session" {
            rawId = segments.count == 1 ? segments[0] : nil
        } else if host.isEmpty, segments.count == 2, segments[0].lowercased() == "session" {
            rawId = segments[1]
        } else {
            rawId = nil
        }
        guard let rawId, let decoded = rawId.removingPercentEncoding,
              MacSessionID.isValid(decoded) else { return nil }
        return decoded
    }

    static func sessionId(fromWebLink url: URL, allowedHosts: Set<String>? = nil) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let query = components.queryItems else { return nil }
        if let allowedHosts {
            let host = (components.host ?? "").lowercased()
            guard !host.isEmpty, allowedHosts.contains(host) else { return nil }
        }
        guard let value = query.first(where: { $0.name == "s" })?.value,
              MacSessionID.isValid(value) else { return nil }
        return value
    }
}

// MARK: - Recent sessions (MenuBarExtra + jump list)

struct MacRecentSession: Codable, Equatable {
    let id: String
    let title: String
    let openedAt: Date
}

enum MacRecentSessions {
    static let limit = 8

    static func merge(
        _ list: [MacRecentSession],
        id: String,
        title: String,
        at date: Date = Date(),
        limit: Int = MacRecentSessions.limit
    ) -> [MacRecentSession] {
        guard MacSessionID.isValid(id) else { return list }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let previousTitle = list.first(where: { $0.id == id })?.title ?? ""
        let resolvedTitle = trimmedTitle.isEmpty ? previousTitle : trimmedTitle
        var out = list.filter { $0.id != id }
        out.insert(MacRecentSession(id: id, title: resolvedTitle, openedAt: date), at: 0)
        if out.count > limit {
            out = Array(out.prefix(limit))
        }
        return out
    }

    static func encode(_ list: [MacRecentSession]) -> Data? {
        try? JSONEncoder().encode(list)
    }

    static func decode(_ data: Data?) -> [MacRecentSession] {
        guard let data else { return [] }
        return (try? JSONDecoder().decode([MacRecentSession].self, from: data)) ?? []
    }
}

// MARK: - Running sessions (MenuBarExtra)

/// Snapshot of an on-screen session shown in the MenuBarExtra (`id` is the session id).
struct MacRunningSession: Equatable {
    let id: String
    let title: String
    let busy: Bool
    let live: Bool
}

/// One registered `SessionView` instance. The same session can be visible in both the
/// master-detail window and a standalone window, so entries are keyed by the owner
/// `token` (not the session id) and `visible(_:)` dedupes by session id.
struct MacRunningSessionEntry: Equatable {
    let token: String
    let session: MacRunningSession
}

enum MacRunningSessions {
    static func upsert(
        _ entries: [MacRunningSessionEntry],
        token: String,
        session: MacRunningSession
    ) -> [MacRunningSessionEntry] {
        guard !token.isEmpty, MacSessionID.isValid(session.id) else { return entries }
        let entry = MacRunningSessionEntry(token: token, session: session)
        var out = entries
        if let index = out.firstIndex(where: { $0.token == token }) {
            out[index] = entry
        } else {
            out.append(entry)
        }
        return out
    }

    static func remove(_ entries: [MacRunningSessionEntry], token: String) -> [MacRunningSessionEntry] {
        entries.filter { $0.token != token }
    }

    /// Deduped by session id (latest registered owner's snapshot wins, first-seen
    /// order kept); invalid ids never surface.
    static func visible(_ entries: [MacRunningSessionEntry]) -> [MacRunningSession] {
        var order: [String] = []
        var latest: [String: MacRunningSession] = [:]
        for entry in entries where MacSessionID.isValid(entry.session.id) {
            if latest[entry.session.id] == nil { order.append(entry.session.id) }
            latest[entry.session.id] = entry.session
        }
        return order.compactMap { latest[$0] }
    }
}

// MARK: - macOS shell copy (zh/en)

/// Desktop-shell strings kept out of `Localization.swift` (owned by the iOS UI
/// workstream). `L10n` semantics: zh primary, en fallback, key as last resort.
enum MacStrings {
    static func string(_ key: String, language: String) -> String {
        if language == "en" {
            return en[key] ?? zh[key] ?? key
        }
        return zh[key] ?? en[key] ?? key
    }

    /// Both languages for one key (used by the runtime probe to recognise custom menu
    /// items regardless of the active language).
    static func values(_ key: String) -> [String] {
        [zh[key], en[key]].compactMap { $0 }
    }

    static let zh: [String: String] = [
        "mac.menu.newSession": "新建会话",
        "mac.menu.newWindow": "新建窗口",
        "mac.menu.openWeb": "打开网页版",
        "mac.menu.checkForUpdates": "检查更新…",
        "mac.menu.openInNewWindow": "在新窗口打开",
        "mac.menu.toggleSidebar": "显示/隐藏侧栏",
        "mac.menu.refresh": "刷新",
        "mac.menu.focusSearch": "聚焦搜索",
        "mac.menu.send": "发送",
        "mac.menu.stop": "停止",
        "mac.menu.continue": "继续",
        "mac.menu.queue": "队列",
        "mac.menu.copyLink": "复制会话链接",
        "mac.menu.sessionN": "会话 %d",
        "mac.menu.session": "会话",
        "mac.menu.helpOpenWeb": "打开 pi 网页版",
        "mac.sidebar.brand": "pi work",
        "mac.sidebar.projectsCount": "%d 个项目",
        "mac.sidebar.serverHelp": "当前服务器",
        "mac.workbench.summary": "%d 个会话",
        "mac.workbench.attentionCount": "%d 项需要你",
        "mac.sidebar.searchPlaceholder": "搜索项目",
        "mac.sidebar.empty.title": "选择项目或会话",
        "mac.sidebar.empty.message": "从左侧选择项目查看会话，或直接选择会话开始对话。",
        "mac.detail.empty.title": "没有选中会话",
        "mac.detail.empty.message": "在左侧选择项目或会话。",
        "mac.error.noProject": "没有可用的项目目录。",
        "mac.recent.title": "最近会话",
        "mac.recent.empty": "还没有最近会话",
        "mac.running.title": "运行中会话",
        "mac.running.empty": "没有运行中的会话",
        "mac.window.openInNewWindow": "在新窗口打开",
        "mac.window.copyLink": "复制会话链接",
        "mac.menu.copyLinkDone": "已复制会话链接",
        "mac.project.newSession": "新建会话",
        "mac.project.loading": "正在加载会话…",
        "mac.project.empty": "这个项目还没有会话",
        "mac.project.sessionsCount": "%d 个会话",
        "mac.project.refresh": "刷新会话",
        "mac.drop.hint": "拖入会话链接即可跳转",
    ]

    static let en: [String: String] = [
        "mac.menu.newSession": "New Session",
        "mac.menu.newWindow": "New Window",
        "mac.menu.openWeb": "Open Web Version",
        "mac.menu.checkForUpdates": "Check for Updates…",
        "mac.menu.openInNewWindow": "Open in New Window",
        "mac.menu.toggleSidebar": "Toggle Sidebar",
        "mac.menu.refresh": "Refresh",
        "mac.menu.focusSearch": "Focus Search",
        "mac.menu.send": "Send",
        "mac.menu.stop": "Stop",
        "mac.menu.continue": "Continue",
        "mac.menu.queue": "Queue",
        "mac.menu.copyLink": "Copy Session Link",
        "mac.menu.sessionN": "Session %d",
        "mac.menu.session": "Session",
        "mac.menu.helpOpenWeb": "Open pi Web Version",
        "mac.sidebar.brand": "pi work",
        "mac.sidebar.projectsCount": "%d projects",
        "mac.sidebar.serverHelp": "Server",
        "mac.workbench.summary": "%d sessions",
        "mac.workbench.attentionCount": "%d need you",
        "mac.sidebar.searchPlaceholder": "Search projects",
        "mac.sidebar.empty.title": "Select a project or session",
        "mac.sidebar.empty.message": "Pick a project on the left to browse its sessions, or select a session to chat.",
        "mac.detail.empty.title": "No session selected",
        "mac.detail.empty.message": "Choose a project or session in the sidebar.",
        "mac.error.noProject": "No project directory available.",
        "mac.recent.title": "Recent Sessions",
        "mac.recent.empty": "No recent sessions yet",
        "mac.running.title": "Running Sessions",
        "mac.running.empty": "No running sessions",
        "mac.window.openInNewWindow": "Open in New Window",
        "mac.window.copyLink": "Copy Session Link",
        "mac.menu.copyLinkDone": "Session link copied",
        "mac.project.newSession": "New Session",
        "mac.project.loading": "Loading sessions…",
        "mac.project.empty": "No sessions in this project yet",
        "mac.project.sessionsCount": "%d sessions",
        "mac.project.refresh": "Refresh Sessions",
        "mac.drop.hint": "Drop a session link to jump to it",
    ]
}

// MARK: - Shared self-check (standalone harness + in-app probe)

enum MacLogicSelfCheck {
    /// Returns human-readable failures; empty array means every desktop-shell rule holds.
    static func run() -> [String] {
        var failures: [String] = []

        func expect(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        // Selection codec round-trips (paths with delimiters / unicode, session titles).
        let projectSelection = MacSelection.project(path: "/Users/a: b|项目/demo")
        expect(MacSelection(storageKey: projectSelection.storageKey) == projectSelection, "project selection round-trip")
        let sessionSelection = MacSelection.session(id: "01a20000-0000-7000-8000-000000000001", title: "标题|a:b")
        expect(MacSelection(storageKey: sessionSelection.storageKey) == sessionSelection, "session selection round-trip")
        let workbenchSelection = MacSelection.workbench
        expect(MacSelection(storageKey: workbenchSelection.storageKey) == workbenchSelection, "workbench selection round-trip")
        expect(MacSelection(storageKey: "") == nil, "empty storage key rejected")
        expect(MacSelection(storageKey: "{\"project\":{\"path\":\"  \"}}") == nil, "blank project path rejected")
        expect(MacSelection(storageKey: "{\"session\":{\"id\":\"../evil\",\"title\":\"x\"}}") == nil, "traversal session id rejected")
        expect(projectSelection.storageKey != sessionSelection.storageKey, "storage keys unique")

        // Session id validation mirrors PiKit.DeepLink.
        expect(MacSessionID.isValid("01a20000-0000-7000-8000-000000000001"), "valid session id")
        expect(!MacSessionID.isValid(".."), "dot-dot rejected")
        expect(!MacSessionID.isValid("a/b"), "slash rejected")
        expect(!MacSessionID.isValid(" padded"), "whitespace rejected")
        expect(!MacSessionID.isValid(String(repeating: "a", count: 129)), "over-long id rejected")

        // Detail identity: distinct projects never share a view identity (state reuse bug).
        expect(MacDetailIdentity.project(path: "/p/alpha") != MacDetailIdentity.project(path: "/p/beta"),
               "project detail identity differs per path")
        expect(MacDetailIdentity.project(path: "/p/a:b|c") == "project:/p/a:b|c",
               "project detail identity keeps path verbatim")

        // Session link builder: trimmed base, query item, invalid ids rejected.
        let linkURL = MacSessionLink.url(serverURL: URL(string: "https://eink.example///")!, sessionId: "sid_9")
        expect(linkURL?.absoluteString == "https://eink.example/?s=sid_9", "session link built")
        expect(MacSessionLink.url(serverURL: URL(string: "https://eink.example")!, sessionId: "../evil") == nil,
               "invalid session id not linked")

        // Sidebar order: live first, then name/path, temp sessions appended.
        let projects: [(path: String, name: String, live: Bool)] = [
            (path: "/p/zeta", name: "zeta", live: false),
            (path: "/p/alpha", name: "Alpha", live: false),
            (path: "/p/live", name: "live", live: true),
            (path: "/p/beta", name: "beta", live: false),
        ]
        let temps: [(id: String, title: String)] = [("t1", "Temp One")]
        let ordered = MacSidebarOrder.items(projects: projects, tempSessions: temps)
        expect(ordered.map(\.selection) == [
            .project(path: "/p/live"),
            .project(path: "/p/alpha"),
            .project(path: "/p/beta"),
            .project(path: "/p/zeta"),
            .session(id: "t1", title: "Temp One"),
        ], "sidebar order live-first then name, temp sessions last")
        expect(MacSidebarOrder.orderedProjectIndices(projects: projects) == [2, 1, 3, 0], "project index order matches items")
        expect(MacSidebarOrder.selection(forIndex: 0, items: ordered) == .project(path: "/p/live"), "jump 1 selects first row")
        expect(MacSidebarOrder.selection(forIndex: 4, items: ordered) == .session(id: "t1", title: "Temp One"), "jump 5 selects temp session")
        expect(MacSidebarOrder.selection(forIndex: 5, items: ordered) == nil, "jump beyond list is nil")
        expect(MacSidebarOrder.selection(forIndex: -1, items: ordered) == nil, "negative jump is nil")
        expect(MacSidebarOrder.selection(forIndex: 9, items: ordered) == nil, "jump 10 is nil")

        // Shortcut spec is internally consistent and conflict-free.
        let specEntries = MacMenuSpec.required.map {
            MacMenuEntry(menu: "spec", title: $0.actionId, shortcut: $0.shortcut.normalized, isCustom: true)
        }
        expect(MacShortcutAudit.duplicateShortcuts(specEntries).isEmpty, "spec has no duplicate shortcuts")
        expect(MacShortcutAudit.missingRequirements(specEntries).isEmpty, "spec is self-satisfying")
        expect(MacShortcutAudit.customReservedViolations(specEntries).isEmpty, "spec never binds reserved system shortcuts")
        expect(MacMenuSpec.required.contains { $0.shortcut.normalized == "⌘," } == false, "⌘, reserved for system Settings")
        expect(MacMenuSpec.copyLink.normalized == "⌥⌘c", "copy link shortcut is ⌥⌘C")
        expect(MacMenuSpec.stop.normalized == "⌘.", "stop shortcut is ⌘.")
        expect(MacMenuSpec.send.normalized == "⌘\r", "send shortcut is ⌘↩")
        expect(MacMenuSpec.required.contains { $0.actionId == "session.send" }, "send is a required menu shortcut")
        expect(MacMenuSpec.jump(8).normalized == "⌘9", "jump 9 shortcut is ⌘9")
        expect(MacMenuSpec.jump(0).normalized != MacMenuSpec.newSession.normalized, "⌘1 does not collide with ⌘N")
        expect(MacStrings.values("mac.menu.checkForUpdates").count == 2, "check-for-updates label localized in zh/en")
        expect(MacMenuSpec.required.allSatisfy { $0.titleKey != "mac.menu.checkForUpdates" },
               "check-for-updates menu item carries no custom shortcut")

        // Audit catches real conflicts.
        let duplicated = [
            MacMenuEntry(menu: "Session", title: "Stop", shortcut: "⌘.", isCustom: true),
            MacMenuEntry(menu: "File", title: "Also Stop", shortcut: "⌘.", isCustom: true),
        ]
        expect(MacShortcutAudit.duplicateShortcuts(duplicated) == ["⌘."], "duplicate shortcut detected")
        let conflictSettings = [
            MacMenuEntry(menu: "Pi", title: "Settings…", shortcut: "⌘,", isCustom: true),
        ]
        expect(MacShortcutAudit.customReservedViolations(conflictSettings).count == 1, "custom ⌘, flagged (system Settings conflict)")
        expect(MacShortcutAudit.settingsShortcutCount(conflictSettings) == 1, "settings shortcut count")
        let reservedConflict = [
            MacMenuEntry(menu: "Session", title: "Quit-like", shortcut: "⌘q", isCustom: true),
        ]
        expect(MacShortcutAudit.customReservedViolations(reservedConflict).count == 1, "custom ⌘Q flagged")
        expect(MacShortcutAudit.missingRequirements(duplicated).contains("file.newSession"), "missing requirements reported")

        // Drag & drop resolution.
        expect(MacDropResolver.resolve(urls: [URL(string: "piapp://session/abc-123")!], strings: []) == .openSession(id: "abc-123"), "deep link drop")
        expect(MacDropResolver.resolve(urls: [URL(string: "https://eink.example/?s=abc-123")!], strings: []) == .openSession(id: "abc-123"), "web session link drop")
        expect(MacDropResolver.resolve(urls: [], strings: [" https://eink.example/?s=sid_9 "]) == .openSession(id: "sid_9"), "dropped text link")
        expect(MacDropResolver.resolve(urls: [URL(string: "https://eink.example/")!], strings: []) == .ignore, "plain web link ignored")
        expect(MacDropResolver.resolve(urls: [URL(string: "piapp://session/..%2f..")!], strings: []) == .ignore, "traversal deep link ignored")
        expect(MacDropResolver.resolve(urls: [], strings: ["not a url"]) == .ignore, "plain text ignored")
        expect(MacDropResolver.resolve(urls: [URL(fileURLWithPath: "/tmp/x.png")], strings: []) == .ignore, "file drop ignored (composer handles images)")
        expect(MacDropResolver.resolve(urls: [URL(string: "https://eink.example/?s=abc-123")!], strings: [],
                                       allowedHosts: ["eink.example"]) == .openSession(id: "abc-123"),
               "web link on configured host accepted")
        expect(MacDropResolver.resolve(urls: [URL(string: "https://evil.example/?s=abc-123")!], strings: [],
                                       allowedHosts: ["eink.example"]) == .ignore,
               "web link on foreign host ignored")
        expect(MacDropResolver.resolve(urls: [URL(string: "piapp://session/abc-123")!], strings: [],
                                       allowedHosts: ["eink.example"]) == .openSession(id: "abc-123"),
               "deep link accepted regardless of host filter")

        // Recent sessions merge: most recent first, deduped, capped, invalid ids ignored.
        var recent: [MacRecentSession] = []
        for i in 0..<12 {
            recent = MacRecentSessions.merge(recent, id: "s\(i)", title: "Title \(i)")
        }
        expect(recent.count == MacRecentSessions.limit, "recent list capped")
        expect(recent.first?.id == "s11", "most recent first")
        let merged = MacRecentSessions.merge(recent, id: "s5", title: "Updated Title")
        expect(merged.first?.id == "s5" && merged.first?.title == "Updated Title", "existing id promoted + retitled")
        expect(merged.filter { $0.id == "s5" }.count == 1, "recent list deduped")
        expect(MacRecentSessions.merge(recent, id: "../bad", title: "x") == recent, "invalid recent id ignored")
        expect(MacRecentSessions.decode(MacRecentSessions.encode(merged)) == merged, "recent list codable round-trip")

        // Running-session registry: per-owner tokens, deduped by session id, removal
        // only drops the disappearing window's own entry.
        let runA = MacRunningSession(id: "s1", title: "One", busy: false, live: true)
        let runB = MacRunningSession(id: "s2", title: "Two", busy: true, live: true)
        let runAAlt = MacRunningSession(id: "s1", title: "One live", busy: true, live: true)
        var runningEntries: [MacRunningSessionEntry] = []
        runningEntries = MacRunningSessions.upsert(runningEntries, token: "win-1", session: runA)
        expect(MacRunningSessions.visible(runningEntries) == [runA], "running session registered")
        runningEntries = MacRunningSessions.upsert(runningEntries, token: "win-2", session: runAAlt)
        expect(MacRunningSessions.visible(runningEntries) == [runAAlt], "same session deduped, latest owner wins")
        runningEntries = MacRunningSessions.upsert(runningEntries, token: "win-3", session: runB)
        expect(MacRunningSessions.visible(runningEntries) == [runAAlt, runB], "running sessions deduped in registration order")
        runningEntries = MacRunningSessions.remove(runningEntries, token: "win-1")
        expect(MacRunningSessions.visible(runningEntries) == [runAAlt, runB], "closing one duplicate window keeps the session")
        runningEntries = MacRunningSessions.remove(runningEntries, token: "win-2")
        runningEntries = MacRunningSessions.remove(runningEntries, token: "win-3")
        expect(MacRunningSessions.visible(runningEntries).isEmpty, "closing the last window removes the running session")
        let invalidRun = MacRunningSession(id: "../bad", title: "x", busy: false, live: true)
        expect(MacRunningSessions.upsert([], token: "t", session: invalidRun).isEmpty, "invalid running session id ignored")
        expect(MacRunningSessions.upsert([], token: "", session: runA).isEmpty, "blank running token ignored")

        // Menu bar copy has both languages for every key used by the shell.
        for key in ["mac.menu.newSession", "mac.menu.send", "mac.menu.stop", "mac.menu.sessionN",
                    "mac.recent.title", "mac.running.title", "mac.running.empty",
                    "mac.sidebar.brand", "mac.sidebar.projectsCount", "mac.workbench.summary",
                    "mac.workbench.attentionCount"] {
            expect(MacStrings.values(key).count == 2, "mac strings zh+en for \(key)")
        }
        expect(MacStrings.string("mac.menu.stop", language: "en") == "Stop", "en lookup")
        expect(MacStrings.string("mac.menu.stop", language: "zh") == "停止", "zh lookup")

        return failures
    }
}
#endif
