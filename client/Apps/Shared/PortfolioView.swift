import SwiftUI
import PiKit

enum WorkLedgerFilter: String, CaseIterable, Hashable, Identifiable {
    case needsAction
    case all
    case blocked
    case noNext
    case stale

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .needsAction: return "workLedger.filter.needsAction"
        case .all: return "workLedger.filter.all"
        case .blocked: return "workLedger.filter.blocked"
        case .noNext: return "workLedger.filter.noNext"
        case .stale: return "workLedger.filter.stale"
        }
    }
}

/// Summary + next step + blocker rows shared by the card and the detail pages.
struct PortfolioLineFacts: View {
    let line: PortfolioLine
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        if !line.next.isEmpty || !line.blocker.isEmpty {
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                if !line.next.isEmpty {
                    factRow(settings.t("portfolio.next")) {
                        Text(line.next)
                            .font(piFont(13, weight: .medium, scale: scale))
                            .foregroundStyle(Color.piTextPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !line.blocker.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: DSSpacing.xs) {
                        DSIconView(icon: .warning, size: .tiny)
                            .foregroundStyle(Color.piWarning)
                        factRow(settings.t("portfolio.blocker")) {
                            Text(line.blocker)
                                .font(piFont(13, weight: .medium, scale: scale))
                                .foregroundStyle(Color.piTextPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private func factRow<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
            Text(title)
                .font(piFont(10, weight: .semibold, scale: scale))
                .tracking(0.4)
                .foregroundStyle(Color.piTextSecondary)
                .lineLimit(1)
                .fixedSize()
            content()
            Spacer(minLength: 0)
        }
    }
}

/// Live-session count, awaiting count and metric chips (monospaced console metadata).
struct PortfolioLineFooter: View {
    let line: PortfolioLine
    var awaiting: Int = 0
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            if line.liveSessionCount > 0 {
                LiveBadge(text: String(format: settings.t("portfolio.liveCount"),
                                       line.liveSessionCount))
            }
            if awaiting > 0 {
                LiveBadge(text: String(format: settings.t("portfolio.awaiting"), awaiting),
                          color: .piWarning)
            }
            if let status = line.derived?.status, !status.isEmpty,
               line.liveSessionCount == 0 || status == "waiting" || status == "busy" {
                Text(settings.t("workLedger.status.\(status)"))
                    .font(piFont(11, weight: .semibold, design: .monospaced, scale: scale))
                    .foregroundStyle(status == "waiting" ? Color.piWarning
                                     : (status == "busy" ? Color.piAccent
                                        : (status == "live" ? Color.piSuccess : Color.piTextSecondary)))
                    .lineLimit(1)
            } else if line.liveSessionCount == 0 && line.derived == nil {
                Text(settings.t("portfolio.idle"))
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Business-line detail (iOS pushed page): declared facts, its projects and the
/// line's sessions from the polled workbench rows.
struct PortfolioLineDetailView: View {
    let lineId: String
    let fallbackName: String
    @ObservedObject var vm: WorkbenchViewModel
    var canEdit: Bool = true
    let onOpenSession: (SessionSummary) -> Void
    let onOpenProject: (Project) -> Void

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var app: AppModel
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var goalEditing: PortfolioGoal?
    @State private var fetchedSessions: [SessionSummary] = []
    @State private var sessionsLoading = false
    @State private var sessionsError: Error?

    private var line: PortfolioLine {
        vm.portfolio.first(where: { $0.id == lineId })
            ?? PortfolioLine(id: lineId, name: fallbackName)
    }

    private var briefProject: SupervisorProjectReport? {
        vm.supervisorBrief?.report?.projects.first { $0.lineId == lineId }
    }

    private var lineSessions: [SessionSummary] {
        var seen = Set<String>()
        var out: [SessionSummary] = []
        let ordered = [vm.focus].compactMap { $0 } + vm.attention + vm.recent + fetchedSessions
        for session in ordered where line.contains(cwd: session.cwd) {
            guard seen.insert(session.id).inserted else { continue }
            out.append(session)
        }
        return Array(out.sorted { lhs, rhs in
            if lhs.live != rhs.live { return lhs.live }
            return lhs.updatedAt > rhs.updatedAt
        }.prefix(20))
    }

    private func loadLineSessions() async {
        let projects = line.projects
        guard !projects.isEmpty else {
            fetchedSessions = []
            sessionsLoading = false
            sessionsError = nil
            return
        }
        sessionsLoading = true
        sessionsError = nil
        var rows: [SessionSummary] = []
        var lastError: Error?
        for project in projects {
            do {
                rows.append(contentsOf: try await app.api.sessions(project: project.path))
            } catch {
                if APIErrorMessage.isCancellation(error) { continue }
                lastError = error
            }
        }
        if Task.isCancelled { return }
        fetchedSessions = rows
        sessionsError = lastError
        sessionsLoading = false
    }

    private let cardInsets = EdgeInsets(
        top: DSSpacing.sm,
        leading: DSSpacing.gutter,
        bottom: DSSpacing.sm,
        trailing: DSSpacing.gutter
    )

    var body: some View {
        VStack(spacing: .zero) {
            header
            List {
                Section {
                    DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            if line.next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(settings.t("workLedger.noNext"))
                                    .font(piFont(13, scale: scale))
                                    .foregroundStyle(Color.piTextSecondary)
                            }
                            PortfolioLineFacts(line: line)
                            if let reviewed = line.reviewedAt, reviewed > 0 {
                                Text(String(format: settings.t("workLedger.reviewed"),
                                            AppFormatting.sessionTime(String(reviewed),
                                                                      language: settings.effectiveLanguage)))
                                    .font(piFont(11, design: .monospaced, scale: scale))
                                    .foregroundStyle(Color.piTextSecondary)
                                    .accessibilityIdentifier("ledger.reviewedAt")
                            } else {
                                Text(settings.t("workLedger.neverReviewed"))
                                    .font(piFont(11, design: .monospaced, scale: scale))
                                    .foregroundStyle(Color.piTextSecondary)
                                    .accessibilityIdentifier("ledger.reviewedAt")
                            }
                            PortfolioLineFooter(
                                line: line,
                                awaiting: line.attentionCount(in: vm.attention)
                            )
                        }
                    }
                    .listRowBackground(Color.piBackground)
                    .listRowSeparator(.hidden)
                    .listRowInsets(cardInsets)
                }

                // Step 2 WP1a: declared goals with their derived status. Hidden when the
                // line declares none (older servers send no goal keys at all).
                if !line.goals.isEmpty || line.goalsError != nil {
                    Section {
                        if let goalsError = line.goalsError {
                            PortfolioGoalErrorRow(code: goalsError)
                                .listRowBackground(Color.piBackground)
                                .listRowSeparatorTint(Color.piSeparator)
                                .listRowInsets(cardInsets)
                                .accessibilityIdentifier("portfolioLine.goals.error")
                        }
                        ForEach(line.goals) { goal in
                            PortfolioGoalRow(
                                goal: goal,
                                onUpdate: canEdit && goal.method.isManual ? { goalEditing = goal } : nil
                            )
                            .listRowBackground(Color.piBackground)
                            .listRowSeparatorTint(Color.piSeparator)
                            .listRowInsets(EdgeInsets(top: DSSpacing.md, leading: DSSpacing.gutter,
                                                      bottom: DSSpacing.md, trailing: DSSpacing.gutter))
                            .accessibilityIdentifier("portfolioLine.goal.\(goal.id)")
                        }
                    } header: {
                        DSSectionHeader(title: "\(settings.t("portfolio.goals")) · \(line.goals.count)")
                            .accessibilityIdentifier("portfolioLine.goals")
                    }
                }

                if let bp = briefProject {
                    Section {
                        DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
                            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                                HStack(spacing: DSSpacing.sm) {
                                    let raw = bp.status.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !raw.isEmpty {
                                        StatusBadge(
                                            text: SupervisorBriefFormatting.statusLabel(raw, settings: settings),
                                            color: SupervisorBriefFormatting.statusColor(raw)
                                        )
                                    }
                                    Spacer(minLength: 0)
                                }
                                if !bp.progress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Text(bp.progress)
                                        .font(piFont(13, weight: .medium, scale: scale))
                                        .foregroundStyle(Color.piTextPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .accessibilityIdentifier("portfolio.briefProgress")
                                }
                                if let risk = bp.risks.first {
                                    HStack(alignment: .firstTextBaseline, spacing: DSSpacing.xs) {
                                        DSIconView(icon: .warning, size: .tiny)
                                            .foregroundStyle(Color.piWarning)
                                        Text(risk)
                                            .font(piFont(13, scale: scale))
                                            .foregroundStyle(Color.piWarning)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .accessibilityIdentifier("portfolio.briefRisk")
                                }
                                let next = SupervisorBriefFormatting.nextAction(for: bp)
                                if !next.isEmpty {
                                    HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                                        Text(settings.t("portfolio.next"))
                                            .font(piFont(10, weight: .semibold, scale: scale))
                                            .tracking(0.4)
                                            .foregroundStyle(Color.piTextSecondary)
                                            .fixedSize()
                                        Text(next)
                                            .font(piFont(13, weight: .medium, scale: scale))
                                            .foregroundStyle(Color.piTextPrimary)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 0)
                                    }
                                    .accessibilityIdentifier("portfolio.briefNext")
                                }
                            }
                        }
                        .listRowBackground(Color.piBackground)
                        .listRowSeparator(.hidden)
                        .listRowInsets(cardInsets)
                    } header: {
                        DSSectionHeader(title: settings.t("portfolio.briefSection"))
                    }
                }

                Section {
                    if line.projects.isEmpty {
                        emptyRow(settings.t("portfolio.projects.empty"),
                                 identifier: "portfolio.projects.empty")
                    } else {
                        ForEach(line.projects, id: \.path) { project in
                            Button {
                                onOpenProject(project)
                            } label: {
                                DSListRow(
                                    title: project.name.isEmpty ? project.path : project.name,
                                    subtitle: project.shortPath,
                                    showsChevron: true,
                                    trailing: {
                                        if project.running {
                                            LiveBadge(text: settings.t("project.session.running"),
                                                      color: .piAccent, animated: true)
                                                .accessibilityIdentifier("portfolio.project.\(project.name).running")
                                        } else if project.live {
                                            LiveBadge(text: settings.t("project.session.live"))
                                        }
                                    }
                                )
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.piBackground)
                            .listRowSeparatorTint(Color.piSeparator)
                            .accessibilityIdentifier("portfolio.project.\(project.name)")
                        }
                    }
                } header: {
                    DSSectionHeader(
                        title: "\(settings.t("portfolio.projects")) · \(line.projects.count)")
                }

                Section {
                    if sessionsLoading && lineSessions.isEmpty {
                        emptyRow(settings.t("common.loading"),
                                 identifier: "portfolio.sessions.loading")
                    } else if let sessionsError, lineSessions.isEmpty {
                        sessionsErrorRow(sessionsError)
                    } else if lineSessions.isEmpty {
                        emptyRow(settings.t("portfolio.sessions.empty"),
                                 identifier: "portfolio.sessions.empty")
                    } else {
                        ForEach(lineSessions) { session in
                            Button {
                                onOpenSession(session)
                            } label: {
                                WorkbenchRecentRow(session: session)
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.piBackground)
                            .listRowSeparatorTint(Color.piSeparator)
                            .listRowInsets(EdgeInsets(top: DSSpacing.md, leading: DSSpacing.gutter,
                                                      bottom: DSSpacing.md, trailing: DSSpacing.gutter))
                            .accessibilityHint(settings.t("home.workbench.open"))
                            .accessibilityIdentifier("portfolio.session.\(session.id)")
                        }
                    }
                } header: {
                    DSSectionHeader(
                        title: "\(settings.t("portfolio.sessions")) · \(lineSessions.count)")
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: PiLayout.regularMaxContentWidth)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.piBackground.ignoresSafeArea())
        #if os(iOS)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .edgeSwipeBack()
        #endif
        .sheet(isPresented: $editing) {
            WorkLedgerEditSheet(line: line) { next, blocker in
                _ = try await vm.updatePortfolioLine(id: line.id, next: next, blocker: blocker)
            }
            .environmentObject(settings)
            .sheetSizing(minWidth: 420, minHeight: 280)
        }
        .sheet(item: $goalEditing) { goal in
            GoalCurrentSheet(goal: goal) { current, detail in
                _ = try await vm.updateGoalCurrent(lineId: line.id, goalId: goal.id,
                                                   current: current, detail: detail)
            }
            .environmentObject(settings)
            .sheetSizing(minWidth: 420, minHeight: 260)
        }
        .task {
            await vm.refreshPortfolio()
            await loadLineSessions()
        }
    }

    private func sessionsErrorRow(_ error: Error) -> some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            Text(APIErrorMessage.describe(error, settings: settings))
                .font(piFont(13, scale: scale))
                .foregroundStyle(Color.piWarning)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("portfolio.sessions.error")
            Button(settings.t("common.retry")) {
                Task { await loadLineSessions() }
            }
            .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .inline))
            .accessibilityIdentifier("portfolio.sessions.retry")
        }
        .listRowBackground(Color.piBackground)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: DSSpacing.md, leading: DSSpacing.gutter,
                                  bottom: DSSpacing.md, trailing: DSSpacing.gutter))
    }

    private var header: some View {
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
            .accessibilityIdentifier("portfolio.back")
            Text(line.name)
                .font(piFont(17, weight: .semibold, scale: scale))
                .foregroundStyle(Color.piTextPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if canEdit {
                Button {
                    editing = true
                } label: {
                    DSIconView(icon: .pencil, size: .control)
                        .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.piTextPrimary)
                .accessibilityLabel(settings.t("workLedger.edit"))
                .accessibilityIdentifier("ledger.edit")
            }
        }
        .padding(.horizontal, DSSpacing.sm)
        .frame(minHeight: DSHitTarget.minimum)
        .background(Color.piBackground)
    }

    private func emptyRow(_ text: String, identifier: String) -> some View {
        Text(text)
            .font(piFont(15, scale: scale))
            .foregroundStyle(Color.piTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .listRowBackground(Color.piBackground)
            .listRowSeparator(.hidden)
            .listRowInsets(cardInsets)
            .accessibilityIdentifier(identifier)
    }
}

extension PortfolioLine {
    /// Server-derived attention reasons, with a local fallback for older servers.
    var ledgerAttentionReasons: [String] {
        if let derived { return derived.attentionReasons }
        var reasons: [String] = []
        if !blocker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { reasons.append("blocker") }
        if next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { reasons.append("no_next") }
        if reviewedAt == nil { reasons.append("stale_review") }
        return reasons
    }

    /// A line needs action when the server-derived ledger marks any reason. The local
    /// fallback covers old viewers without `derived`.
    func needsAttention(in sessions: [SessionSummary]) -> Bool {
        if derived != nil { return !ledgerAttentionReasons.isEmpty }
        return !blocker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || attentionCount(in: sessions) > 0
    }

    func matchesLedgerFilter(_ filter: WorkLedgerFilter) -> Bool {
        let reasons = Set(ledgerAttentionReasons)
        switch filter {
        case .needsAction: return !reasons.isEmpty
        case .all: return true
        case .blocked: return reasons.contains("blocker")
        case .noNext: return reasons.contains("no_next")
        case .stale: return reasons.contains("stale_review")
        }
    }
}

/// Secondary work-ledger browser opened from the workbench quiet entry. Compact rows,
/// action filters, inline edit sheet and the supervisor-brief entry live here; Home
/// never renders business-line cards.
struct PortfolioListView: View {
    @ObservedObject var vm: WorkbenchViewModel
    let initialFilter: WorkLedgerFilter
    let onOpenBrief: () -> Void
    let onOpenLine: (PortfolioLine) -> Void

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var app: AppModel
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss
    @State private var filter: WorkLedgerFilter
    @State private var editTarget: PortfolioLine?

    init(
        vm: WorkbenchViewModel,
        initialFilter: WorkLedgerFilter = .needsAction,
        onOpenBrief: @escaping () -> Void = {},
        onOpenLine: @escaping (PortfolioLine) -> Void
    ) {
        self.vm = vm
        self.initialFilter = initialFilter
        self.onOpenBrief = onOpenBrief
        self.onOpenLine = onOpenLine
        _filter = State(initialValue: initialFilter)
    }

    private func briefProject(for line: PortfolioLine) -> SupervisorProjectReport? {
        vm.supervisorBrief?.report?.projects.first { $0.lineId == line.id }
    }

    private func matchesFilter(_ line: PortfolioLine) -> Bool {
        if line.matchesLedgerFilter(filter) { return true }
        guard let bp = briefProject(for: line) else { return false }
        let status = bp.status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch filter {
        case .blocked: return status == "blocked"
        case .noNext: return SupervisorBriefFormatting.nextAction(for: bp).isEmpty
        case .needsAction: return status == "blocked"
        case .all, .stale: return false
        }
    }

    private var filteredLines: [PortfolioLine] {
        let matched = vm.portfolio.filter { matchesFilter($0) }
        return matched.enumerated().sorted { lhs, rhs in
            let lp = priority(lhs.element)
            let rp = priority(rhs.element)
            return lp == rp ? lhs.offset < rhs.offset : lp < rp
        }.map(\.element)
    }

    private func priority(_ line: PortfolioLine) -> Int {
        let reasons = Set(line.ledgerAttentionReasons)
        if line.derived?.status == "waiting" || reasons.contains("waiting") { return 0 }
        let briefStatus = briefProject(for: line)?.status.lowercased() ?? ""
        if briefStatus == "blocked" || reasons.contains("blocker") { return 1 }
        if reasons.contains("no_next") { return 2 }
        if reasons.contains("stale_review") { return 3 }
        return 4
    }

    private var canWrite: Bool { app.canWrite }

    var body: some View {
        VStack(spacing: .zero) {
            header
            filterBar
            if vm.portfolio.isEmpty {
                if !vm.hasLoadedPortfolio && vm.portfolioError == nil {
                    LoadingStateView(text: settings.t("common.loading"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.piBackground.ignoresSafeArea())
                } else if let error = vm.portfolioError {
                    ErrorStateView(
                        message: APIErrorMessage.describe(error, settings: settings),
                        retryTitle: settings.t("common.retry")
                    ) {
                        Task { await vm.refreshLedger() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.piBackground.ignoresSafeArea())
                    .accessibilityIdentifier("ledger.errorState")
                } else {
                    EmptyStateView(
                        icon: .flowchart,
                        title: settings.t("portfolio.empty.title"),
                        message: settings.t("portfolio.empty.message")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.piBackground.ignoresSafeArea())
                }
            } else {
                ledgerList
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.piBackground.ignoresSafeArea())
        #if os(iOS)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .edgeSwipeBack()
        #endif
        .task { await vm.refreshPortfolio() }
        .sheet(item: $editTarget) { line in
            WorkLedgerEditSheet(line: line) { next, blocker in
                _ = try await vm.updatePortfolioLine(id: line.id, next: next, blocker: blocker)
            }
            .environmentObject(settings)
            .sheetSizing(minWidth: 420, minHeight: 280)
        }
    }

    private var header: some View {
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
            .accessibilityIdentifier("portfolioList.back")
            Text(settings.t("home.portfolio"))
                .font(piFont(17, weight: .semibold, scale: scale))
                .foregroundStyle(Color.piTextPrimary)
                .lineLimit(1)
            Text(verbatim: "\(filteredLines.count)/\(vm.portfolio.count)")
                .font(piFont(12, weight: .medium, design: .monospaced, scale: scale))
                .monospacedDigit()
                .foregroundStyle(Color.piTextSecondary)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DSSpacing.sm)
        .frame(minHeight: DSHitTarget.minimum)
        .background(Color.piBackground)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DSSpacing.lg) {
                ForEach(WorkLedgerFilter.allCases) { item in
                    Button {
                        filter = item
                    } label: {
                        Text(settings.t(item.titleKey))
                            .font(piFont(13, weight: item == filter ? .semibold : .medium, scale: scale))
                            .foregroundStyle(item == filter ? Color.piAccent : Color.piTextSecondary)
                            .frame(minWidth: DSHitTarget.minimum, minHeight: DSHitTarget.minimum)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(item == filter ? [.isSelected] : [])
                    .accessibilityIdentifier("workLedger.filter.\(item.rawValue)")
                }
            }
            .padding(.horizontal, DSSpacing.gutter)
        }
        .background(Color.piBackground)
    }

    private var ledgerList: some View {
        List {
            if let error = vm.portfolioError {
                DSBanner(
                    icon: .warning,
                    text: APIErrorMessage.describe(error, settings: settings),
                    color: .piWarning,
                    retryTitle: settings.t("common.retry"),
                    retryIdentifier: "ledger.retry",
                    onRetry: { Task { await vm.refreshLedger() } },
                    identifier: "ledger.error"
                )
                .listRowBackground(Color.piBackground)
                .listRowSeparator(.hidden)
                .listRowInsets(ledgerInsets)
            }
            if vm.supervisorBrief?.state != "disabled" {
                Section {
                    Button {
                        onOpenBrief()
                    } label: {
                        BriefOverviewCard(
                            brief: vm.supervisorBrief,
                            title: settings.t("supervisor.overallGoal"),
                            unread: briefUnread
                        )
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.piBackground)
                    .listRowSeparator(.hidden)
                    .listRowInsets(ledgerInsets)
                    .accessibilityIdentifier("workLedger.briefEntry")
                }
            }

            Section {
                if filteredLines.isEmpty {
                    Text(settings.t(filter == .needsAction
                                    ? "workLedger.emptyFilter" : "workLedger.emptyFilterMatch"))
                        .font(piFont(15, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparator(.hidden)
                        .listRowInsets(ledgerInsets)
                        .accessibilityIdentifier("workLedger.empty")
                } else {
                    ForEach(filteredLines) { line in
                        Button {
                            onOpenLine(line)
                        } label: {
                            PortfolioListLineRow(line: line, brief: briefProject(for: line))
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparatorTint(Color.piSeparator)
                        .listRowInsets(ledgerInsets)
                        .accessibilityLabel(Text(ledgerRowLabel(line)))
                        .accessibilityIdentifier("portfolioList.line.\(line.id)")
                        #if os(iOS)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if canWrite {
                                Button(settings.t("workLedger.edit")) {
                                    editTarget = line
                                }
                                .tint(.piAccent)
                            }
                        }
                        #else
                        .contextMenu {
                            if canWrite {
                                Button(settings.t("workLedger.edit")) { editTarget = line }
                            }
                        }
                        #endif
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await vm.refreshPortfolio() }
        .frame(maxWidth: PiLayout.regularMaxContentWidth)
        .frame(maxWidth: .infinity)
    }

    private func ledgerRowLabel(_ line: PortfolioLine) -> String {
        let bp = briefProject(for: line)
        var parts = [line.name]
        let rawStatus = (bp?.status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                         ? bp?.status : line.derived?.status) ?? ""
        if !rawStatus.isEmpty {
            let label = SupervisorBriefFormatting.statusLabel(rawStatus, settings: settings)
            if !label.isEmpty { parts.append(label) }
        }
        let progress = bp?.progress.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let next = line.next.trimmingCharacters(in: .whitespacesAndNewlines)
        let briefNext = bp.map(SupervisorBriefFormatting.nextAction) ?? ""
        let effectiveNext = !next.isEmpty ? next : briefNext
        if !progress.isEmpty && progress != effectiveNext {
            parts.append(progress)
        }
        parts.append(effectiveNext.isEmpty ? settings.t("workLedger.noNext") : effectiveNext)
        let blocker = line.blocker.trimmingCharacters(in: .whitespacesAndNewlines)
        let risk = !blocker.isEmpty ? blocker : (bp?.risks.first ?? "")
        if !risk.isEmpty {
            parts.append(settings.t("portfolio.blocker") + ": " + risk)
        }
        parts.append(reviewedText(line.reviewedAt))
        return parts.joined(separator: ", ")
    }

    private var ledgerInsets: EdgeInsets {
        EdgeInsets(top: DSSpacing.xs, leading: DSSpacing.gutter,
                   bottom: DSSpacing.xs, trailing: DSSpacing.gutter)
    }

    private var briefUnread: Bool {
        if let brief = vm.supervisorBrief {
            return brief.state == "ready" && !brief.read
        }
        return vm.portfolioMeta?.counts.unreadBrief ?? false
    }

    private func reviewedText(_ reviewedAt: Int?) -> String {
        guard let reviewedAt, reviewedAt > 0 else { return settings.t("workLedger.neverReviewed") }
        let raw = AppFormatting.sessionTime(String(reviewedAt), language: settings.effectiveLanguage)
        return String(format: settings.t("workLedger.reviewed"), raw)
    }
}

private struct PortfolioListLineRow: View {
    let line: PortfolioLine
    let brief: SupervisorProjectReport?
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    private var rawStatus: String {
        let briefStatus = brief?.status.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !briefStatus.isEmpty { return briefStatus }
        return line.derived?.status ?? ""
    }

    private var progressText: String {
        let briefProgress = brief?.progress.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !briefProgress.isEmpty { return briefProgress }
        let next = line.next.trimmingCharacters(in: .whitespacesAndNewlines)
        return next.isEmpty ? settings.t("workLedger.noNext") : next
    }

    private var nextText: String {
        let next = line.next.trimmingCharacters(in: .whitespacesAndNewlines)
        if !next.isEmpty { return next == progressText ? "" : next }
        return brief.map(SupervisorBriefFormatting.nextAction) ?? ""
    }

    private var riskText: String {
        let blocker = line.blocker.trimmingCharacters(in: .whitespacesAndNewlines)
        if !blocker.isEmpty { return blocker }
        return brief?.risks.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var updatedText: String {
        guard let reviewed = line.reviewedAt, reviewed > 0 else { return "" }
        return AppFormatting.sessionTime(String(reviewed), language: settings.effectiveLanguage)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                let status = rawStatus.trimmingCharacters(in: .whitespacesAndNewlines)
                if !status.isEmpty {
                    StatusBadge(
                        text: SupervisorBriefFormatting.statusLabel(status, settings: settings),
                        color: SupervisorBriefFormatting.statusColor(status)
                    )
                    .accessibilityIdentifier("portfolioList.line.\(line.id).status")
                }
                Text(line.name)
                    .font(piFont(16, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                DSIconView(icon: .chevronRight, size: .tiny)
                    .foregroundStyle(Color.piTextSecondary)
            }
            Text(progressText)
                .font(piFont(13, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("portfolioList.line.\(line.id).progress")
            if !nextText.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                    Text(settings.t("portfolio.next"))
                        .font(piFont(10, weight: .semibold, scale: scale))
                        .tracking(0.4)
                        .foregroundStyle(Color.piTextSecondary)
                        .fixedSize()
                    Text(nextText)
                        .font(piFont(12, weight: .medium, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .accessibilityIdentifier("portfolioList.line.\(line.id).next")
            }
            if !riskText.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: DSSpacing.xs) {
                    DSIconView(icon: .warning, size: .tiny)
                        .foregroundStyle(Color.piWarning)
                        .accessibilityHidden(true)
                    Text(riskText)
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piWarning)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .accessibilityIdentifier("portfolioList.line.\(line.id).risk")
            }
            if !updatedText.isEmpty {
                Text(String(format: settings.t("workLedger.reviewed"), updatedText))
                    .font(piFont(10, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, DSSpacing.xs)
        .frame(minHeight: DSHitTarget.minimum, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct WorkLedgerEditSheet: View {
    let line: PortfolioLine
    let onSave: (String, String) async throws -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss
    @State private var nextText: String
    @State private var blockerText: String
    @State private var errorText = ""
    @State private var saving = false

    init(line: PortfolioLine, onSave: @escaping (String, String) async throws -> Void) {
        self.line = line
        self.onSave = onSave
        _nextText = State(initialValue: line.next)
        _blockerText = State(initialValue: line.blocker)
    }

    var body: some View {
        DSSheetScaffold(
            title: line.name,
            cancelTitle: settings.t("common.cancel"),
            cancelIdentifier: "ledger.edit.cancel",
            doneTitle: settings.t("common.save"),
            doneIdentifier: "ledger.edit.save",
            onDone: { save() }
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.lg) {
                    VStack(alignment: .leading, spacing: DSSpacing.xs) {
                        Text(settings.t("workLedger.next"))
                            .font(piFont(12, weight: .semibold, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                        DSInputField(
                            text: $nextText,
                            placeholder: settings.t("workLedger.next.placeholder"),
                            error: errorText.isEmpty ? nil : errorText,
                            errorIdentifier: "ledger.edit.error",
                            identifier: "ledger.edit.next"
                        )
                    }
                    VStack(alignment: .leading, spacing: DSSpacing.xs) {
                        Text(settings.t("workLedger.blocker"))
                            .font(piFont(12, weight: .semibold, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                        DSInputField(
                            text: $blockerText,
                            placeholder: settings.t("workLedger.blocker.placeholder"),
                            identifier: "ledger.edit.blocker"
                        )
                    }
                    if saving {
                        HStack(spacing: DSSpacing.sm) {
                            ProgressView().controlSize(.small)
                            Text(settings.t("common.loading"))
                                .font(piFont(12, scale: scale))
                                .foregroundStyle(Color.piTextSecondary)
                        }
                    }
                }
                .padding(DSSpacing.gutter)
            }
        }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        errorText = ""
        Task { @MainActor in
            do {
                try await onSave(nextText, blockerText)
                dismiss()
            } catch {
                let message = APIErrorMessage.describe(error, settings: settings)
                errorText = message.isEmpty ? settings.t("workLedger.save.failed") : message
                saving = false
            }
        }
    }
}

/// Text helpers for goal rows/sheets (CONTROL_PLANE_STEP2_SPEC §4.5): `current / target unit`
/// with the value's age, the threshold as a field label, and status/freshness vocabulary.
enum PortfolioGoalFormatting {
    /// Integral values print without a fraction; the server caps |x| at 1e15.
    static func number(_ value: Double) -> String {
        value == value.rounded() ? String(format: "%.0f", value) : String(format: "%.2f", value)
    }

    static func threshold(_ goal: PortfolioGoal) -> String {
        let unit = goal.unit.isEmpty ? "" : " " + goal.unit
        if goal.direction == "down" { return "≤ " + number(goal.target) + unit }
        if goal.direction == "range", let targetMax = goal.targetMax {
            return number(goal.target) + "–" + number(targetMax) + unit
        }
        return "≥ " + number(goal.target) + unit
    }

    static func valueLine(_ goal: PortfolioGoal, language: String) -> String {
        var text = (goal.current.map(number) ?? "—") + " / " + threshold(goal)
        if let checkedAt = goal.checkedAt, checkedAt > 0 {
            // A value set moments ago (or a few ms ahead of the device clock) would read
            // "0 sec. ago"; only an age of a minute or more carries information.
            if abs(AppFormatting.nowMilliseconds() - checkedAt) >= 60_000 {
                let age = AppFormatting.sessionTime(String(checkedAt), language: language)
                if !age.isEmpty { text += " · " + age }
            }
        }
        return text
    }

    static func statusKey(_ trackStatus: String) -> String {
        switch trackStatus {
        case "met": return "portfolio.goal.status.met"
        case "unmet": return "portfolio.goal.status.unmet"
        default: return "portfolio.goal.status.unknown"
        }
    }

    static func statusColor(_ trackStatus: String) -> Color {
        switch trackStatus {
        case "met": return .piSuccess
        case "unmet": return .piWarning
        default: return .piTextSecondary
        }
    }

    /// Only the states worth a caption; `fresh`/`none` speak for themselves.
    static func freshnessKey(_ freshness: String) -> String? {
        switch freshness {
        case "stale": return "portfolio.goal.freshness.stale"
        case "error": return "portfolio.goal.freshness.error"
        default: return nil
        }
    }
}

/// One goal row shared by the iOS detail list and the macOS inline detail: label,
/// `current / target unit` (+ value age), note, status badge. A non-nil `onUpdate`
/// (manual goal on a writable device) makes the row a button that opens the sheet.
struct PortfolioGoalRow: View {
    let goal: PortfolioGoal
    var onUpdate: (() -> Void)? = nil
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        let row = DSListRow(
            title: goal.label,
            subtitle: PortfolioGoalFormatting.valueLine(goal, language: settings.effectiveLanguage),
            detail: goal.detail,
            detailIdentifier: "portfolioLine.goal.\(goal.id).detail",
            showsChevron: onUpdate != nil
        ) {
            VStack(alignment: .trailing, spacing: DSSpacing.xxs) {
                StatusBadge(
                    text: settings.t(PortfolioGoalFormatting.statusKey(goal.trackStatus)),
                    color: PortfolioGoalFormatting.statusColor(goal.trackStatus)
                )
                .accessibilityIdentifier("portfolioLine.goal.\(goal.id).status")
                if goal.trackStatus != "unknown",
                   let freshnessKey = PortfolioGoalFormatting.freshnessKey(goal.freshness) {
                    Text(settings.t(freshnessKey))
                        .font(piFont(10, weight: .semibold, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                }
            }
        }
        if let onUpdate {
            Button(action: onUpdate) { row }
                .buttonStyle(.plain)
                .accessibilityHint(settings.t("portfolio.goal.update"))
        } else {
            row
        }
    }
}

/// A line whose goal declarations failed validation: the server emptied `goals` and
/// named the failing constraint; the rest of the line is unaffected.
struct PortfolioGoalErrorRow: View {
    let code: String
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        HStack(alignment: .top, spacing: DSSpacing.xs) {
            DSIconView(icon: .warning, size: .small)
                .foregroundStyle(Color.piWarning)
                .padding(.top, DSSpacing.xxs)
            Text(String(format: settings.t("portfolio.goals.error"), code))
                .font(piFont(13, scale: scale))
                .foregroundStyle(Color.piWarning)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, DSSpacing.xs)
        .frame(minHeight: DSHitTarget.minimum, alignment: .leading)
    }
}

/// Step 2 WP1a: enter the current value of a `manual` goal (number + optional note).
/// Validates locally before sending; server errors map through `APIErrorMessage`.
private struct GoalCurrentSheet: View {
    let goal: PortfolioGoal
    let onSave: (Double, String?) async throws -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss
    @State private var currentText: String
    @State private var detailText: String
    @State private var errorText = ""
    @State private var saving = false

    static let detailMaxChars = 120
    static let numberLimit = 1e15

    init(goal: PortfolioGoal, onSave: @escaping (Double, String?) async throws -> Void) {
        self.goal = goal
        self.onSave = onSave
        _currentText = State(initialValue: goal.current.map(PortfolioGoalFormatting.number) ?? "")
        _detailText = State(initialValue: goal.detail ?? "")
    }

    var body: some View {
        DSSheetScaffold(
            title: goal.label,
            cancelTitle: settings.t("common.cancel"),
            cancelIdentifier: "goal.edit.cancel",
            doneTitle: settings.t("common.save"),
            doneIdentifier: "goal.edit.save",
            onDone: { save() }
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.lg) {
                    VStack(alignment: .leading, spacing: DSSpacing.xs) {
                        Text(settings.t("portfolio.goal.target") + " " + PortfolioGoalFormatting.threshold(goal))
                            .font(piFont(12, weight: .semibold, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                        DSInputField(
                            text: $currentText,
                            placeholder: settings.t("portfolio.goal.current.placeholder"),
                            error: errorText.isEmpty ? nil : errorText,
                            errorIdentifier: "goal.edit.error",
                            identifier: "goal.edit.current"
                        )
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                    }
                    VStack(alignment: .leading, spacing: DSSpacing.xs) {
                        Text(settings.t("portfolio.goal.detail"))
                            .font(piFont(12, weight: .semibold, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                        DSInputField(
                            text: $detailText,
                            placeholder: settings.t("portfolio.goal.detail.placeholder"),
                            identifier: "goal.edit.detail"
                        )
                    }
                    if saving {
                        HStack(spacing: DSSpacing.sm) {
                            ProgressView().controlSize(.small)
                            Text(settings.t("common.loading"))
                                .font(piFont(12, scale: scale))
                                .foregroundStyle(Color.piTextSecondary)
                        }
                    }
                }
                .padding(DSSpacing.gutter)
            }
        }
    }

    private func save() {
        guard !saving else { return }
        // Decimal-pad locales (fr, de, …) type `,` as the decimal separator.
        let raw = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        // Counted in grapheme clusters here; the server counts code points and caps at
        // the same 120, so a long combining sequence only ever fails there with a 400.
        let detail = detailText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(raw), value.isFinite, abs(value) <= Self.numberLimit else {
            errorText = settings.t("portfolio.goal.invalidNumber")
            return
        }
        guard detail.count <= Self.detailMaxChars else {
            errorText = settings.t("portfolio.goal.detailTooLong")
            return
        }
        saving = true
        errorText = ""
        Task { @MainActor in
            do {
                try await onSave(value, detail.isEmpty ? nil : detail)
                dismiss()
            } catch {
                let message = APIErrorMessage.describe(error, settings: settings)
                errorText = message.isEmpty ? settings.t("workLedger.save.failed") : message
                saving = false
            }
        }
    }
}

#if os(macOS)
/// macOS sheet opened from the workbench business-lines entry (or an exception card):
/// lists all lines, then shows one line's facts/projects inline; choosing a project
/// selects it in the sidebar. The single sheet keeps the Done button stable.
struct PortfolioListSheet: View {
    let lines: [PortfolioLine]
    let attention: [SessionSummary]
    let brief: SupervisorBrief?
    let onOpenProject: (Project) -> Void
    let onOpenBrief: () -> Void
    let onSave: ((String, String, String) async throws -> Void)?
    /// Step 2 WP1a: `(lineId, goalId, current, detail)`; nil on read-only devices.
    let onSaveGoal: ((String, String, Double, String?) async throws -> Void)?
    let loadError: Error?
    let onRetry: (() -> Void)?
    @State private var selectedId: String?
    @State private var filter: WorkLedgerFilter
    @State private var editTarget: PortfolioLine?
    @State private var goalTarget: PortfolioGoal?

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss

    init(
        lines: [PortfolioLine],
        attention: [SessionSummary],
        initialLineId: String? = nil,
        initialFilter: WorkLedgerFilter = .needsAction,
        brief: SupervisorBrief? = nil,
        onOpenProject: @escaping (Project) -> Void,
        onOpenBrief: @escaping () -> Void = {},
        onSave: ((String, String, String) async throws -> Void)? = nil,
        onSaveGoal: ((String, String, Double, String?) async throws -> Void)? = nil,
        loadError: Error? = nil,
        onRetry: (() -> Void)? = nil
    ) {
        self.lines = lines
        self.attention = attention
        self.brief = brief
        self.onOpenProject = onOpenProject
        self.onOpenBrief = onOpenBrief
        self.onSave = onSave
        self.onSaveGoal = onSaveGoal
        self.loadError = loadError
        self.onRetry = onRetry
        _selectedId = State(initialValue: initialLineId)
        _filter = State(initialValue: initialFilter)
    }

    private var selectedLine: PortfolioLine? {
        guard let selectedId else { return nil }
        return lines.first(where: { $0.id == selectedId })
    }

    private func briefProject(for line: PortfolioLine) -> SupervisorProjectReport? {
        brief?.report?.projects.first { $0.lineId == line.id }
    }

    private var filteredLines: [PortfolioLine] {
        lines.filter { $0.matchesLedgerFilter(filter) }.enumerated().sorted { lhs, rhs in
            let lp = priority(lhs.element)
            let rp = priority(rhs.element)
            return lp == rp ? lhs.offset < rhs.offset : lp < rp
        }.map(\.element)
    }

    private func priority(_ line: PortfolioLine) -> Int {
        let reasons = Set(line.ledgerAttentionReasons)
        if line.derived?.status == "waiting" || reasons.contains("waiting") { return 0 }
        if reasons.contains("blocker") { return 1 }
        if reasons.contains("no_next") { return 2 }
        if reasons.contains("stale_review") { return 3 }
        return 4
    }

    var body: some View {
        let selected = selectedLine
        DSSheetScaffold(
            title: selected?.name ?? settings.t("home.portfolio"),
            doneTitle: settings.t("common.done"),
            doneIdentifier: "portfolio.done",
            trailing: selected == nil ? nil : AnyView(backToListButton)
        ) {
            content(selected: selected)
        }
        .sheet(item: $editTarget) { line in
            WorkLedgerEditSheet(line: line) { next, blocker in
                if let onSave { try await onSave(line.id, next, blocker) }
            }
            .environmentObject(settings)
            .sheetSizing(minWidth: 420, minHeight: 280)
        }
        .sheet(item: $goalTarget) { goal in
            GoalCurrentSheet(goal: goal) { current, detail in
                if let onSaveGoal, let lineId = selectedId {
                    try await onSaveGoal(lineId, goal.id, current, detail)
                }
            }
            .environmentObject(settings)
            .sheetSizing(minWidth: 420, minHeight: 260)
        }
    }

    private var backToListButton: some View {
        Button(settings.t("common.back")) {
            selectedId = nil
        }
        .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .compact))
        .accessibilityIdentifier("portfolioList.back")
    }

    @ViewBuilder
    private func content(selected: PortfolioLine?) -> some View {
        if let line = selected {
            lineDetail(line)
        } else if lines.isEmpty {
            EmptyStateView(
                icon: .flowchart,
                title: settings.t("portfolio.empty.title"),
                message: settings.t("portfolio.empty.message")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.piBackground)
        } else {
            VStack(spacing: .zero) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: DSSpacing.lg) {
                        ForEach(WorkLedgerFilter.allCases) { item in
                            Button {
                                filter = item
                            } label: {
                                Text(settings.t(item.titleKey))
                                    .font(piFont(13, weight: item == filter ? .semibold : .medium, scale: scale))
                                    .foregroundStyle(item == filter ? Color.piAccent : Color.piTextSecondary)
                                    .frame(minWidth: DSHitTarget.minimum, minHeight: DSHitTarget.minimum)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(item == filter ? [.isSelected] : [])
                            .accessibilityIdentifier("workLedger.filter.\(item.rawValue)")
                        }
                    }
                    .padding(.horizontal, DSSpacing.gutter)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: DSSpacing.md) {
                        if let loadError {
                            DSBanner(
                                icon: .warning,
                                text: APIErrorMessage.describe(loadError, settings: settings),
                                color: .piWarning,
                                retryTitle: settings.t("common.retry"),
                                retryIdentifier: "portfolio.retry",
                                onRetry: onRetry,
                                identifier: "portfolio.error"
                            )
                        }
                        if brief?.state != "disabled" {
                            Button {
                                onOpenBrief()
                            } label: {
                                BriefOverviewCard(
                                    brief: brief,
                                    title: settings.t("supervisor.overallGoal"),
                                    unread: brief?.state == "ready" && brief?.read == false
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("workLedger.briefEntry")
                        }
                        if filteredLines.isEmpty {
                            Text(settings.t(filter == .needsAction
                                            ? "workLedger.emptyFilter" : "workLedger.emptyFilterMatch"))
                                .font(piFont(15, scale: scale))
                                .foregroundStyle(Color.piTextSecondary)
                                .accessibilityIdentifier("workLedger.empty")
                        } else {
                            ForEach(filteredLines) { line in
                                Button {
                                    selectedId = line.id
                                } label: {
                                    PortfolioListLineRow(
                                        line: line,
                                        brief: briefProject(for: line)
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint(settings.t("home.workbench.open"))
                                .accessibilityLabel(Text(macRowLabel(line)))
                                .accessibilityIdentifier("portfolioList.line.\(line.id)")
                                .contextMenu {
                                    if onSave != nil {
                                        Button(settings.t("workLedger.edit")) { editTarget = line }
                                    }
                                }
                            }
                        }
                    }
                    .padding(DSSpacing.gutter)
                }
            }
            .background(Color.piBackground)
        }
    }

    private func reviewedText(_ reviewedAt: Int?) -> String {
        guard let reviewedAt, reviewedAt > 0 else { return settings.t("workLedger.neverReviewed") }
        let raw = AppFormatting.sessionTime(String(reviewedAt), language: settings.effectiveLanguage)
        return String(format: settings.t("workLedger.reviewed"), raw)
    }

    private func macRowLabel(_ line: PortfolioLine) -> String {
        let bp = briefProject(for: line)
        var parts = [line.name]
        let rawStatus = (bp?.status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                         ? bp?.status : line.derived?.status) ?? ""
        if !rawStatus.isEmpty {
            parts.append(SupervisorBriefFormatting.statusLabel(rawStatus, settings: settings))
        }
        let progress = bp?.progress.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !progress.isEmpty { parts.append(progress) }
        let next = line.next.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveNext = next.isEmpty ? (bp.map(SupervisorBriefFormatting.nextAction) ?? "") : next
        parts.append(effectiveNext.isEmpty ? settings.t("workLedger.noNext") : effectiveNext)
        let blocker = line.blocker.trimmingCharacters(in: .whitespacesAndNewlines)
        let risk = blocker.isEmpty ? (bp?.risks.first ?? "") : blocker
        if !risk.isEmpty {
            parts.append(settings.t("portfolio.blocker") + ": " + risk)
        }
        parts.append(reviewedText(line.reviewedAt))
        return parts.joined(separator: ", ")
    }

    private func lineDetail(_ line: PortfolioLine) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DSSpacing.lg) {
                DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
                    VStack(alignment: .leading, spacing: DSSpacing.sm) {
                        if let bp = briefProject(for: line) {
                            let raw = bp.status.trimmingCharacters(in: .whitespacesAndNewlines)
                            HStack(spacing: DSSpacing.sm) {
                                Text(settings.t("portfolio.briefSection"))
                                    .font(piFont(11, weight: .semibold, scale: scale))
                                    .foregroundStyle(Color.piTextSecondary)
                                if !raw.isEmpty {
                                    StatusBadge(
                                        text: SupervisorBriefFormatting.statusLabel(raw, settings: settings),
                                        color: SupervisorBriefFormatting.statusColor(raw)
                                    )
                                }
                                Spacer(minLength: 0)
                            }
                            if !bp.progress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(bp.progress)
                                    .font(piFont(13, weight: .medium, scale: scale))
                                    .foregroundStyle(Color.piTextPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("portfolio.briefProgress")
                            }
                            if let risk = bp.risks.first {
                                HStack(alignment: .firstTextBaseline, spacing: DSSpacing.xs) {
                                    DSIconView(icon: .warning, size: .tiny)
                                        .foregroundStyle(Color.piWarning)
                                    Text(risk)
                                        .font(piFont(13, scale: scale))
                                        .foregroundStyle(Color.piWarning)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .accessibilityIdentifier("portfolio.briefRisk")
                            }
                            let next = SupervisorBriefFormatting.nextAction(for: bp)
                            if !next.isEmpty {
                                HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                                    Text(settings.t("portfolio.next"))
                                        .font(piFont(10, weight: .semibold, scale: scale))
                                        .tracking(0.4)
                                        .foregroundStyle(Color.piTextSecondary)
                                        .fixedSize()
                                    Text(next)
                                        .font(piFont(13, weight: .medium, scale: scale))
                                        .foregroundStyle(Color.piTextPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                }
                                .accessibilityIdentifier("portfolio.briefNext")
                            }
                        }
                        if line.next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(settings.t("workLedger.noNext"))
                                .font(piFont(13, scale: scale))
                                .foregroundStyle(Color.piTextSecondary)
                        }
                        PortfolioLineFacts(line: line)
                        Text(reviewedText(line.reviewedAt))
                            .font(piFont(11, design: .monospaced, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                        PortfolioLineFooter(
                            line: line,
                            awaiting: line.attentionCount(in: attention)
                        )
                        if onSave != nil {
                            Button(settings.t("workLedger.edit")) {
                                editTarget = line
                            }
                            .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .compact))
                            .accessibilityIdentifier("ledger.edit")
                        }
                    }
                }
                // Step 2 WP1a: same rows as the iOS detail page, inline (no list chrome).
                if !line.goals.isEmpty || line.goalsError != nil {
                    DSSectionHeader(
                        title: "\(settings.t("portfolio.goals")) · \(line.goals.count)")
                        .accessibilityIdentifier("portfolioLine.goals")
                    VStack(spacing: .zero) {
                        if let goalsError = line.goalsError {
                            PortfolioGoalErrorRow(code: goalsError)
                                .padding(.horizontal, DSSpacing.gutter)
                                .accessibilityIdentifier("portfolioLine.goals.error")
                        }
                        ForEach(line.goals) { goal in
                            PortfolioGoalRow(
                                goal: goal,
                                onUpdate: onSaveGoal != nil && goal.method.isManual
                                    ? { goalTarget = goal } : nil
                            )
                            .padding(.horizontal, DSSpacing.gutter)
                            .accessibilityIdentifier("portfolioLine.goal.\(goal.id)")
                        }
                    }
                    .padding(.vertical, DSSpacing.xs)
                    .dsSurface(Color.piSurface, cornerRadius: DSRadius.card)
                }
                DSSectionHeader(
                    title: "\(settings.t("portfolio.projects")) · \(line.projects.count)")
                if line.projects.isEmpty {
                    Text(settings.t("portfolio.projects.empty"))
                        .font(piFont(13, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .accessibilityIdentifier("portfolio.projects.empty")
                } else {
                    VStack(spacing: .zero) {
                        ForEach(line.projects, id: \.path) { project in
                            Button {
                                dismiss()
                                onOpenProject(project)
                            } label: {
                                DSListRow(
                                    title: project.name.isEmpty ? project.path : project.name,
                                    subtitle: project.shortPath,
                                    showsChevron: true,
                                    trailing: {
                                        if project.running {
                                            LiveBadge(text: settings.t("project.session.running"),
                                                      color: .piAccent, animated: true)
                                                .accessibilityIdentifier("portfolio.project.\(project.name).running")
                                        } else if project.live {
                                            LiveBadge(text: settings.t("project.session.live"))
                                        }
                                    }
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("portfolio.project.\(project.name)")
                        }
                    }
                    .padding(.horizontal, DSSpacing.gutter)
                    .padding(.vertical, DSSpacing.xs)
                    .dsSurface(Color.piSurface, cornerRadius: DSRadius.card)
                }
            }
            .padding(DSSpacing.gutter)
        }
        .background(Color.piBackground)
    }
}
#endif
