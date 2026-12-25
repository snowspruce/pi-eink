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
    @State private var searchText = ""

    init(api: APIClient) {
        _vm = StateObject(wrappedValue: HomeViewModel(api: api))
    }

    var body: some View {
        #if os(macOS)
        MacHomeView(api: app.api)
        #else
        NavigationStack(path: $path) {
            content
                .navigationTitle(settings.t("home.title"))
                .searchable(text: $searchText, prompt: Text(settings.t("home.search.prompt")))
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        HStack(spacing: 14) {
                            Button {
                                Task { await vm.load() }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .accessibilityLabel(settings.t("home.refresh"))

                            Button {
                                showSettings = true
                            } label: {
                                Image(systemName: "gearshape")
                            }
                            .accessibilityLabel(settings.t("home.settings"))
                            .accessibilityIdentifier("home.settings")
                        }
                    }
                }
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
        #endif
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
        if vm.isLoading && vm.projects.isEmpty && vm.tempSessions.isEmpty {
            LoadingStateView(text: settings.t("home.loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.piBackground.ignoresSafeArea())
        } else if let error = vm.error, vm.projects.isEmpty && vm.tempSessions.isEmpty {
            ErrorStateView(
                message: APIErrorMessage.describe(error, settings: settings),
                retryTitle: settings.t("common.retry")
            ) {
                Task { await vm.load() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.piBackground.ignoresSafeArea())
        } else if vm.projects.isEmpty && vm.tempSessions.isEmpty && !vm.query.isEmpty {
            EmptyStateView(
                icon: "magnifyingglass",
                title: settings.t("home.search.empty"),
                message: ""
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.piBackground.ignoresSafeArea())
        } else if vm.projects.isEmpty && vm.tempSessions.isEmpty {
            EmptyStateView(
                icon: "folder",
                title: settings.t("home.empty.title"),
                message: settings.t("home.empty.message")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.piBackground.ignoresSafeArea())
        } else {
            List {
                if let error = vm.error {
                    Section {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                            Text(APIErrorMessage.describe(error, settings: settings))
                                .font(.footnote)
                                .foregroundStyle(Color.piTextSecondary)
                        }
                    }
                }
                if !vm.projects.isEmpty {
                    Section {
                        ForEach(vm.projects, id: \.path) { project in
                            NavigationLink(value: HomeRoute.project(project)) {
                                ProjectRow(
                                    project: project,
                                    liveText: settings.t("home.live")
                                )
                            }
                            .accessibilityIdentifier("project.\(project.name.isEmpty ? project.path : project.name)")
                        }
                        if vm.hidden > 0 {
                            moreProjectsRow
                        }
                    }
                } else if !vm.query.isEmpty {
                    Section {
                        Text(settings.t("home.search.empty"))
                            .font(.subheadline)
                            .foregroundStyle(Color.piTextSecondary)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("home.search.empty")
                    }
                }
                if !vm.tempSessions.isEmpty {
                    tempSessionsSection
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
        VStack(alignment: .leading, spacing: 6) {
            Text(String(format: settings.t("home.moreProjects"), vm.hidden))
                .font(.footnote)
                .foregroundStyle(Color.piTextSecondary)
            Button {
                Task { await vm.loadMore() }
            } label: {
                HStack(spacing: 6) {
                    if vm.isLoadingMore {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(vm.isLoadingMore ? settings.t("home.loadingMore") : settings.t("home.loadMore"))
                        .font(.subheadline.weight(.medium))
                }
                .frame(minHeight: 44)
            }
            .disabled(vm.isLoadingMore)
            .accessibilityIdentifier("home.loadMore")
        }
    }

    private var tempSessionsSection: some View {
        Section {
            ForEach(vm.tempSessions) { item in
                NavigationLink(value: HomeRoute.session(id: item.id, title: item.title)) {
                    TempSessionRow(item: item, settings: settings)
                }
                .accessibilityIdentifier("temp.session.\(item.id)")
            }
        } header: {
            Text(String(format: settings.t("home.tempSessions"), vm.tempSessions.count))
        }
    }
}

struct TempSessionRow: View {
    let item: TempSession
    let settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "clock")
                    .foregroundStyle(.orange)
                Text(item.title.isEmpty ? settings.t("project.untitled") : item.title)
                    .font(piFont(15, weight: .semibold, scale: scale))
                    .lineLimit(1)
            }
            Text(item.shortPath.isEmpty ? item.cwd : item.shortPath)
                .font(.caption)
                .foregroundStyle(Color.piTextSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.title.isEmpty ? item.shortPath : item.title)
        .accessibilityValue(item.cwd)
    }
}

struct ProjectRow: View {
    let project: Project
    let liveText: String
    @Environment(\.appScale) private var scale

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: project.live ? "folder.fill" : "folder")
                .foregroundStyle(project.live ? Color.green : Color.accentColor)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(project.name.isEmpty ? project.path : project.name)
                        .font(piFont(15, weight: .semibold, scale: scale))
                        .lineLimit(1)
                    if project.live {
                        LiveBadge(text: liveText)
                    }
                }
                Text(project.shortPath.isEmpty ? project.path : project.shortPath)
                    .font(.caption)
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
    @State private var sessions: [SessionSummary] = []
    @State private var isLoading = false
    @State private var error: Error?
    @State private var hasLoaded = false
    @State private var creating = false
    @State private var createError: String?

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
                    VStack(spacing: 12) {
                        EmptyStateView(
                            icon: "bubble.left.and.bubble.right",
                            title: settings.t("project.empty.title"),
                            message: settings.t("project.empty.message")
                        )
                        newSessionButton
                            .padding(.horizontal, 24)
                        createErrorRow
                            .padding(.horizontal, 24)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                List {
                    Section {
                        newSessionButton
                        createErrorRow
                    }
                    if project.live, let liveId = project.sessionId, !liveId.isEmpty {
                        Section {
                            NavigationLink(value: HomeRoute.session(id: liveId, title: project.name)) {
                                HStack(spacing: 8) {
                                    Image(systemName: "dot.radiowaves.left.and.right")
                                        .foregroundStyle(.green)
                                    Text(settings.t("project.liveNow"))
                                        .font(.subheadline.weight(.medium))
                                    Spacer(minLength: 0)
                                }
                                .frame(minHeight: 44)
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                    Section {
                        ForEach(sessions) { session in
                            NavigationLink(value: HomeRoute.session(id: session.id, title: session.title)) {
                                SessionRow(session: session, settings: settings)
                            }
                            .accessibilityIdentifier("session.\(session.id)")
                        }
                    } header: {
                        Text("\(settings.t("project.title")) · \(sessions.count)")
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable { await load() }
                .frame(maxWidth: PiLayout.regularMaxContentWidth)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.piBackground.ignoresSafeArea())
        .navigationTitle(project.name.isEmpty ? settings.t("project.title") : project.name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel(settings.t("common.refresh"))
            }
        }
        .task {
            if !hasLoaded { await load() }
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
                Text(creating ? settings.t("project.newSession.creating") : settings.t("project.newSession"))
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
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
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Text(createError)
                    .font(.footnote)
                    .foregroundStyle(Color.piTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("project.newSession.error")
        }
    }

    private func createSession() async {
        guard !creating else { return }
        creating = true
        createError = nil
        defer { creating = false }
        do {
            let result = try await api.enterProject(path: project.path)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if session.live {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 8, height: 8)
                }
                Text(session.title.isEmpty ? settings.t("project.untitled") : session.title)
                    .font(piFont(15, weight: .medium, scale: scale))
                    .lineLimit(2)
                if session.live {
                    LiveBadge(text: settings.t("home.live"))
                }
            }
            HStack(spacing: 8) {
                let timeText = AppFormatting.sessionTime(session.updatedAt, language: settings.effectiveLanguage)
                if !timeText.isEmpty {
                    Text(timeText)
                        .font(.caption)
                        .foregroundStyle(Color.piTextSecondary)
                }
                if session.messageCount > 0 {
                    Text(String(format: settings.t("project.messages"), session.messageCount))
                        .font(.caption)
                        .foregroundStyle(Color.piTextSecondary)
                }
                if let port = session.port {
                    Text(":\(port)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            if !session.id.isEmpty {
                Text(String(session.id.prefix(24)))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}
