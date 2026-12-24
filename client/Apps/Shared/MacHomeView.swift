#if os(macOS)
import SwiftUI
import AppKit
import PiKit

/// macOS master-detail home: `NavigationSplitView` sidebar (projects + temp sessions,
/// search, ⌘1–⌘9 order) + detail (project sessions or the focused session transcript).
/// Sidebar selection is persisted through `@SceneStorage` so window restoration reopens
/// on the same project/session.
struct MacHomeView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    @StateObject private var vm: HomeViewModel
    @ObservedObject private var recent = MacRecentSessionsStore.shared

    @State private var selection: MacSelection?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var searchText = ""
    @State private var actionError: String?
    @State private var actionInFlight = false
    @State private var refreshToken = 0
    @State private var isDropTargeted = false
    @State private var didRestoreSelection = false
    @FocusState private var searchFocused: Bool
    @SceneStorage("mac.home.selection") private var storedSelection = ""

    init(api: APIClient) {
        _vm = StateObject(wrappedValue: HomeViewModel(api: api))
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 380)
        } detail: {
            detailPane
        }
        .frame(minWidth: 720, minHeight: 480)
        .overlay { dropHighlight }
        .dropDestination(for: URL.self) { urls, _ in
            handleDrop(urls: urls, strings: [])
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .dropDestination(for: String.self) { strings, _ in
            handleDrop(urls: [], strings: strings)
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .focusedSceneValue(\.macWindowCommands, macWindowCommands)
        .onReceive(NotificationCenter.default.publisher(for: .piRefreshProjects)) { _ in
            refreshAll()
        }
        .onReceive(NotificationCenter.default.publisher(for: .piSceneCommandRequested)) { _ in
            handleSceneCommand()
        }
        .onChange(of: app.pendingSessionId) { _, newValue in
            consumePendingSession(newValue)
        }
        .onChange(of: selection) { _, newValue in
            handleSelectionChange(newValue)
        }
        .task {
            consumePendingSession(app.pendingSessionId)
            restoreSelectionIfNeeded()
            handleSceneCommand()
        }
        .task { await vm.loadIfNeeded() }
        .task(id: searchText) {
            let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != vm.query else { return }
            do {
                try await Task.sleep(nanoseconds: 200_000_000)
            } catch {
                return
            }
            if Task.isCancelled { return }
            await vm.load(query: trimmed)
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            searchBar
            if let actionError {
                errorRow(actionError)
            }
            sidebarList
        }
        .background(Color.piBackground)
        .toolbar {
            ToolbarItem {
                Button {
                    refreshAll()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel(settings.mt("mac.menu.refresh"))
                .accessibilityIdentifier("mac.sidebar.refresh")
            }
            ToolbarItem {
                Button {
                    Task { await createSession() }
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel(settings.mt("mac.menu.newSession"))
                .disabled(actionInFlight || !app.canWrite)
                .accessibilityIdentifier("mac.sidebar.newSession")
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.piTextSecondary)
            TextField(settings.mt("mac.sidebar.searchPlaceholder"), text: $searchText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .accessibilityIdentifier("mac.sidebar.search")
                .onSubmit { selectFirstEntry() }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.piTextSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(settings.t("common.cancel"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.piSurface)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private func errorRow(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            Text(message)
                .font(.footnote)
                .foregroundStyle(Color.piTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .accessibilityIdentifier("mac.sidebar.error")
    }

    @ViewBuilder
    private var sidebarList: some View {
        if vm.isLoading && vm.projects.isEmpty && vm.tempSessions.isEmpty && vm.query.isEmpty {
            LoadingStateView(text: settings.t("home.loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = vm.error, vm.projects.isEmpty, vm.tempSessions.isEmpty {
            ErrorStateView(
                message: APIErrorMessage.describe(error, settings: settings),
                retryTitle: settings.t("common.retry")
            ) {
                Task { await vm.load() }
            }
        } else if vm.projects.isEmpty && vm.tempSessions.isEmpty && !vm.query.isEmpty {
            EmptyStateView(
                icon: "magnifyingglass",
                title: settings.t("home.search.empty"),
                message: ""
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("home.search.empty")
        } else if vm.projects.isEmpty && vm.tempSessions.isEmpty {
            EmptyStateView(
                icon: "folder",
                title: settings.t("home.empty.title"),
                message: settings.t("home.empty.message")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: $selection) {
                Section {
                    if vm.projects.isEmpty {
                        if !vm.query.isEmpty {
                            Text(settings.t("home.search.empty"))
                                .font(.subheadline)
                                .foregroundStyle(Color.piTextSecondary)
                                .accessibilityIdentifier("home.search.empty")
                        }
                    } else {
                        ForEach(projectOrder, id: \.self) { index in
                            let project = vm.projects[index]
                            ProjectRow(project: project, liveText: settings.t("home.live"))
                                .tag(MacSelection.project(path: project.path))
                                .accessibilityIdentifier("project.\(project.name.isEmpty ? project.path : project.name)")
                                .contextMenu {
                                    Button(settings.mt("mac.menu.newSession")) {
                                        selection = .project(path: project.path)
                                        Task { await createSession() }
                                    }
                                    .disabled(!app.canWrite)
                                    Button(settings.mt("mac.menu.refresh")) {
                                        refreshAll()
                                    }
                                }
                        }
                        if vm.hidden > 0 {
                            moreProjectsRow
                        }
                    }
                } header: {
                    Text(settings.t("home.section.projects"))
                }

                if !vm.tempSessions.isEmpty {
                    Section {
                        ForEach(vm.tempSessions) { item in
                            TempSessionRow(item: item, settings: settings)
                                .tag(MacSelection.session(id: item.id, title: item.title))
                                .accessibilityIdentifier("temp.session.\(item.id)")
                                .draggable(sessionLink(item.id)?.absoluteString ?? item.id)
                                .contextMenu {
                                    Button(settings.mt("mac.window.openInNewWindow")) {
                                        openWindow(id: MacWindowID.session, value: item.id)
                                    }
                                    Button(settings.mt("mac.window.copyLink")) {
                                        copySessionLink(item.id)
                                    }
                                }
                        }
                    } header: {
                        Text(String(format: settings.t("home.tempSessions"), vm.tempSessions.count))
                    }
                }
            }
            .listStyle(.sidebar)
            .accessibilityIdentifier("mac.sidebar.list")
        }
    }

    private var moreProjectsRow: some View {
        HStack(spacing: 8) {
            Text(String(format: settings.t("home.moreProjects"), vm.hidden))
                .font(.footnote)
                .foregroundStyle(Color.piTextSecondary)
            Spacer(minLength: 0)
            Button(vm.isLoadingMore ? settings.t("home.loadingMore") : settings.t("home.loadMore")) {
                Task { await vm.loadMore() }
            }
            .disabled(vm.isLoadingMore)
            .accessibilityIdentifier("home.loadMore")
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailPane: some View {
        switch selection {
        case .session(let id, let title):
            SessionView(
                sessionId: id,
                initialTitle: title,
                api: app.api,
                cache: app.cache,
                settings: app.settings
            )
            .id(id)
        case .project(let path):
            if let project = vm.projects.first(where: { $0.path == path }) {
                MacProjectPane(
                    project: project,
                    refreshToken: refreshToken,
                    api: app.api,
                    onOpen: { id, title in
                        selection = .session(id: id, title: title)
                    },
                    onOpenWindow: { id in
                        openWindow(id: MacWindowID.session, value: id)
                    }
                )
                .id(MacDetailIdentity.project(path: project.path))
            } else if vm.isLoading {
                LoadingStateView(text: settings.mt("mac.project.loading"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.piBackground)
            } else {
                placeholder
            }
        case .none:
            placeholder
        }
    }

    private var placeholder: some View {
        EmptyStateView(
            icon: "sidebar.left",
            title: settings.mt("mac.detail.empty.title"),
            message: settings.mt("mac.detail.empty.message")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.piBackground)
        .accessibilityIdentifier("mac.detail.empty")
    }

    private var dropHighlight: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(Color.accentColor, lineWidth: 3)
            .padding(4)
            .opacity(isDropTargeted ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityIdentifier("mac.drop.target")
    }

    // MARK: - Ordering / actions

    private var projectOrder: [Int] {
        MacSidebarOrder.orderedProjectIndices(
            projects: vm.projects.map {
                (path: $0.path, name: $0.name.isEmpty ? $0.path : $0.name, live: $0.live)
            }
        )
    }

    private var sidebarEntries: [MacSidebarItem] {
        MacSidebarOrder.items(
            projects: vm.projects.map {
                (path: $0.path, name: $0.name.isEmpty ? $0.path : $0.name, live: $0.live)
            },
            tempSessions: vm.tempSessions.map { (id: $0.id, title: $0.title) }
        )
    }

    private var activeSessionId: String? {
        selection?.sessionId
    }

    private var macWindowCommands: MacWindowCommandActions {
        MacWindowCommandActions(
            refresh: { refreshAll() },
            focusSearch: { searchFocused = true },
            newSession: { Task { await createSession() } },
            toggleSidebar: {
                columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
            },
            jump: { index in
                if let target = MacSidebarOrder.selection(forIndex: index, items: sidebarEntries) {
                    selection = target
                }
            },
            jumpCount: min(sidebarEntries.count, MacMenuSpec.jumpCount),
            copyLink: {
                if let id = activeSessionId { copySessionLink(id) }
            },
            openInNewWindow: {
                if let id = activeSessionId {
                    openWindow(id: MacWindowID.session, value: id)
                }
            },
            hasSession: activeSessionId != nil
        )
    }

    private func selectFirstEntry() {
        guard let first = sidebarEntries.first else { return }
        selection = first.selection
    }

    /// Refreshes both the sidebar project list and the currently shown project sessions
    /// (`refreshToken` re-runs `MacProjectPane`'s load task).
    private func refreshAll() {
        refreshToken += 1
        Task { await vm.load() }
    }

    private func handleSceneCommand() {
        guard let command = MacSceneCommandRouter.consume() else { return }
        switch command {
        case .newSession: Task { await createSession() }
        case .focusSearch: searchFocused = true
        }
    }

    private var dropAllowedHosts: Set<String>? {
        guard let host = app.serverURL.host?.lowercased(), !host.isEmpty else { return [] }
        return [host]
    }

    private func sessionLink(_ id: String) -> URL? {
        MacSessionLink.url(serverURL: app.serverURL, sessionId: id)
    }

    private func copySessionLink(_ id: String) {
        guard let link = sessionLink(id) else { return }
        PlatformPasteboard.copy(link.absoluteString)
    }

    private func handleDrop(urls: [URL], strings: [String]) -> Bool {
        switch MacDropResolver.resolve(urls: urls, strings: strings, allowedHosts: dropAllowedHosts) {
        case .openSession(let id):
            selection = .session(id: id, title: selection?.sessionId == id ? (selection?.title ?? "") : "")
            return true
        case .ignore:
            return false
        }
    }

    private func handleSelectionChange(_ newValue: MacSelection?) {
        storedSelection = newValue?.storageKey ?? ""
        if let id = newValue?.sessionId {
            recent.record(id: id, title: newValue?.title ?? "")
            app.noteSessionOpened(id)
        }
    }

    private func restoreSelectionIfNeeded() {
        guard !didRestoreSelection else { return }
        didRestoreSelection = true
        guard selection == nil, let restored = MacSelection(storageKey: storedSelection) else { return }
        selection = restored
    }

    private func consumePendingSession(_ sessionId: String?) {
        guard let raw = sessionId else { return }
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if app.pendingSessionId == raw || app.pendingSessionId == id {
            app.pendingSessionId = nil
        }
        guard !id.isEmpty else { return }
        if case .session(let lastId, _)? = selection, lastId == id { return }
        selection = .session(id: id, title: "")
    }

    private func newSessionTargetProject() -> Project? {
        if case .project(let path)? = selection,
           let match = vm.projects.first(where: { $0.path == path }) {
            return match
        }
        if let live = vm.projects.first(where: { $0.live }) { return live }
        return vm.projects.first
    }

    private func createSession() async {
        guard !actionInFlight else { return }
        guard app.canWrite else {
            actionError = settings.t("error.readonly")
            return
        }
        guard let target = newSessionTargetProject() else {
            actionError = settings.mt("mac.error.noProject")
            return
        }
        actionInFlight = true
        actionError = nil
        defer { actionInFlight = false }
        do {
            let result = try await app.api.enterProject(path: target.path)
            let sessionId = (result.sessionId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if result.ok, !sessionId.isEmpty {
                let title = target.name.isEmpty ? target.path : target.name
                selection = .session(id: sessionId, title: title)
            } else {
                let message = result.msg.trimmingCharacters(in: .whitespacesAndNewlines)
                actionError = message.isEmpty ? settings.t("project.newSession.failed") : message
            }
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            actionError = APIErrorMessage.describe(error, settings: settings)
        }
    }
}

/// macOS project detail: session list of a project, with new-session, context menu
/// (open in new window / copy link) and refresh.
struct MacProjectPane: View {
    let project: Project
    let refreshToken: Int
    let api: APIClient
    let onOpen: (String, String) -> Void
    let onOpenWindow: (String) -> Void

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var app: AppModel
    @State private var sessions: [SessionSummary] = []
    @State private var isLoading = false
    @State private var loadGeneration = 0
    @State private var error: Error?
    @State private var creating = false
    @State private var createError: String?

    var body: some View {
        Group {
            if isLoading && sessions.isEmpty {
                LoadingStateView(text: settings.mt("mac.project.loading"))
            } else if let error, sessions.isEmpty {
                ErrorStateView(
                    message: APIErrorMessage.describe(error, settings: settings),
                    retryTitle: settings.t("common.retry")
                ) {
                    Task { await load() }
                }
            } else {
                List {
                    Section {
                        newSessionButton
                        if let createError {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "exclamationmark.triangle")
                                    .foregroundStyle(.orange)
                                Text(createError)
                                    .font(.footnote)
                                    .foregroundStyle(Color.piTextSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityIdentifier("mac.project.newSession.error")
                        }
                    }
                    if project.live, let liveId = project.sessionId, !liveId.isEmpty {
                        Section {
                            row(id: liveId, title: project.name, subtitle: settings.t("project.liveNow"))
                        }
                    }
                    Section {
                        if sessions.isEmpty && !isLoading {
                            Text(settings.mt("mac.project.empty"))
                                .font(.subheadline)
                                .foregroundStyle(Color.piTextSecondary)
                                .accessibilityIdentifier("mac.project.empty")
                        }
                        ForEach(sessions) { session in
                            row(id: session.id, title: session.title, summary: session)
                        }
                    } header: {
                        Text("\(settings.t("project.title")) · \(sessions.count)")
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.piBackground)
        .navigationTitle(project.name.isEmpty ? settings.t("project.title") : project.name)
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel(settings.mt("mac.project.refresh"))
                .accessibilityIdentifier("mac.project.refresh")
            }
        }
        // Re-runs on ⌘R (`refreshToken`); switching projects recreates the view through
        // `.id(MacDetailIdentity.project(path:))` so sessions/error never leak across
        // projects.
        .task(id: refreshToken) {
            await load()
        }
    }

    private var newSessionButton: some View {
        Button {
            Task { await createSession() }
        } label: {
            HStack(spacing: 8) {
                if creating {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
                Text(creating ? settings.t("project.newSession.creating") : settings.mt("mac.project.newSession"))
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(creating || !app.canWrite)
        .accessibilityLabel(settings.mt("mac.project.newSession"))
        .accessibilityIdentifier("project.newSession")
    }

    @ViewBuilder
    private func row(id: String, title: String, subtitle: String? = nil, summary: SessionSummary? = nil) -> some View {
        Button {
            onOpen(id, title)
        } label: {
            if let summary {
                SessionRow(session: summary, settings: settings)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.isEmpty ? settings.t("project.untitled") : title)
                        .font(.body.weight(.medium))
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(Color.piTextSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("session.\(id)")
        .contextMenu {
            Button(settings.mt("mac.window.openInNewWindow")) {
                onOpenWindow(id)
            }
            Button(settings.mt("mac.window.copyLink")) {
                copyLink(id)
            }
        }
    }

    private func copyLink(_ id: String) {
        guard let url = MacSessionLink.url(serverURL: app.serverURL, sessionId: id) else { return }
        PlatformPasteboard.copy(url.absoluteString)
    }

    private func createSession() async {
        guard !creating, app.canWrite else { return }
        creating = true
        createError = nil
        defer { creating = false }
        do {
            let result = try await api.enterProject(path: project.path)
            let sessionId = (result.sessionId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if result.ok, !sessionId.isEmpty {
                onOpen(sessionId, project.name.isEmpty ? project.path : project.name)
            } else {
                let message = result.msg.trimmingCharacters(in: .whitespacesAndNewlines)
                createError = message.isEmpty ? settings.t("project.newSession.failed") : message
            }
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            createError = APIErrorMessage.describe(error, settings: settings)
        }
    }

    private func load() async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        defer {
            if generation == loadGeneration { isLoading = false }
        }
        do {
            let loaded = try await api.sessions(project: project.path)
            guard generation == loadGeneration else { return }
            sessions = loaded
            error = nil
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            guard generation == loadGeneration else { return }
            self.error = error
        }
    }
}

/// Content of a standalone session window (`WindowGroup(id: "session", for: String.self)`).
struct MacSessionWindowView: View {
    let sessionId: String

    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        SessionView(
            sessionId: sessionId,
            initialTitle: "",
            api: app.api,
            cache: app.cache,
            settings: app.settings
        )
        .frame(minWidth: 520, minHeight: 480)
        .background(Color.piBackground)
        // Standalone session windows have no sidebar of their own: ⌘N / ⌘K bring up the
        // main window and route the command there instead of disabling the menu items.
        .focusedSceneValue(\.macWindowCommands, macWindowCommands)
    }

    private var macWindowCommands: MacWindowCommandActions {
        MacWindowCommandActions(
            refresh: {
                NotificationCenter.default.post(name: .piRefreshProjects, object: nil)
            },
            focusSearch: {
                openWindow(id: MacWindowID.main)
                MacSceneCommandRouter.request(.focusSearch)
                NSApp.activate(ignoringOtherApps: true)
            },
            newSession: {
                openWindow(id: MacWindowID.main)
                MacSceneCommandRouter.request(.newSession)
                NSApp.activate(ignoringOtherApps: true)
            },
            toggleSidebar: {
                openWindow(id: MacWindowID.main)
                NSApp.activate(ignoringOtherApps: true)
            },
            jump: { _ in },
            jumpCount: 0,
            copyLink: {
                if let url = MacSessionLink.url(serverURL: app.serverURL, sessionId: sessionId) {
                    PlatformPasteboard.copy(url.absoluteString)
                }
            },
            openInNewWindow: {},
            hasSession: true
        )
    }
}
#endif
