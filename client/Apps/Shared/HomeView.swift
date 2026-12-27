import SwiftUI
import PiKit

enum HomeRoute: Hashable {
    case project(Project)
    case session(id: String, title: String)
}

struct HomeView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @StateObject private var vm: HomeViewModel
    @State private var path: [HomeRoute] = []
    @State private var showSettings = false
    @State private var searchText: String
    @State private var showSearch: Bool
    @FocusState private var searchFocused: Bool
    @Environment(\.appScale) private var scale
    @Environment(\.piReduceMotion) private var reduceMotion

    init(api: APIClient) {
        _vm = StateObject(wrappedValue: HomeViewModel(api: api))
        #if DEBUG
        let initialQuery = ProcessInfo.processInfo.environment["PI_E2E_HOME_QUERY"] ?? ""
        #else
        let initialQuery = ""
        #endif
        _searchText = State(initialValue: initialQuery)
        _showSearch = State(initialValue: !initialQuery.isEmpty)
    }

    var body: some View {
        #if os(macOS)
        MacHomeView(api: app.api)
        #else
        NavigationStack(path: $path) {
            content
                .safeAreaInset(edge: .top, spacing: 0) { homeHeader }
                .toolbar(.hidden, for: .navigationBar)
                .navigationBarBackButtonHidden(true)
                .navigationDestination(for: HomeRoute.self) { route in
                    switch route {
                    case .project(let project):
                        ProjectSessionsView(project: project, api: app.api) { sessionId, title in
                            path.append(.session(id: sessionId, title: title))
                        }
                    case .session(let id, let title):
                        SessionView(
                            sessionId: id,
                            initialTitle: title,
                            api: app.api,
                            cache: app.cache,
                            settings: app.settings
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
                .task { await vm.loadIfNeeded() }
                .task(id: searchText) {
                    let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard trimmed != vm.query else { return }
                    do {
                        try await Task.sleep(nanoseconds: 250_000_000)
                    } catch {
                        return
                    }
                    if Task.isCancelled { return }
                    await vm.load(query: trimmed)
                }
        }
        .background(Color.piBackground.ignoresSafeArea())
        #endif
    }

    private var homeHeader: some View {
        VStack(spacing: DSSpacing.xs) {
            HStack(spacing: DSSpacing.xs) {
                Text(settings.t("home.title"))
                    .font(piFont(22, weight: .bold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineLimit(1)
                Spacer(minLength: DSSpacing.sm)
                Button {
                    withAnimation(reduceMotion ? nil : DSMotion.standard) {
                        showSearch.toggle()
                        if showSearch {
                            searchFocused = true
                        } else {
                            searchText = ""
                        }
                    }
                } label: {
                    DSIconView(icon: .search, size: .control)
                        .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(showSearch ? Color.piAccent : Color.piTextPrimary)
                .accessibilityLabel(settings.t("home.search.prompt"))
                .accessibilityIdentifier("home.searchButton")

                Button {
                    Task { await vm.load() }
                } label: {
                    DSIconView(icon: .refresh, size: .control)
                        .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.piTextPrimary)
                .accessibilityLabel(settings.t("home.refresh"))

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
            .padding(.horizontal, DSSpacing.sm)
            .frame(minHeight: DSHitTarget.minimum)

            if showSearch {
                HStack(spacing: DSSpacing.md) {
                    DSIconView(icon: .search, size: .small)
                        .foregroundStyle(Color.piTextSecondary)
                    TextField(settings.t("home.search.prompt"), text: $searchText)
                        .textFieldStyle(.plain)
                        .font(piFont(15, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .autocorrectionDisabled()
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .accessibilityIdentifier("home.search")
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            DSIconView(icon: .closeCircleFill, size: .regular)
                                .foregroundStyle(Color.piTextSecondary)
                                .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(settings.t("common.clear"))
                    }
                }
                .padding(.horizontal, DSSpacing.lg)
                .frame(minHeight: DSHitTarget.minimum)
                .dsSurface(Color.piSurface, cornerRadius: DSRadius.field)
                .padding(.horizontal, DSSpacing.gutter)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.top, DSSpacing.xs)
        .padding(.bottom, showSearch ? DSSpacing.sm : DSSpacing.xs)
        .background(Color.piBackground)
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

    @ViewBuilder
    private var content: some View {
        if vm.isLoading && vm.projects.isEmpty {
            LoadingStateView(text: settings.t("home.loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.piBackground.ignoresSafeArea())
        } else if let error = vm.error, vm.projects.isEmpty {
            ErrorStateView(
                message: APIErrorMessage.describe(error, settings: settings),
                retryTitle: settings.t("common.retry")
            ) {
                Task { await vm.load() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.piBackground.ignoresSafeArea())
        } else if vm.projects.isEmpty && !vm.query.isEmpty {
            EmptyStateView(
                icon: .search,
                title: settings.t("home.search.empty"),
                message: ""
            )
            .accessibilityIdentifier("home.search.empty")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.piBackground.ignoresSafeArea())
        } else if vm.projects.isEmpty {
            EmptyStateView(
                icon: .folder,
                title: settings.t("home.empty.title"),
                message: settings.t("home.empty.message")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.piBackground.ignoresSafeArea())
        } else {
            List {
                if let error = vm.error {
                    DSBanner(
                        icon: .warning,
                        text: APIErrorMessage.describe(error, settings: settings),
                        color: .piWarning
                    )
                    .listRowBackground(Color.piBackground)
                    .listRowSeparator(.hidden)
                }
                ForEach(vm.projects, id: \.path) { project in
                    NavigationLink(value: HomeRoute.project(project)) {
                        ProjectRow(
                            project: project,
                            liveText: settings.t("home.live")
                        )
                    }
                    .listRowBackground(Color.piBackground)
                    .listRowSeparatorTint(Color.piSeparator)
                    .accessibilityIdentifier("project.\(project.name.isEmpty ? project.path : project.name)")
                }
                if vm.hidden > 0 {
                    moreProjectsRow
                        .listRowBackground(Color.piBackground)
                        .listRowSeparatorTint(Color.piSeparator)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .refreshable { await vm.load() }
            .frame(maxWidth: PiLayout.regularMaxContentWidth)
            .frame(maxWidth: .infinity)
            .background(Color.piBackground.ignoresSafeArea())
        }
    }

    @ViewBuilder
    private var moreProjectsRow: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            Text(String(format: settings.t("home.moreProjects"), vm.hidden))
                .font(piFont(13, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
            Button {
                Task { await vm.loadMore() }
            } label: {
                HStack(spacing: DSSpacing.sm) {
                    if vm.isLoadingMore {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(vm.isLoadingMore ? settings.t("home.loadingMore") : settings.t("home.loadMore"))
                        .font(piFont(15, weight: .medium, scale: scale))
                }
                .frame(minHeight: 44)
            }
            .disabled(vm.isLoadingMore)
            .accessibilityIdentifier("home.loadMore")
        }
    }
}

struct ProjectRow: View {
    let project: Project
    let liveText: String
    @Environment(\.appScale) private var scale

    var body: some View {
        HStack(alignment: .center, spacing: DSSpacing.cardInset) {
            DSIconView(icon: project.live ? .folderFill : .folder, size: .control)
                .foregroundStyle(project.live ? Color.piSuccess : Color.piAccent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: DSSpacing.sm) {
                    Text(project.name.isEmpty ? project.path : project.name)
                        .font(piFont(15, weight: .semibold, scale: scale))
                        .lineLimit(1)
                    if project.live {
                        LiveBadge(text: liveText)
                    }
                }
                Text(project.shortPath.isEmpty ? project.path : project.shortPath)
                    .font(piFont(12, scale: scale))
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
        .accessibilityValue(project.live ? liveText : (project.shortPath.isEmpty ? project.path : project.shortPath))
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
                                    SessionRow(session: session, settings: settings)
                                }
                                .listRowBackground(Color.piBackground)
                                .listRowSeparatorTint(Color.piSeparator)
                                .accessibilityIdentifier("session.\(session.id)")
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
        .sheet(isPresented: $showFiles) {
            FileBrowserView(
                api: api,
                projectPath: project.path,
                title: project.name.isEmpty ? settings.t("session.files") : project.name
            )
            .environmentObject(settings)
            .sheetSizing(minWidth: 460, minHeight: 560)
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
            Text(project.name.isEmpty ? settings.t("project.title") : project.name)
                .font(piFont(17, weight: .semibold, scale: scale))
                .foregroundStyle(Color.piTextPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button {
                showFiles = true
            } label: {
                DSIconView(icon: .folder, size: .control)
                    .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.piTextPrimary)
            .accessibilityLabel(settings.t("session.files"))
            .accessibilityIdentifier("project.files")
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
            sessions = items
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
    @Environment(\.appScale) private var scale

    /// "approval" / "ask" / "ui" -> localized label; unknown kinds fall back to raw.
    private func waitingLabel(_ kind: String) -> String {
        let key = "session.waiting.\(kind)"
        let label = settings.t(key)
        return label == key ? kind : label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                Text(session.title.isEmpty ? settings.t("project.untitled") : session.title)
                    .font(piFont(15, weight: .medium, scale: scale))
                    .lineLimit(2)
                if session.live {
                    if !session.waiting.isEmpty {
                        Circle()
                            .fill(Color.piWarning)
                            .frame(width: 8, height: 8)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] }
                        Text(waitingLabel(session.waiting))
                            .font(piFont(12, weight: .semibold, scale: scale))
                            .foregroundStyle(Color.piWarning)
                            .lineLimit(1)
                            .accessibilityIdentifier("session.waiting.\(session.id)")
                    } else if session.busy {
                        DSRunningDots(
                            identifier: "session.running.dots.\(session.id)",
                            scale: 1,
                            accessibilityLabel: settings.t("project.session.running")
                        )
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 * scale }
                        Text(settings.t("project.session.running"))
                            .font(piFont(12, weight: .semibold, scale: scale))
                            .foregroundStyle(Color.piAccent)
                            .lineLimit(1)
                            .accessibilityIdentifier("session.running.\(session.id)")
                    } else {
                        Text(settings.t("project.session.live"))
                            .font(piFont(12, weight: .semibold, scale: scale))
                            .foregroundStyle(Color.piSuccess)
                            .lineLimit(1)
                            .accessibilityIdentifier("session.live.\(session.id)")
                        Circle()
                            .fill(Color.piInfo)
                            .frame(width: 8, height: 8)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] }
                            .accessibilityIdentifier("session.done.\(session.id)")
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
                        .font(piFont(12, scale: scale).monospacedDigit())
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
            if !session.id.isEmpty {
                Text(String(session.id.prefix(24)))
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}
