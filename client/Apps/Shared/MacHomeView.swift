#if os(macOS)
import SwiftUI
import AppKit
import PiKit

/// macOS master-detail home: `NavigationSplitView` sidebar (main projects only,
/// search, ⌘1–⌘9 order) + detail (project sessions or the focused session transcript).
/// Sidebar selection is persisted through `@SceneStorage` so window restoration reopens
/// on the same project/session.
struct MacHomeView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.openWindow) private var openWindow
    @StateObject private var vm: HomeViewModel
    @StateObject private var workbenchVM: WorkbenchViewModel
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
        _workbenchVM = StateObject(wrappedValue: WorkbenchViewModel(api: api))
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
        .onChange(of: vm.projects.map(\.path)) { _, paths in
            guard vm.hasLoaded, !vm.isLoading, vm.query.isEmpty else { return }
            if case .project(let path)? = selection, !paths.contains(path) {
                selection = .workbench
            }
        }
        .onChange(of: app.sessionGeneration) { _, _ in
            selection = .workbench
            storedSelection = MacSelection.workbench.storageKey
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
            ToolbarItem(placement: .primaryAction) {
                Button {
                    refreshAll()
                } label: {
                    DSIconView(icon: .refresh)
                }
                .accessibilityLabel(settings.mt("mac.menu.refresh"))
                .help(settings.mt("mac.menu.refresh"))
                .accessibilityIdentifier("mac.sidebar.refresh")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await createSession() }
                } label: {
                    DSIconView(icon: .newSession)
                }
                .accessibilityLabel(settings.mt("mac.menu.newSession"))
                .disabled(actionInFlight || !app.canWrite)
                .help(settings.mt("mac.menu.newSession"))
                .accessibilityIdentifier("mac.sidebar.newSession")
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: DSSpacing.sm) {
            DSIconView(icon: .search, size: .small)
                .foregroundStyle(Color.piTextSecondary)
            TextField(settings.mt("mac.sidebar.searchPlaceholder"), text: $searchText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .accessibilityIdentifier("mac.sidebar.search")
                .onSubmit { selectFirstEntry() }
            if searchText.isEmpty {
                Text(verbatim: "⌘K")
                    .font(piFont(10, weight: .medium, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .accessibilityHidden(true)
            } else {
                Button {
                    searchText = ""
                } label: {
                    DSIconView(icon: .closeCircleFill, size: .small)
                        .foregroundStyle(Color.piTextSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(settings.t("common.cancel"))
            }
        }
        .padding(.horizontal, DSSpacing.cardInset)
        .frame(minHeight: 32)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.sm)
        .padding(.horizontal, DSSpacing.md)
        .padding(.top, DSSpacing.md)
        .padding(.bottom, DSSpacing.xs)
    }

    private func errorRow(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
            DSIconView(icon: .warning, size: .small)
                .foregroundStyle(Color.piWarning)
            Text(message)
                .font(piFont(13, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DSSpacing.cardInset)
        .padding(.vertical, DSSpacing.xs)
        .accessibilityIdentifier("mac.sidebar.error")
    }

    @ViewBuilder
    private var sidebarList: some View {
        if vm.isLoading && vm.projects.isEmpty && vm.query.isEmpty {
            LoadingStateView(text: settings.t("home.loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = vm.error, vm.projects.isEmpty {
            ErrorStateView(
                message: APIErrorMessage.describe(error, settings: settings),
                retryTitle: settings.t("common.retry")
            ) {
                Task { await vm.load() }
            }
        } else if vm.projects.isEmpty && !vm.query.isEmpty {
            EmptyStateView(
                icon: .search,
                title: settings.t("home.search.empty"),
                message: ""
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("home.search.empty")
        } else if vm.projects.isEmpty {
            EmptyStateView(
                icon: .folder,
                title: settings.t("home.empty.title"),
                message: settings.t("home.empty.message")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: $selection) {
                Section {
                    HStack(spacing: DSSpacing.sm) {
                        DSIconView(icon: .terminalFill, size: .small)
                            .foregroundStyle(selection == .workbench ? Color.piAccent : Color.piTextSecondary)
                        Text(settings.t("home.workbench"))
                            .font(piFont(13, weight: .medium, scale: scale))
                            .foregroundStyle(Color.piTextPrimary)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 32)
                    .tag(MacSelection.workbench)
                    .accessibilityIdentifier("mac.sidebar.workbench")
                    .accessibilityAddTraits(selection == .workbench ? [.isSelected] : [])
                }
                Section {
                    if vm.projects.isEmpty {
                        if !vm.query.isEmpty {
                            Text(settings.t("home.search.empty"))
                                .font(piFont(15, scale: scale))
                                .foregroundStyle(Color.piTextSecondary)
                                .accessibilityIdentifier("home.search.empty")
                        }
                    } else {
                        ForEach(projectOrder, id: \.self) { index in
                            let project = vm.projects[index]
                            MacSidebarProjectRow(project: project, liveText: settings.t("home.live"))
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
                    DSSectionHeader(title: settings.t("home.section.projects"))
                }

            }
            .listStyle(.sidebar)
            .accessibilityIdentifier("mac.sidebar.list")
        }
    }

    private var moreProjectsRow: some View {
        HStack(spacing: DSSpacing.md) {
            Text(String(format: settings.t("home.moreProjects"), vm.hidden))
                .font(piFont(13, scale: scale))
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
        case .workbench:
            MacWorkbenchDetail(workbenchVM: workbenchVM, onOpenSession: { session in
                selection = .session(id: session.id, title: session.title)
            }, onOpenProject: { project in
                selection = .project(path: project.path)
            })
            .id(MacDetailIdentity.workbench)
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
            icon: .sidebarLeft,
            title: settings.mt("mac.detail.empty.title"),
            message: settings.mt("mac.detail.empty.message")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.piBackground)
        .accessibilityIdentifier("mac.detail.empty")
    }

    private var dropHighlight: some View {
        RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
            .stroke(Color.piAccent, lineWidth: 3)
            .padding(DSSpacing.xs)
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
        Task { await workbenchVM.load() }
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
        guard selection == nil else { return }
        if let restored = MacSelection(storageKey: storedSelection) {
            selection = restored
        } else {
            selection = .workbench
        }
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
        if case .workbench? = selection, let focus = workbenchVM.focus {
            let cwd = focus.project.isEmpty ? focus.cwd : focus.project
            if let match = vm.projects.first(where: { $0.path == cwd }) {
                return match
            }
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
            let result = try await app.api.enterProject(path: target.path, forceNew: true)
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

/// Refined macOS sidebar project row: neutral folder glyph, compact title, monospaced
/// path and a single LiveBadge; selection is handled natively by the sidebar List.
private struct MacSidebarProjectRow: View {
    let project: Project
    let liveText: String
    @Environment(\.appScale) private var scale

    var body: some View {
        HStack(alignment: .center, spacing: DSSpacing.sm) {
            DSIconView(icon: .folder, size: .small)
                .foregroundStyle(Color.piTextSecondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                HStack(spacing: DSSpacing.sm) {
                    Text(project.name.isEmpty ? project.path : project.name)
                        .font(piFont(13, weight: .medium, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .lineLimit(1)
                    if project.live {
                        LiveBadge(text: liveText)
                    }
                }
                let pathText = project.shortPath.isEmpty ? project.path : project.shortPath
                if !pathText.isEmpty, pathText != project.name {
                    Text(pathText)
                        .font(piFont(11, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 40)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(project.name.isEmpty ? project.path : project.name)
        .accessibilityValue(project.live ? liveText : (project.shortPath.isEmpty ? project.path : project.shortPath))
    }
}

/// macOS workbench detail: same attention/focus/recent content as iOS; project list
/// already lives in the sidebar, so the "all projects" row is omitted.
private struct MacWorkbenchDetail: View {
    @ObservedObject var workbenchVM: WorkbenchViewModel
    let onOpenSession: (SessionSummary) -> Void
    let onOpenProject: (Project) -> Void
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.piReduceMotion) private var reduceMotion
    @State private var expandedAttention = false
    @State private var showFocusPicker = false
    @State private var renameTarget: SessionSummary?
    @State private var portfolioLine: PortfolioLine?
    @State private var hoveredSessionId: String?

    private let contentMaxWidth: CGFloat = 760

    private var visibleAttention: [SessionSummary] {
        guard let focusId = workbenchVM.focus?.id else { return workbenchVM.attention }
        return workbenchVM.attention.filter { $0.id != focusId }
    }

    var body: some View {
        Group {
            if !workbenchVM.hasLoaded && workbenchVM.error == nil {
                LoadingStateView(text: settings.t("home.workbench.loading"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.piBackground)
            } else if let error = workbenchVM.error, !workbenchVM.hasLoaded {
                ErrorStateView(
                    message: APIErrorMessage.describe(error, settings: settings),
                    retryTitle: settings.t("common.retry")
                ) {
                    Task { await workbenchVM.load() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.piBackground)
            } else {
                content
            }
        }
        .background(Color.piBackground)
        .navigationTitle(settings.t("home.workbench"))
        .sheet(isPresented: $showFocusPicker) {
            FocusPickerSheet(vm: workbenchVM) { id in
                showFocusPicker = false
                Task { await workbenchVM.setPinnedFocus(id) }
            }
            .environmentObject(settings)
            .sheetSizing(minWidth: 360, minHeight: 400)
        }
        .sheet(item: $renameTarget) { session in
            SessionRenameSheet(initialTitle: session.title) { title in
                await rename(session, title: title)
            }
            .environmentObject(settings)
            .sheetSizing(minWidth: 420, minHeight: 220)
        }
        .sheet(item: $portfolioLine) { line in
            PortfolioLineSheet(
                line: line,
                awaiting: line.attentionCount(in: workbenchVM.attention),
                onOpenProject: onOpenProject
            )
            .environmentObject(settings)
            .sheetSizing(minWidth: 420, minHeight: 480)
        }
        .task {
            await workbenchVM.loadIfNeeded()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                await workbenchVM.load(silent: true)
            }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DSSpacing.xxl) {
                if let error = workbenchVM.error, workbenchVM.hasLoaded {
                    DSBanner(
                        icon: .warning,
                        text: String(format: settings.t("home.workbench.stale"),
                                     APIErrorMessage.describe(error, settings: settings)),
                        color: .piWarning,
                        identifier: "mac.workbench.error"
                    )
                }

                if !workbenchVM.portfolio.isEmpty {
                    VStack(alignment: .leading, spacing: DSSpacing.lg) {
                        sectionHeader("home.portfolio", count: workbenchVM.portfolio.count)
                        ForEach(workbenchVM.portfolio) { line in
                            Button {
                                portfolioLine = line
                            } label: {
                                PortfolioLineCard(
                                    line: line,
                                    awaiting: line.attentionCount(in: workbenchVM.attention)
                                )
                            }
                            .buttonStyle(.plain)
                            .contentShape(Rectangle())
                            .accessibilityHint(settings.t("home.workbench.open"))
                            .accessibilityIdentifier("home.portfolio.\(line.id)")
                        }
                    }
                }

                if !visibleAttention.isEmpty {
                    VStack(alignment: .leading, spacing: DSSpacing.lg) {
                        sectionHeader("home.workbench.attention", count: visibleAttention.count)
                        let shown = expandedAttention
                            ? visibleAttention
                            : Array(visibleAttention.prefix(3))
                        ForEach(shown) { session in
                            Button {
                                onOpenSession(session)
                            } label: {
                                WorkbenchAttentionCard(session: session)
                            }
                            .buttonStyle(.plain)
                            .contentShape(Rectangle())
                            .accessibilityIdentifier("home.attention.\(session.id)")
                            .contextMenu { rowActions(session) }
                        }
                        if visibleAttention.count > 3 {
                            Button {
                                withAnimation(reduceMotion ? nil : DSMotion.standard) {
                                    expandedAttention.toggle()
                                }
                            } label: {
                                HStack(spacing: DSSpacing.sm) {
                                    Text(expandedAttention
                                         ? settings.t("home.workbench.lessAttention")
                                         : String(format: settings.t("home.workbench.moreAttention"),
                                                  visibleAttention.count - 3))
                                        .font(piFont(12, weight: .medium, scale: scale))
                                        .foregroundStyle(Color.piAccent)
                                    DSIconView(icon: expandedAttention ? .chevronUp : .chevronDown,
                                               size: .tiny)
                                        .foregroundStyle(Color.piAccent)
                                    Spacer(minLength: 0)
                                }
                                .frame(minHeight: 32)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("mac.home.attention.more")
                        }
                    }
                }

                if let focus = workbenchVM.focus {
                    VStack(alignment: .leading, spacing: DSSpacing.lg) {
                        focusHeader
                        Button {
                            onOpenSession(focus)
                        } label: {
                            WorkbenchFocusCard(session: focus,
                                               isPinned: workbenchVM.pinnedFocusId == focus.id)
                        }
                        .buttonStyle(.plain)
                        .contentShape(Rectangle())
                        .accessibilityIdentifier("home.focus")
                        .contextMenu { rowActions(focus) }
                    }
                } else if !visibleAttention.isEmpty || !workbenchVM.recent.isEmpty {
                    VStack(alignment: .leading, spacing: DSSpacing.md) {
                        focusHeader
                        Text(settings.t("home.workbench.focus.none"))
                            .font(piFont(15, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, DSSpacing.xs)
                            .accessibilityIdentifier("home.focus.none")
                    }
                }

                if !workbenchVM.recent.isEmpty {
                    VStack(alignment: .leading, spacing: DSSpacing.xs) {
                        sectionHeader("home.workbench.recent", count: workbenchVM.recent.count)
                        VStack(spacing: DSSpacing.xxs) {
                            ForEach(workbenchVM.recent) { session in
                                Button {
                                    onOpenSession(session)
                                } label: {
                                    WorkbenchRecentRow(session: session)
                                        .padding(.horizontal, DSSpacing.md)
                                        .padding(.vertical, DSSpacing.md)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(hoveredSessionId == session.id
                                                    ? Color.piSurface : Color.clear)
                                        .clipShape(RoundedRectangle(cornerRadius: DSRadius.field,
                                                                    style: .continuous))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .onHover { hovering in
                                    if hovering {
                                        hoveredSessionId = session.id
                                    } else if hoveredSessionId == session.id {
                                        hoveredSessionId = nil
                                    }
                                }
                                .accessibilityIdentifier("home.recent.\(session.id)")
                                .contextMenu { rowActions(session) }
                            }
                        }
                        .animation(reduceMotion ? nil : DSMotion.standard, value: hoveredSessionId)
                    }
                }

                if visibleAttention.isEmpty && workbenchVM.focus == nil && workbenchVM.recent.isEmpty {
                    EmptyStateView(
                        icon: .bubbleLeftRight,
                        title: settings.t("home.workbench.empty.title"),
                        message: settings.t("home.workbench.empty.message")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DSSpacing.xxl)
                }
            }
            .frame(maxWidth: contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, DSSpacing.xxl)
            .padding(.top, DSSpacing.xxl)
            .padding(.bottom, DSSpacing.xxl)
        }
        .background(Color.piBackground)
    }

    private func sectionHeader(_ key: String, count: Int) -> some View {
        HStack(spacing: DSSpacing.sm) {
            DSSectionHeader(title: settings.t(key))
            Text(verbatim: "\(count)")
                .font(piFont(10, weight: .medium, design: .monospaced, scale: scale))
                .monospacedDigit()
                .foregroundStyle(Color.piTextSecondary)
                .accessibilityLabel(String(format: settings.t("home.workbench.count"), count))
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var focusHeader: some View {
        HStack(spacing: DSSpacing.sm) {
            DSSectionHeader(title: settings.t("home.workbench.focus"))
            Spacer(minLength: 0)
            Button {
                showFocusPicker = true
            } label: {
                HStack(spacing: DSSpacing.xxs) {
                    Text(settings.t("home.workbench.switchFocus"))
                        .font(piFont(12, weight: .semibold, scale: scale))
                    DSIconView(icon: .chevronDown, size: .micro, weight: .semibold)
                }
                .foregroundStyle(Color.piAccent)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(settings.t("home.workbench.switchFocus"))
            .accessibilityIdentifier("home.focus.switch")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func rowActions(_ session: SessionSummary) -> some View {
        Button(settings.t("session.rename")) {
            renameTarget = session
        }
        Button(settings.t(workbenchVM.pinnedFocusId == session.id ? "session.unpin" : "session.pin")) {
            let unpin = workbenchVM.pinnedFocusId == session.id
            Task { await workbenchVM.setPinnedFocus(unpin ? nil : session.id) }
        }
    }

    private func rename(_ session: SessionSummary, title raw: String) async -> String? {
        do {
            _ = try await workbenchVM.api.setSessionTitle(sessionId: session.id, title: raw)
            await workbenchVM.load()
            return nil
        } catch {
            if APIErrorMessage.isCancellation(error) { return nil }
            if let apiError = error as? APIError {
                switch apiError.statusCode {
                case 501: return settings.t("session.rename.unsupported")
                case 404: return settings.t("session.rename.notFound")
                case 409: return settings.t("session.rename.notLive")
                case 423: return settings.t("session.rename.running")
                default: break
                }
            }
            return APIErrorMessage.describe(error, settings: settings)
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
    @Environment(\.appScale) private var scale
    @State private var sessions: [SessionSummary] = []
    @State private var isLoading = false
    @State private var loadGeneration = 0
    @State private var error: Error?
    @State private var creating = false
    @State private var createError: String?
    @State private var showFiles = false
    @State private var renameTarget: SessionSummary?
    @State private var hoveredSessionId: String?
    @AppStorage(WorkbenchViewModel.focusDefaultsKey) private var pinnedFocusId = ""

    var body: some View {
        Group {
            if isLoading && sessions.isEmpty {
                LoadingStateView(text: settings.mt("mac.project.loading"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.piBackground)
            } else if let error, sessions.isEmpty {
                ErrorStateView(
                    message: APIErrorMessage.describe(error, settings: settings),
                    retryTitle: settings.t("common.retry")
                ) {
                    Task { await load() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.piBackground)
            } else {
                VStack(alignment: .leading, spacing: .zero) {
                    projectMetaHeader
                    if let error {
                        DSBanner(
                            icon: .warning,
                            text: APIErrorMessage.describe(error, settings: settings),
                            color: .piWarning,
                            identifier: "mac.project.error"
                        )
                        .padding(.horizontal, DSSpacing.xxl)
                        .padding(.bottom, DSSpacing.md)
                    }
                    if let createError {
                        DSBanner(
                            icon: .warning,
                            text: createError,
                            color: .piWarning,
                            identifier: "mac.project.newSession.error"
                        )
                        .padding(.horizontal, DSSpacing.xxl)
                        .padding(.bottom, DSSpacing.md)
                    }
                    if sessions.isEmpty {
                        ScrollView {
                            VStack(spacing: DSSpacing.xl) {
                                EmptyStateView(
                                    icon: .bubbleLeftRight,
                                    title: settings.mt("mac.project.empty"),
                                    message: ""
                                )
                                newSessionButton
                                    .frame(maxWidth: 220)
                                    .accessibilityIdentifier("project.newSession")
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, DSSpacing.xxl)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List {
                            ForEach(sessions) { session in
                                row(id: session.id, title: session.title, summary: session)
                                    .listRowBackground(Color.piBackground)
                                    .listRowSeparator(.hidden)
                                    .listRowInsets(EdgeInsets(top: DSSpacing.xxs, leading: DSSpacing.xxl,
                                                              bottom: DSSpacing.xxs, trailing: DSSpacing.xxl))
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .background(Color.piBackground)
                        .frame(maxWidth: 820)
                        .frame(maxWidth: .infinity)
                    }
                }
                .background(Color.piBackground)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.piBackground)
        .navigationTitle(project.name.isEmpty ? settings.t("project.title") : project.name)
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await createSession() }
                } label: {
                    DSIconView(icon: .newSession)
                }
                .disabled(creating || !app.canWrite)
                .help(settings.mt("mac.project.newSession"))
                .accessibilityLabel(settings.mt("mac.project.newSession"))
                .accessibilityIdentifier("mac.project.newSession")
            }
            ToolbarItem {
                Button {
                    Task { await load() }
                } label: {
                    DSIconView(icon: .refresh)
                }
                .help(settings.mt("mac.project.refresh"))
                .accessibilityLabel(settings.mt("mac.project.refresh"))
                .accessibilityIdentifier("mac.project.refresh")
            }
            ToolbarItem {
                Button {
                    showFiles = true
                } label: {
                    DSIconView(icon: .docText)
                }
                .help(settings.t("session.files"))
                .accessibilityLabel(settings.t("session.files"))
                .accessibilityIdentifier("mac.project.files")
            }
        }
        .sheet(isPresented: $showFiles) {
            FileBrowserView(
                api: api,
                projectPath: project.path,
                title: project.name.isEmpty ? settings.t("session.files") : project.name
            )
            .environmentObject(settings)
            .sheetSizing(minWidth: 520, minHeight: 620)
        }
        .sheet(item: $renameTarget) { session in
            SessionRenameSheet(initialTitle: session.title) { title in
                await rename(session, title: title)
            }
            .environmentObject(settings)
            .sheetSizing(minWidth: 420, minHeight: 220)
        }
        // Re-runs on ⌘R (`refreshToken`); switching projects recreates the view through
        // `.id(MacDetailIdentity.project(path:))` so sessions/error never leak across
        // projects.
        .task(id: refreshToken) {
            await load()
            // Poll while the pane is visible so running/finished badges update live.
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                await load()
            }
        }
    }

    private var projectMetaHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: DSSpacing.md) {
            let pathText = project.shortPath.isEmpty ? project.path : project.shortPath
            if !pathText.isEmpty {
                Text(pathText)
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Text(String(format: settings.mt("mac.project.sessionsCount"), sessions.count))
                .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                .monospacedDigit()
                .foregroundStyle(Color.piTextSecondary)
        }
        .padding(.horizontal, DSSpacing.xxl)
        .padding(.top, DSSpacing.lg)
        .padding(.bottom, DSSpacing.md)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
    }

    private var newSessionButton: some View {
        Button {
            Task { await createSession() }
        } label: {
            HStack(spacing: DSSpacing.md) {
                if creating {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    DSIconView(icon: .plusCircleFill)
                        .foregroundStyle(Color.piAccent)
                }
                Text(creating ? settings.t("project.newSession.creating") : settings.mt("mac.project.newSession"))
                    .font(piFont(15, weight: .medium, scale: scale))
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(creating || !app.canWrite)
        .accessibilityLabel(settings.mt("mac.project.newSession"))
        .accessibilityIdentifier("project.newSession")
    }

    private func row(id: String, title: String, summary: SessionSummary) -> some View {
        Button {
            onOpen(id, title)
        } label: {
            MacSessionRow(session: summary, settings: settings, isPinned: pinnedFocusId == id)
                .padding(.horizontal, DSSpacing.md)
                .padding(.vertical, DSSpacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(hoveredSessionId == id ? Color.piSurface : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: DSRadius.field, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredSessionId = id
            } else if hoveredSessionId == id {
                hoveredSessionId = nil
            }
        }
        .accessibilityIdentifier("session.\(id)")
        .contextMenu {
            Button(settings.t("session.rename")) {
                renameTarget = summary
            }
            Button(settings.t(pinnedFocusId == id ? "session.unpin" : "session.pin")) {
                togglePin(id)
            }
            Divider()
            Button(settings.mt("mac.window.openInNewWindow")) {
                onOpenWindow(id)
            }
            Button(settings.mt("mac.window.copyLink")) {
                copyLink(id)
            }
        }
    }

    private func togglePin(_ id: String) {
        if pinnedFocusId == id {
            pinnedFocusId = ""
            UserDefaults.standard.removeObject(forKey: WorkbenchViewModel.focusDefaultsKey)
        } else {
            pinnedFocusId = id
        }
    }

    private func rename(_ session: SessionSummary, title raw: String) async -> String? {
        do {
            let result = try await api.setSessionTitle(sessionId: session.id, title: raw)
            if let index = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions[index].title = result.title
            }
            await load()
            return nil
        } catch {
            if APIErrorMessage.isCancellation(error) { return nil }
            if let apiError = error as? APIError {
                switch apiError.statusCode {
                case 501: return settings.t("session.rename.unsupported")
                case 404: return settings.t("session.rename.notFound")
                case 409: return settings.t("session.rename.notLive")
                default: break
                }
            }
            return APIErrorMessage.describe(error, settings: settings)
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
            let result = try await api.enterProject(path: project.path, forceNew: true)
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

/// macOS project session row: compact 14pt title, inline live/waiting badge, monospaced
/// time/message metadata and an optional pin glyph; hover surface is applied by the row.
private struct MacSessionRow: View {
    let session: SessionSummary
    let settings: AppSettings
    var isPinned: Bool = false
    @Environment(\.appScale) private var scale

    private var timeText: String {
        AppFormatting.sessionTime(session.updatedAt, language: settings.effectiveLanguage)
    }

    private func waitingLabel(_ kind: String) -> String {
        let key = "session.waiting.\(kind)"
        let value = settings.t(key)
        return value == key ? kind : value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            HStack(spacing: DSSpacing.sm) {
                if isPinned {
                    DSIconView(icon: .pinFill, size: .micro)
                        .foregroundStyle(Color.piAccent)
                        .accessibilityHidden(true)
                }
                Text(session.title.isEmpty ? settings.t("project.untitled") : session.title)
                    .font(piFont(14, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineLimit(1)
                if session.live {
                    if !session.waiting.isEmpty {
                        LiveBadge(text: waitingLabel(session.waiting), color: .piWarning)
                    } else if session.busy {
                        LiveBadge(text: settings.t("project.session.running"),
                                  color: .piAccent, animated: true)
                    } else {
                        LiveBadge(text: settings.t("project.session.live"), color: .piSuccess)
                    }
                }
                Spacer(minLength: 0)
                DSIconView(icon: .chevronRight, size: .tiny)
                    .foregroundStyle(Color.piTextSecondary)
            }
            HStack(spacing: DSSpacing.md) {
                if !timeText.isEmpty {
                    Text(timeText)
                        .font(piFont(11, design: .monospaced, scale: scale))
                        .monospacedDigit()
                        .foregroundStyle(Color.piTextSecondary)
                }
                if session.messageCount > 0 {
                    Text(String(format: settings.t("project.messages"), session.messageCount))
                        .font(piFont(11, scale: scale))
                        .monospacedDigit()
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
        }
        .frame(minHeight: 36)
        .accessibilityElement(children: .combine)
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
