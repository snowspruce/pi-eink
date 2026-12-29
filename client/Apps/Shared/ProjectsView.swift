import SwiftUI
import PiKit

/// Secondary project browser: searchable project list, moved off the workbench home.
struct ProjectsView: View {
    let api: APIClient
    let initialSearch: Bool

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appScale) private var scale
    @Environment(\.piReduceMotion) private var reduceMotion
    @StateObject private var vm: HomeViewModel
    @State private var searchText: String
    @State private var showSearch: Bool
    @FocusState private var searchFocused: Bool

    init(api: APIClient, initialSearch: Bool = false) {
        self.api = api
        self.initialSearch = initialSearch
        _vm = StateObject(wrappedValue: HomeViewModel(api: api))
        #if DEBUG
        let initialQuery = ProcessInfo.processInfo.environment["PI_E2E_HOME_QUERY"] ?? ""
        #else
        let initialQuery = ""
        #endif
        _searchText = State(initialValue: initialQuery)
        _showSearch = State(initialValue: initialSearch || !initialQuery.isEmpty)
    }

    var body: some View {
        VStack(spacing: .zero) {
            projectsHeader
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.piBackground.ignoresSafeArea())
        #if os(iOS)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .edgeSwipeBack()
        #endif
        .task { await vm.loadIfNeeded() }
        .task {
            guard initialSearch else { return }
            try? await Task.sleep(nanoseconds: 180_000_000)
            if !Task.isCancelled { searchFocused = true }
        }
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

    private var projectsHeader: some View {
        VStack(spacing: DSSpacing.xs) {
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
                .accessibilityIdentifier("projects.back")
                Text(settings.t("home.title"))
                    .font(piFont(17, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineLimit(1)
                let count = vm.total > 0 ? vm.total : vm.projects.count
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .font(piFont(12, weight: .medium, design: .monospaced, scale: scale))
                        .monospacedDigit()
                        .foregroundStyle(Color.piTextSecondary)
                        .accessibilityHidden(true)
                }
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
            projectList
        }
    }

    private var projectList: some View {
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
                        liveText: settings.t("home.live"),
                        runningText: settings.t("project.session.running")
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
