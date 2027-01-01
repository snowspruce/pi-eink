import SwiftUI
import PiKit

enum HomeRoute: Hashable {
    case projects(openSearch: Bool)
    case project(Project)
    case portfolioList(filter: WorkLedgerFilter)
    case supervisorBrief
    case portfolioLine(id: String, name: String)
    case session(id: String, title: String)
}

struct HomeView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @StateObject private var vm: WorkbenchViewModel
    @State private var path: [HomeRoute]
    @State private var showSettings = false
    @Environment(\.appScale) private var scale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.piReduceMotion) private var reduceMotion

    init(api: APIClient) {
        _vm = StateObject(wrappedValue: WorkbenchViewModel(api: api))
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        let initialQuery = env["PI_E2E_HOME_QUERY"] ?? ""
        let initialRoute = env["PI_E2E_START_ROUTE"] ?? ""
        #else
        let initialQuery = ""
        let initialRoute = ""
        #endif
        if !initialQuery.isEmpty {
            _path = State(initialValue: [.projects(openSearch: true)])
        } else {
            switch initialRoute {
            case "portfolio":
                _path = State(initialValue: [.portfolioList(filter: .needsAction)])
            case "supervisor":
                _path = State(initialValue: [.supervisorBrief])
            case "ledgerLine":
                _path = State(initialValue: [.portfolioLine(id: "demo-line", name: "Demo Line")])
            default:
                _path = State(initialValue: [])
            }
        }
    }

    var body: some View {
        #if os(macOS)
        MacHomeView(api: app.api)
        #else
        ScrollViewReader { proxy in
            NavigationStack(path: $path) {
            WorkbenchHomeView(
                vm: vm,
                onOpenSession: { session in
                    path.append(.session(id: session.id, title: session.title))
                },
                onOpenProjects: {
                    path.append(.projects(openSearch: false))
                },
                onOpenPortfolioList: { filter in
                    path.append(.portfolioList(filter: filter))
                },
                onOpenSupervisorBrief: {
                    path.append(.supervisorBrief)
                },
                onOpenPortfolioLine: { id, name in
                    path.append(.portfolioLine(id: id, name: name))
                },
                canWrite: app.canWrite
            )
            .safeAreaInset(edge: .top, spacing: 0) { workbenchHeader }
            .toolbar(.hidden, for: .navigationBar)
            .navigationBarBackButtonHidden(true)
            .navigationDestination(for: HomeRoute.self) { route in
                switch route {
                case .projects(let openSearch):
                    ProjectsView(api: app.api, initialSearch: openSearch)
                case .project(let project):
                    ProjectSessionsView(project: project, api: app.api) { sessionId, title in
                        path.append(.session(id: sessionId, title: title))
                    }
                case .portfolioList(let filter):
                    PortfolioListView(
                        vm: vm,
                        initialFilter: filter,
                        onOpenBrief: { path.append(.supervisorBrief) }
                    ) { line in
                        path.append(.portfolioLine(id: line.id, name: line.name))
                    }
                case .supervisorBrief:
                    SupervisorBriefView(
                        vm: vm,
                        canWrite: app.canWrite,
                        onOpenSession: { sessionId in
                            path.append(.session(id: sessionId, title: ""))
                        }
                    )
                    .environmentObject(app)
                case .portfolioLine(let id, let name):
                    PortfolioLineDetailView(
                        lineId: id,
                        fallbackName: name,
                        vm: vm,
                        canEdit: app.canWrite,
                        onOpenSession: { session in
                            path.append(.session(id: session.id, title: session.title))
                        },
                        onOpenProject: { project in
                            path.append(.project(project))
                        }
                    )
                case .session(let id, let title):
                    SessionView(
                        sessionId: id,
                        initialTitle: title,
                        api: app.api,
                        cache: app.cache,
                        settings: app.settings,
                        onOpenSession: { newId, newTitle in
                            path.append(.session(id: newId, title: newTitle))
                        }
                    )
                }
            }
            .sheet(isPresented: $showSettings, onDismiss: {
                Task { await vm.load() }
            }) {
                SettingsView()
                    .environmentObject(app)
                    .environmentObject(settings)
                    .sheetSizing()
            }
            .onReceive(NotificationCenter.default.publisher(for: .piRefreshProjects)) { _ in
                Task { await vm.load() }
            }
            .onChange(of: app.pendingSessionId) { _, newValue in
                consumePendingSession(newValue)
            }
            .task { consumePendingSession(app.pendingSessionId) }
            #if DEBUG
            .task {
                if !(ProcessInfo.processInfo.environment["PI_E2E_START_ROUTE"] ?? "").isEmpty {
                    await vm.load()
                }
            }
            #endif
            .task(id: "\(path.count)-\(scenePhase == .active)") {
                guard path.isEmpty, scenePhase == .active else { return }
                await vm.load()
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                    await vm.load(silent: true)
                }
            }
            .onChange(of: app.pendingAutoloop) { _, newValue in
                consumePendingAutoloop(newValue, proxy: proxy)
            }
            .task { consumePendingAutoloop(app.pendingAutoloop, proxy: proxy) }
            }
        }
        .background(Color.piBackground.ignoresSafeArea())
        #endif
    }

    private var briefUnread: Bool {
        guard app.canWrite else { return false }
        if let brief = vm.supervisorBrief {
            return brief.state == "ready" && !brief.read
        }
        return vm.portfolioMeta?.counts.unreadBrief ?? false
    }

    private var briefHeaderVisible: Bool {
        vm.supervisorBrief?.state != "disabled"
    }

    private var workbenchHeader: some View {
        HStack(spacing: DSSpacing.xs) {
            Text(settings.t("home.workbench"))
                .font(piFont(28, weight: .bold, scale: scale))
                .foregroundStyle(Color.piTextPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: DSSpacing.sm)
            if briefHeaderVisible {
                Button {
                    path.append(.supervisorBrief)
                } label: {
                    ZStack(alignment: .topTrailing) {
                        DSIconView(icon: .sparkle, size: .control)
                            .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                        if briefUnread {
                            CountBadge(count: 1, tint: .piAccent, onTint: .piOnAccent)
                                .offset(x: 2, y: 2)
                        }
                    }
                    .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(briefUnread ? Color.piAccent : Color.piTextPrimary)
                .accessibilityLabel(settings.t(briefUnread ? "home.briefHeader.unread" : "workLedger.briefEntry"))
                .accessibilityIdentifier("home.briefHeader")
            }
            Button {
                path.append(.projects(openSearch: true))
            } label: {
                DSIconView(icon: .search, size: .control)
                    .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.piTextPrimary)
            .accessibilityLabel(settings.t("home.search.prompt"))
            .accessibilityIdentifier("home.searchButton")

            Button {
                Task { await vm.load() }
            } label: {
                Group {
                    if vm.isLoading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        DSIconView(icon: .refresh, size: .control)
                    }
                }
                .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.piTextPrimary)
            .disabled(vm.isLoading)
            .accessibilityLabel(settings.t("home.refresh"))
            .accessibilityIdentifier("home.refresh")

            Button {
                showSettings = true
            } label: {
                DSIconView(icon: .settings, size: .control)
                    .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.piTextPrimary)
            .accessibilityLabel(settings.t("home.settings"))
            .accessibilityIdentifier("home.settings")
        }
        .padding(.leading, DSSpacing.gutter)
        .padding(.trailing, DSSpacing.sm)
        .frame(minHeight: DSHitTarget.minimum)
        .padding(.top, DSSpacing.xs)
        .padding(.bottom, DSSpacing.xs)
        .background(Color.piBackground)
    }

    /// Push taps / `piapp://autoloop` set `pendingAutoloop` on AppModel: return to the
    /// root and scroll to the autoloop card section; consumed once.
    private func consumePendingAutoloop(_ pending: Bool, proxy: ScrollViewProxy) {
        guard pending else { return }
        app.pendingAutoloop = false
        if !path.isEmpty { path = [] }
        Task { @MainActor in
            await vm.load()
            // `load()` only fires the autoloop refresh; the section is not rendered until
            // that snapshot lands, and the lazy List row is addressable only afterwards.
            await vm.refreshAutoloop()
            try? await Task.sleep(nanoseconds: 400_000_000)
            proxy.scrollTo("autoloop", anchor: .top)
        }
    }

    /// Deep links set `pendingSessionId` on AppModel. When Home becomes visible (after
    /// pairing on a cold start) or the value changes, navigate straight to that session
    /// and clear the pending value so it is consumed only once.
    private func consumePendingSession(_ sessionId: String?) {
        guard let raw = sessionId else { return }
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if app.pendingSessionId == raw || app.pendingSessionId == id {
            app.pendingSessionId = nil
        }
        guard !id.isEmpty else { return }
        if case .session(let lastId, _)? = path.last, lastId == id { return }
        path = [.session(id: id, title: "")]
    }
}

struct ProjectRow: View {
    let project: Project
    let liveText: String
    var runningText: String = ""
    @Environment(\.appScale) private var scale

    private var statusText: String {
        if project.running { return runningText.isEmpty ? liveText : runningText }
        return liveText
    }

    var body: some View {
        HStack(alignment: .center, spacing: DSSpacing.cardInset) {
            DSIconView(icon: project.live || project.running ? .folderFill : .folder, size: .control)
                .foregroundStyle(project.running ? Color.piAccent
                                 : (project.live ? Color.piSuccess : Color.piAccent))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: DSSpacing.sm) {
                    Text(project.name.isEmpty ? project.path : project.name)
                        .font(piFont(16, weight: .semibold, scale: scale))
                        .lineLimit(1)
                    if project.running {
                        LiveBadge(text: statusText, color: .piAccent, animated: true)
                    } else if project.live {
                        LiveBadge(text: statusText)
                    }
                }
                Text(project.shortPath.isEmpty ? project.path : project.shortPath)
                    .font(piFont(11.5, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(project.name.isEmpty ? project.path : project.name)
        .accessibilityValue((project.live || project.running) ? statusText
                            : (project.shortPath.isEmpty ? project.path : project.shortPath))
    }
}

struct ProjectSessionsView: View {
    let project: Project
    let api: APIClient
    let onOpenSession: (String, String) -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appScale) private var scale
    @State private var sessions: [SessionSummary] = []
    @State private var isLoading = false
    @State private var error: Error?
    @State private var hasLoaded = false
    @State private var creating = false
    @State private var createError: String?
    @State private var showFiles = false
    @State private var renameTarget: SessionSummary?
    @AppStorage(WorkbenchViewModel.focusDefaultsKey) private var pinnedFocusId = ""

    init(
        project: Project,
        api: APIClient,
        onOpenSession: @escaping (String, String) -> Void = { _, _ in }
    ) {
        self.project = project
        self.api = api
        self.onOpenSession = onOpenSession
    }

    var body: some View {
        VStack(spacing: 0) {
            projectHeader
            Group {
                if isLoading && sessions.isEmpty {
                    LoadingStateView(text: settings.t("project.loading"))
                } else if let error, sessions.isEmpty {
                    ErrorStateView(
                        message: APIErrorMessage.describe(error, settings: settings),
                        retryTitle: settings.t("common.retry")
                    ) {
                        Task { await load() }
                    }
                } else if sessions.isEmpty {
                    ScrollView {
                        VStack(spacing: DSSpacing.xl) {
                            EmptyStateView(
                                icon: .bubbleLeftRight,
                                title: settings.t("project.empty.title"),
                                message: settings.t("project.empty.message")
                            )
                            newSessionButton
                                .padding(.horizontal, DSSpacing.gutter)
                            createErrorRow
                                .padding(.horizontal, DSSpacing.gutter)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, DSSpacing.xxl)
                    }
                } else {
                    List {
                        if let error {
                            DSBanner(
                                icon: .warning,
                                text: APIErrorMessage.describe(error, settings: settings),
                                color: .piWarning,
                                identifier: "project.sessions.error"
                            )
                            .listRowBackground(Color.piBackground)
                            .listRowSeparator(.hidden)
                        }
                        Section {
                            newSessionButton
                                .listRowBackground(Color.piBackground)
                                .listRowSeparatorTint(Color.piSeparator)
                            createErrorRow
                                .listRowBackground(Color.piBackground)
                                .listRowSeparator(.hidden)
                        }
                        Section {
                            ForEach(sessions) { session in
                                NavigationLink(value: HomeRoute.session(id: session.id, title: session.title)) {
                                    SessionRow(session: session, settings: settings,
                                               isPinned: pinnedFocusId == session.id)
                                }
                                .listRowBackground(Color.piBackground)
                                .listRowSeparatorTint(Color.piSeparator)
                                .accessibilityIdentifier("session.\(session.id)")
                                #if os(iOS)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    rowActionButtons(session)
                                }
                                #else
                                .contextMenu { rowActionButtons(session) }
                                #endif
                            }
                        } header: {
                            DSSectionHeader(title: "\(settings.t("project.title")) · \(sessions.count)")
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .refreshable { await load() }
                    .frame(maxWidth: PiLayout.regularMaxContentWidth)
                    .frame(maxWidth: .infinity)
                    .background(Color.piBackground.ignoresSafeArea())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.piBackground.ignoresSafeArea())
        #if os(iOS)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .edgeSwipeBack()
        #endif
        #if os(iOS)
        .navigationDestination(isPresented: $showFiles) {
            FileBrowserView(
                api: api,
                projectPath: project.path,
                title: project.name.isEmpty ? settings.t("session.files") : project.name
            )
            .environmentObject(settings)
        }
        #else
        .sheet(isPresented: $showFiles) {
            FileBrowserView(
                api: api,
                projectPath: project.path,
                title: project.name.isEmpty ? settings.t("session.files") : project.name
            )
            .environmentObject(settings)
            .sheetSizing(minWidth: 460, minHeight: 560)
        }
        #endif
        .sheet(item: $renameTarget) { session in
            SessionRenameSheet(initialTitle: session.title) { title in
                await rename(session, title: title)
            }
            .environmentObject(settings)
            .sheetSizing(minWidth: 420, minHeight: 220)
        }
        .task {
            if !hasLoaded { await load() }
            // Session status (running / finished) is server-derived; poll while the list
            // is on screen so the badge flips without a manual pull-to-refresh.
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                await load()
            }
        }
    }

    private var projectRunning: Bool {
        sessions.contains { session in
            session.waiting.isEmpty && (session.busy || session.hasRunningBackgroundTasks)
        }
    }

    private var projectLive: Bool {
        sessions.contains { $0.live || $0.hasRunningBackgroundTasks }
    }

    private var projectHeader: some View {
        HStack(spacing: DSSpacing.xs) {
            Button {
                dismiss()
            } label: {
                DSIconView(icon: .chevronLeft, size: .control)
                    .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.piTextPrimary)
            .accessibilityLabel(settings.t("common.back"))
            .accessibilityIdentifier("project.back")
            VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                HStack(spacing: DSSpacing.sm) {
                    Text(project.name.isEmpty ? settings.t("project.title") : project.name)
                        .font(piFont(17, weight: .semibold, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .lineLimit(1)
                    if project.running || projectRunning {
                        LiveBadge(text: settings.t("project.session.running"),
                                  color: .piAccent, animated: true)
                            .accessibilityIdentifier("project.status.running")
                    } else if project.live || projectLive {
                        LiveBadge(text: settings.t("project.session.live"), color: .piSuccess)
                            .accessibilityIdentifier("project.status.live")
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
            Button {
                Task { await load() }
            } label: {
                DSIconView(icon: .refresh, size: .control)
                    .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.piTextPrimary)
            .accessibilityLabel(settings.t("common.refresh"))
            Button {
                showFiles = true
            } label: {
                DSIconView(icon: .docText, size: .control)
                    .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.piTextPrimary)
            .accessibilityLabel(settings.t("session.files"))
            .accessibilityIdentifier("project.files")
        }
        .padding(.horizontal, DSSpacing.sm)
        .frame(minHeight: DSHitTarget.minimum)
        .background(Color.piBackground)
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
                    DSIconView(icon: .plusCircleFill, size: .control)
                        .foregroundStyle(Color.piAccent)
                }
                Text(creating ? settings.t("project.newSession.creating") : settings.t("project.newSession"))
                    .font(piFont(15, weight: .medium, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: DSHitTarget.minimum)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(creating)
        .accessibilityLabel(settings.t("project.newSession"))
        .accessibilityIdentifier("project.newSession")
    }

    @ViewBuilder
    private var createErrorRow: some View {
        if let createError {
            DSBanner(
                icon: .warning,
                text: createError,
                color: .piWarning,
                identifier: "project.newSession.error"
            )
        }
    }

    @ViewBuilder
    private func rowActionButtons(_ session: SessionSummary) -> some View {
        Button {
            renameTarget = session
        } label: {
            Text(settings.t("session.rename"))
        }
        .tint(.piInfo)
        Button {
            if pinnedFocusId == session.id {
                pinnedFocusId = ""
                UserDefaults.standard.removeObject(forKey: WorkbenchViewModel.focusDefaultsKey)
            } else {
                pinnedFocusId = session.id
            }
        } label: {
            Text(settings.t(pinnedFocusId == session.id ? "session.unpin" : "session.pin"))
        }
        .tint(.piAccent)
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
                case 423: return settings.t("session.rename.running")
                default: break
                }
            }
            return APIErrorMessage.describe(error, settings: settings)
        }
    }

    private func createSession() async {
        guard !creating else { return }
        creating = true
        createError = nil
        defer { creating = false }
        do {
            let result = try await api.enterProject(path: project.path, forceNew: true)
            let sessionId = (result.sessionId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if result.ok, !sessionId.isEmpty {
                let title = project.name.isEmpty ? project.path : project.name
                onOpenSession(sessionId, title)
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
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let items = try await api.sessions(project: project.path)
            if items != sessions {
                sessions = items
            }
            error = nil
            hasLoaded = true
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            self.error = error
        }
    }
}

struct SessionRow: View {
    let session: SessionSummary
    let settings: AppSettings
    var isPinned: Bool = false
    @Environment(\.appScale) private var scale

    /// "approval" / "ask" / "ui" -> localized label; unknown kinds fall back to raw.
    private func waitingLabel(_ kind: String) -> String {
        let key = "session.waiting.\(kind)"
        let label = settings.t(key)
        return label == key ? kind : label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            HStack(alignment: .center, spacing: DSSpacing.sm) {
                Text(session.title.isEmpty ? settings.t("project.untitled") : session.title)
                    .font(piFont(17, weight: .semibold, scale: scale))
                    .lineLimit(2)
                    .layoutPriority(1)
                if isPinned {
                    DSIconView(icon: .pinFill, size: .micro)
                        .foregroundStyle(Color.piAccent)
                        .accessibilityHidden(true)
                }
                if session.live || session.hasRunningBackgroundTasks {
                    if !session.waiting.isEmpty {
                        LiveBadge(
                            text: waitingLabel(session.waiting),
                            color: .piWarning
                        )
                        .accessibilityIdentifier("session.waiting.\(session.id)")
                    } else if session.busy || session.hasRunningBackgroundTasks {
                        LiveBadge(
                            text: settings.t("project.session.running"),
                            color: .piAccent,
                            animated: true
                        )
                        .accessibilityIdentifier("session.running.\(session.id)")
                    } else {
                        LiveBadge(
                            text: settings.t("project.session.live"),
                            color: .piSuccess
                        )
                        .accessibilityIdentifier("session.live.\(session.id)")
                    }
                }
            }
            HStack(spacing: DSSpacing.md) {
                let timeText = AppFormatting.sessionTime(session.updatedAt, language: settings.effectiveLanguage)
                if !timeText.isEmpty {
                    Text(timeText)
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                }
                if session.messageCount > 0 {
                    Text(String(format: settings.t("project.messages"), session.messageCount))
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                }
                if let port = session.port {
                    Text(verbatim: ":\(port)")
                        .font(piFont(12, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
            .monospacedDigit()
        }
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }
}
