import SwiftUI
import PiKit

@MainActor
final class WorkbenchViewModel: ObservableObject {
    let api: APIClient

    @Published private(set) var attention: [SessionSummary] = []
    @Published private(set) var focus: SessionSummary?
    @Published private(set) var recent: [SessionSummary] = []
    @Published private(set) var portfolio: [PortfolioLine] = []
    @Published private(set) var portfolioMeta: PortfolioMeta?
    @Published private(set) var supervisorBrief: SupervisorBrief?
    @Published private(set) var portfolioError: Error?
    @Published private(set) var supervisorBriefError: Error?
    @Published private(set) var hasLoadedPortfolio = false
    @Published private(set) var hasLoadedSupervisorBrief = false
    @Published private(set) var autoloop: AutoloopOverview?
    @Published private(set) var autoloopUnavailable = false
    @Published private(set) var autoloopError: Error?
    @Published private(set) var isLoading = false
    @Published private(set) var error: Error?
    @Published private(set) var hasLoaded = false
    @Published private(set) var pinnedFocusId = ""

    static let focusDefaultsKey = "pi.workbench.focusSessionId"
    private var loadGeneration = 0
    private var ledgerGeneration = 0
    private var briefGeneration = 0
    private var autoloopGeneration = 0
    private var consecutiveFailures = 0

    init(api: APIClient) {
        self.api = api
        #if DEBUG
        if ProcessInfo.processInfo.environment["PI_E2E_RESET_WORKBENCH_FOCUS"] == "1" {
            UserDefaults.standard.removeObject(forKey: Self.focusDefaultsKey)
        }
        #endif
        self.pinnedFocusId = UserDefaults.standard.string(forKey: Self.focusDefaultsKey) ?? ""
    }

    /// Pin a session as the workbench focus; an empty/nil id restores auto focus.
    func setPinnedFocus(_ id: String?) async {
        let clean = (id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.focusDefaultsKey)
        } else {
            UserDefaults.standard.set(clean, forKey: Self.focusDefaultsKey)
        }
        pinnedFocusId = clean
        await load()
    }

    func loadIfNeeded() async {
        guard !hasLoaded else { return }
        await load()
    }

    func load(silent: Bool = false) async {
        loadGeneration += 1
        let generation = loadGeneration
        if !silent { isLoading = true }
        defer {
            if generation == loadGeneration {
                isLoading = false
            }
        }
        let storedFocus = UserDefaults.standard.string(forKey: Self.focusDefaultsKey) ?? ""
        if storedFocus != pinnedFocusId {
            pinnedFocusId = storedFocus
        }
        let requestedPin = pinnedFocusId
        do {
            let focusQuery = requestedPin.isEmpty ? nil : requestedPin
            let workbench = try await api.workbench(focus: focusQuery)
            guard generation == loadGeneration else { return }
            if !requestedPin.isEmpty {
                let stillVisible = workbench.focus?.id == requestedPin
                    || workbench.attention.contains(where: { $0.id == requestedPin })
                    || workbench.recent.contains(where: { $0.id == requestedPin })
                if !stillVisible {
                    // The pinned session was deleted/left the configured roots and
                    // the server fell back to auto focus; drop the stale client pin
                    // only if another view/window has not replaced it while in flight.
                    let currentStored = UserDefaults.standard.string(forKey: Self.focusDefaultsKey) ?? ""
                    if currentStored == requestedPin {
                        UserDefaults.standard.removeObject(forKey: Self.focusDefaultsKey)
                        if pinnedFocusId == requestedPin {
                            pinnedFocusId = ""
                        }
                    } else {
                        pinnedFocusId = currentStored
                    }
                }
            }
            attention = workbench.attention
            focus = workbench.focus
            recent = workbench.recent
            error = nil
            hasLoaded = true
            consecutiveFailures = 0
            // Autoloop cards are fire-and-forget: a slow hub snapshot must never hold
            // up the ledger/brief refresh or lengthen the 2s workbench polling loop.
            Task { await refreshAutoloop() }
            async let ledger: Void = refreshLedger()
            async let brief: Void = refreshSupervisorBrief()
            _ = await (ledger, brief)
        } catch {
            guard generation == loadGeneration else { return }
            if APIErrorMessage.isCancellation(error) { return }
            consecutiveFailures += 1
            if !silent || !hasLoaded || consecutiveFailures >= 2 {
                self.error = error
            }
        }
    }

    /// Ledger and supervisor brief are independent add-ons: each keeps its own error
    /// and last value, so a slow/failed brief never blocks ledger loads or edits.
    func refreshLedger() async {
        ledgerGeneration += 1
        let generation = ledgerGeneration
        do {
            let response = try await api.portfolio()
            guard generation == ledgerGeneration else { return }
            portfolio = response.lines
            portfolioMeta = response.meta
            portfolioError = nil
        } catch {
            guard generation == ledgerGeneration else { return }
            if APIErrorMessage.isCancellation(error), Task.isCancelled {
                // Our task was cancelled after it had superseded an in-flight good
                // response. That must not read as "loaded and empty", so refetch in a
                // task of our own: anything structured here is cancelled with this one.
                if !hasLoadedPortfolio {
                    Task { await refreshLedger() }
                }
                return
            }
            portfolioError = error
        }
        if generation == ledgerGeneration {
            hasLoadedPortfolio = true
        }
    }

    func refreshSupervisorBrief() async {
        briefGeneration += 1
        let generation = briefGeneration
        do {
            let brief = try await api.supervisorBrief()
            guard generation == briefGeneration else { return }
            supervisorBrief = brief
            supervisorBriefError = nil
        } catch {
            guard generation == briefGeneration else { return }
            if APIErrorMessage.isCancellation(error), Task.isCancelled {
                // Same rule as refreshLedger(): a cancelled fetch is not a loaded one.
                if !hasLoadedSupervisorBrief {
                    Task { await refreshSupervisorBrief() }
                }
                return
            }
            supervisorBriefError = error
        }
        if generation == briefGeneration {
            hasLoadedSupervisorBrief = true
        }
    }

    /// Autoloop cards are an independent add-on: 404 (old server) hides the section,
    /// any other failure keeps the last snapshot and never blocks the workbench.
    func refreshAutoloop() async {
        autoloopGeneration += 1
        let generation = autoloopGeneration
        do {
            let overview = try await api.autoloopOverview()
            guard generation == autoloopGeneration else { return }
            autoloop = overview
            autoloopUnavailable = false
            autoloopError = nil
        } catch {
            guard generation == autoloopGeneration else { return }
            if APIErrorMessage.isCancellation(error) { return }
            if let apiError = error as? APIError, apiError.statusCode == 404 {
                autoloopUnavailable = true
                autoloop = nil
                autoloopError = nil
                return
            }
            autoloopError = error
        }
    }

    func refreshPortfolio() async {
        async let ledger: Void = refreshLedger()
        async let brief: Void = refreshSupervisorBrief()
        _ = await (ledger, brief)
    }

    func updatePortfolioLine(id: String, next: String, blocker: String) async throws -> PortfolioLine {
        let result = try await api.updatePortfolioLine(lineId: id, next: next, blocker: blocker)
        guard result.ok, let line = result.line else {
            throw APIError(kind: .invalidResponse, message: "update failed")
        }
        if let index = portfolio.firstIndex(where: { $0.id == id }) {
            portfolio[index] = line
        }
        await refreshLedger()
        return line
    }

    /// Store a manual goal value (Step 2 WP1a), then reload the ledger so the line's
    /// attention reasons reflect the new `trackStatus`.
    func updateGoalCurrent(lineId: String, goalId: String, current: Double,
                           detail: String?) async throws -> PortfolioGoal {
        let result = try await api.updateGoalCurrent(lineId: lineId, goalId: goalId,
                                                     current: current, detail: detail)
        guard result.ok, let goal = result.goal else {
            throw APIError(kind: .invalidResponse, message: "update failed")
        }
        await refreshLedger()
        return goal
    }

    func markSupervisorRead() async {
        if let result = try? await api.markSupervisorRead(), result.ok {
            if var brief = supervisorBrief {
                brief.read = true
                supervisorBrief = brief
            }
            await refreshLedger()
        }
    }

    func runSupervisor() async throws -> SupervisorRunResponse {
        try await api.runSupervisor()
    }
}

/// Home workbench content: needs-you items, current focus, recent sessions and the
/// secondary projects entry. Kept on `List` so pull-to-refresh and row separators stay
/// native; cards live inside list rows.
struct WorkbenchHomeView: View {
    @ObservedObject var vm: WorkbenchViewModel
    let onOpenSession: (SessionSummary) -> Void
    let onOpenProjects: () -> Void
    var onOpenPortfolioList: (WorkLedgerFilter) -> Void = { _ in }
    var onOpenSupervisorBrief: () -> Void = {}
    /// Opens one business line (autoloop card / recent row → line detail).
    var onOpenPortfolioLine: (String, String) -> Void = { _, _ in }
    var showsProjectsEntry: Bool = true
    var canWrite: Bool = true

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.piReduceMotion) private var reduceMotion
    @State private var expandedAttention = false
    @State private var showFocusPicker = false
    @State private var renameTarget: SessionSummary?

    private let cardInsets = EdgeInsets(
        top: DSSpacing.sm,
        leading: DSSpacing.gutter,
        bottom: DSSpacing.sm,
        trailing: DSSpacing.gutter
    )
    private let recentInsets = EdgeInsets(
        top: DSSpacing.lg,
        leading: DSSpacing.gutter,
        bottom: DSSpacing.lg,
        trailing: DSSpacing.gutter
    )

    private var portfolioExceptions: [PortfolioLine] {
        vm.portfolio.filter { $0.needsAttention(in: vm.attention) }
    }

    private var portfolioEntrySummary: String {
        let total = vm.portfolio.count
        let exceptions = portfolioExceptions.count
        var text: String
        if exceptions > 0 {
            text = String(format: settings.t("home.portfolio.entrySummaryAttention"),
                          total, exceptions)
        } else {
            text = String(format: settings.t("home.portfolio.entrySummary"), total)
        }
        return text
    }

    /// Unread supervisor brief is an actionable item for "Needs you"; readonly devices
    /// cannot POST /supervisor/read, so don't pin an unclearable card there. When the
    /// brief body has not loaded yet, fall back to the portfolio meta flag.
    private var briefUnread: Bool {
        guard canWrite else { return false }
        if let brief = vm.supervisorBrief {
            return brief.state == "ready" && !brief.read
        }
        return vm.portfolioMeta?.counts.unreadBrief ?? false
    }

    var body: some View {
        content
            .sheet(isPresented: $showFocusPicker) {
                FocusPickerSheet(vm: vm) { id in
                    showFocusPicker = false
                    Task { await vm.setPinnedFocus(id) }
                }
                .environmentObject(settings)
                .sheetSizing(minWidth: 320, minHeight: 360)
            }
            .sheet(item: $renameTarget) { session in
                SessionRenameSheet(initialTitle: session.title) { title in
                    await rename(session, title: title)
                }
                .environmentObject(settings)
                .sheetSizing(minWidth: 420, minHeight: 220)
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
            let unpin = vm.pinnedFocusId == session.id
            Task { await vm.setPinnedFocus(unpin ? nil : session.id) }
        } label: {
            Text(settings.t(vm.pinnedFocusId == session.id ? "session.unpin" : "session.pin"))
        }
        .tint(.piAccent)
    }

    private func rename(_ session: SessionSummary, title raw: String) async -> String? {
        do {
            _ = try await vm.api.setSessionTitle(sessionId: session.id, title: raw)
            await vm.load()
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

    private var content: some View {
        Group {
            if !vm.hasLoaded && vm.error == nil {
                LoadingStateView(text: settings.t("home.workbench.loading"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.piBackground.ignoresSafeArea())
            } else if let error = vm.error, !vm.hasLoaded {
                ErrorStateView(
                    message: APIErrorMessage.describe(error, settings: settings),
                    retryTitle: settings.t("common.retry")
                ) {
                    Task { await vm.load() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.piBackground.ignoresSafeArea())
            } else {
                workbenchList
            }
        }
    }

    /// Attention rows shown as cards. A pinned waiting session is promoted to the
    /// focus hero, so it is omitted here to avoid rendering the same session twice.
    private var visibleAttention: [SessionSummary] {
        guard let focusId = vm.focus?.id else { return vm.attention }
        return vm.attention.filter { $0.id != focusId }
    }

    private var attentionSectionCount: Int {
        visibleAttention.count + (briefUnread ? 1 : 0)
    }

    private func sectionHeader(_ key: String, count: Int) -> some View {
        WorkbenchSectionHeader(
            title: settings.t(key),
            count: count,
            countAccessibilityLabel: String(format: settings.t("home.workbench.count"), count)
        )
    }

    private var focusSectionHeader: some View {
        HStack(spacing: DSSpacing.sm) {
            DSSectionHeader(title: settings.t("home.workbench.focus"))
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .trailing) {
            Button {
                showFocusPicker = true
            } label: {
                HStack(spacing: DSSpacing.xxs) {
                    Text(settings.t("home.workbench.switchFocus"))
                        .font(piFont(12, weight: .semibold, scale: scale))
                    DSIconView(icon: .chevronDown, size: .micro, weight: .semibold)
                }
                .foregroundStyle(Color.piAccent)
                .frame(minWidth: DSHitTarget.minimum, minHeight: DSHitTarget.minimum)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(settings.t("home.workbench.switchFocus"))
            .accessibilityIdentifier("home.focus.switch")
        }
    }

    private var workbenchList: some View {
        List {
            if let error = vm.error, vm.hasLoaded {
                DSBanner(
                    icon: .warning,
                    text: String(format: settings.t("home.workbench.stale"),
                                 APIErrorMessage.describe(error, settings: settings)),
                    color: .piWarning,
                    identifier: "home.workbench.error"
                )
                .listRowBackground(Color.piBackground)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: DSSpacing.xs, leading: DSSpacing.gutter,
                                          bottom: DSSpacing.xs, trailing: DSSpacing.gutter))
            }

            if attentionSectionCount > 0 {
                Section {
                    if briefUnread {
                        Button(action: onOpenSupervisorBrief) {
                            BriefOverviewCard(
                                brief: vm.supervisorBrief,
                                title: settings.t("home.brief.attention.title"),
                                unread: true
                            )
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparator(.hidden)
                        .listRowInsets(cardInsets)
                        .accessibilityHint(settings.t("home.workbench.open"))
                        .accessibilityIdentifier("home.attention.brief")
                    }
                    let shownAttention = expandedAttention
                        ? visibleAttention
                        : Array(visibleAttention.prefix(3))
                    ForEach(Array(shownAttention.enumerated()), id: \.element.id) { item in
                        Button {
                            onOpenSession(item.element)
                        } label: {
                            WorkbenchAttentionCard(session: item.element)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparator(.hidden)
                        .listRowInsets(cardInsets)
                        .accessibilityHint(settings.t("home.workbench.open"))
                        .accessibilityIdentifier("home.attention.\(item.element.id)")
                        #if os(iOS)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            rowActionButtons(item.element)
                        }
                        #else
                        .contextMenu { rowActionButtons(item.element) }
                        #endif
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
                                Spacer(minLength: 0)
                                DSIconView(icon: expandedAttention ? .chevronUp : .chevronDown,
                                           size: .tiny)
                                    .foregroundStyle(Color.piAccent)
                            }
                            .frame(minHeight: DSHitTarget.minimum)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparator(.hidden)
                        .listRowInsets(cardInsets)
                        .accessibilityIdentifier("home.attention.more")
                    }
                } header: {
                    sectionHeader("home.workbench.attention", count: attentionSectionCount)
                }
            }

            if let focus = vm.focus {
                Section {
                    Button {
                        onOpenSession(focus)
                    } label: {
                        WorkbenchFocusCard(session: focus, isPinned: vm.pinnedFocusId == focus.id)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.piBackground)
                    .listRowSeparator(.hidden)
                    .listRowInsets(cardInsets)
                    .accessibilityHint(settings.t("home.workbench.open"))
                    .accessibilityIdentifier("home.focus")
                    #if os(iOS)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        rowActionButtons(focus)
                    }
                    #else
                    .contextMenu { rowActionButtons(focus) }
                    #endif
                } header: {
                    focusSectionHeader
                }
            } else if !vm.attention.isEmpty || !vm.recent.isEmpty {
                Section {
                    Text(settings.t("home.workbench.focus.none"))
                        .font(piFont(15, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparator(.hidden)
                        .listRowInsets(cardInsets)
                        .accessibilityIdentifier("home.focus.none")
                } header: {
                    focusSectionHeader
                }
            }

            if !vm.recent.isEmpty {
                Section {
                    ForEach(Array(vm.recent.enumerated()), id: \.element.id) { item in
                        Button {
                            onOpenSession(item.element)
                        } label: {
                            WorkbenchRecentRow(session: item.element)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparator(item.element.id == vm.recent.last?.id ? .hidden : .visible,
                                          edges: .bottom)
                        .listRowSeparatorTint(Color.piSeparator)
                        .listRowInsets(recentInsets)
                        .accessibilityHint(settings.t("home.workbench.open"))
                        .accessibilityIdentifier("home.recent.\(item.element.id)")
                        #if os(iOS)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            rowActionButtons(item.element)
                        }
                        #else
                        .contextMenu { rowActionButtons(item.element) }
                        #endif
                    }
                } header: {
                    sectionHeader("home.workbench.recent", count: vm.recent.count)
                }
            }

            if AutoloopSection.isVisible(vm.autoloop) {
                // Brings its own Section: header, status meta, cards and recent
                // decisions are separate list rows.
                AutoloopSection(vm: vm, canWrite: canWrite,
                                onOpenPortfolioLine: onOpenPortfolioLine)
            }

            if attentionSectionCount == 0 && vm.focus == nil && vm.recent.isEmpty {
                Section {
                    EmptyStateView(
                        icon: .bubbleLeftRight,
                        title: settings.t("home.workbench.empty.title"),
                        message: settings.t("home.workbench.empty.message")
                    )
                    .listRowBackground(Color.piBackground)
                    .listRowSeparator(.hidden)
                    .listRowInsets(cardInsets)
                }
            }

            if showsProjectsEntry || !vm.portfolio.isEmpty {
                Section {
                    if showsProjectsEntry {
                        Button(action: onOpenProjects) {
                            WorkbenchDirectoryCard(
                                icon: .folder,
                                title: settings.t("home.allProjects"),
                                subtitle: settings.t("home.allProjects.subtitle")
                            )
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparator(.hidden)
                        .listRowInsets(cardInsets)
                        .accessibilityIdentifier("home.projects")
                    }
                    if !vm.portfolio.isEmpty {
                        Button {
                            onOpenPortfolioList(.needsAction)
                        } label: {
                            WorkbenchDirectoryCard(
                                icon: .flowchart,
                                title: settings.t("home.portfolio"),
                                subtitle: portfolioEntrySummary,
                                showsAttention: !portfolioExceptions.isEmpty
                            )
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparator(.hidden)
                        .listRowInsets(cardInsets)
                        .accessibilityIdentifier("home.portfolioEntry")
                    }
                }
            }
        }
        .listStyle(.plain)
        #if os(iOS)
        .listSectionSpacing(DSSpacing.xxl)
        #endif
        .scrollContentBackground(.hidden)
        .refreshable { await vm.load() }
        .frame(maxWidth: PiLayout.regularMaxContentWidth)
        .frame(maxWidth: .infinity)
        .background(Color.piBackground.ignoresSafeArea())
    }
}

enum SupervisorBriefFormatting {
    @MainActor static func statusLabel(_ raw: String, settings: AppSettings) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }
        let key = "supervisor.status.\(cleaned.lowercased())"
        let translated = settings.t(key)
        return translated == key ? cleaned : translated
    }

    static func statusColor(_ status: String) -> Color {
        switch status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "blocked", "failed", "paused", "waiting": return .piWarning
        case "live", "active", "completed", "done": return .piSuccess
        case "busy", "running": return .piAccent
        case "idle", "no_sessions", "unchanged": return .piTextSecondary
        default: return .piInfo
        }
    }

    static func nextAction(for project: SupervisorProjectReport) -> String {
        project.suggestions.first?.nextAction.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

/// Reusable brief overview card used both in Home Needs-you and the ledger page.
struct BriefOverviewCard: View {
    let brief: SupervisorBrief?
    let title: String
    let unread: Bool
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    private var goalText: String {
        if let goal = brief?.report?.overallGoal?.trimmingCharacters(in: .whitespacesAndNewlines),
           !goal.isEmpty {
            return goal
        }
        let summary = brief?.report?.summary.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if summary.isEmpty { return settings.t("home.brief.attention.fallback") }
        let collapsed = summary.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return collapsed.count > 220 ? String(collapsed.prefix(219)) + "…" : collapsed
    }

    private var metaText: String? {
        guard let report = brief?.report, !report.projects.isEmpty else { return nil }
        let blocked = report.projects.filter {
            $0.status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "blocked"
        }.count
        return String(format: settings.t("home.brief.attention.meta"), report.projects.count, blocked)
    }

    private var timeText: String? {
        guard let generated = brief?.generatedAt, generated > 0 else { return nil }
        return AppFormatting.sessionTime(String(generated), language: settings.effectiveLanguage)
    }

    private var accessibilityText: String {
        var parts = [title]
        if unread { parts.append(settings.t("workLedger.briefUnread")) }
        parts.append(goalText)
        if let metaText { parts.append(metaText) }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                HStack(spacing: DSSpacing.sm) {
                    DSIconView(icon: .sparkle, size: .small)
                        .foregroundStyle(Color.piAccent)
                    Text(settings.t("workLedger.briefEntry"))
                        .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                    if unread {
                        Text(settings.t("workLedger.briefUnread"))
                            .font(piFont(11, weight: .semibold, scale: scale))
                            .foregroundStyle(Color.piAccent)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if let timeText {
                        Text(timeText)
                            .font(piFont(11, design: .monospaced, scale: scale))
                            .monospacedDigit()
                            .foregroundStyle(Color.piTextSecondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    DSIconView(icon: .chevronRight, size: .tiny)
                        .foregroundStyle(Color.piTextSecondary)
                }
                Text(title)
                    .font(piFont(17, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text(goalText)
                    .font(piFont(13, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let metaText {
                    Text(metaText)
                        .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
    }
}

struct WorkbenchAttentionCard: View {
    let session: SessionSummary
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                HStack(spacing: DSSpacing.sm) {
                    LiveBadge(text: waitLabel, color: .piWarning)
                    Text(projectName)
                        .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    Text(timeText)
                        .font(piFont(11, design: .monospaced, scale: scale))
                        .monospacedDigit()
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                HStack(alignment: .firstTextBaseline, spacing: DSSpacing.md) {
                    Text(title)
                        .font(piFont(17, weight: .semibold, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    DSIconView(icon: .chevronRight, size: .tiny)
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
    }

    private var waitLabel: String {
        let key = "session.waiting.\(session.waiting)"
        let value = settings.t(key)
        return value == key ? session.waiting : value
    }

    private var projectName: String {
        WorkbenchFormatting.projectName(session)
    }

    private var title: String {
        WorkbenchFormatting.title(session, settings: settings)
    }

    private var timeText: String {
        AppFormatting.sessionTime(session.updatedAt, language: settings.effectiveLanguage)
    }

    private var accessibilityText: String {
        WorkbenchFormatting.accessibilityLabel(session, settings: settings, includeMessages: false)
    }
}

struct WorkbenchFocusCard: View {
    let session: SessionSummary
    var isPinned: Bool = false
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        DSCard(padding: DSSpacing.xl, cornerRadius: DSRadius.card) {
            VStack(alignment: .leading, spacing: DSSpacing.lg) {
                HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                    HStack(spacing: DSSpacing.xs) {
                        if isPinned {
                            DSIconView(icon: .pinFill, size: .micro)
                                .foregroundStyle(Color.piAccent)
                                .accessibilityHidden(true)
                        }
                        Text(WorkbenchFormatting.projectName(session))
                            .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                    Spacer(minLength: 0)
                    Text(timeText)
                        .font(piFont(11, design: .monospaced, scale: scale))
                        .monospacedDigit()
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                HStack(alignment: .firstTextBaseline, spacing: DSSpacing.md) {
                    Text(WorkbenchFormatting.title(session, settings: settings))
                        .font(piFont(22, weight: .bold, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .multilineTextAlignment(.leading)
                        .lineSpacing(DSSpacing.xxs)
                        .lineLimit(3)
                    Spacer(minLength: 0)
                    DSIconView(icon: .chevronRight, size: .tiny)
                        .foregroundStyle(Color.piTextSecondary)
                }
                if session.live || session.hasRunningBackgroundTasks || session.messageCount > 0 {
                    HStack(spacing: DSSpacing.md) {
                        if session.live || session.hasRunningBackgroundTasks {
                            WorkbenchStatusBadge(session: session)
                        }
                        if session.messageCount > 0 {
                            Text(String(format: settings.t("project.messages"), session.messageCount))
                                .font(piFont(11, design: .monospaced, scale: scale))
                                .monospacedDigit()
                                .foregroundStyle(Color.piTextSecondary)
                        }
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
    }

    private var timeText: String {
        AppFormatting.sessionTime(session.updatedAt, language: settings.effectiveLanguage)
    }

    private var accessibilityText: String {
        let base = WorkbenchFormatting.accessibilityLabel(
            session, settings: settings, includeMessages: true)
        guard isPinned else { return base }
        return base + ", " + settings.t("home.workbench.focus.pinned")
    }
}

/// Workbench section title with the quiet monospaced count (`需要你 2`, `最近 5`);
/// shared by the Home sections on iOS and macOS.
struct WorkbenchSectionHeader: View {
    let title: String
    let count: Int
    /// Spoken replacement for the bare count (localized by the caller).
    let countAccessibilityLabel: String
    @Environment(\.appScale) private var scale

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            DSSectionHeader(title: title)
            Text(verbatim: "\(count)")
                .font(piFont(10, weight: .medium, design: .monospaced, scale: scale))
                .monospacedDigit()
                .foregroundStyle(Color.piTextSecondary)
                .accessibilityLabel(countAccessibilityLabel)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WorkbenchRecentRow: View {
    let session: SessionSummary
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: DSSpacing.md) {
                Text(WorkbenchFormatting.title(session, settings: settings))
                    .font(piFont(17, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Text(timeText)
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .monospacedDigit()
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .fixedSize()
                DSIconView(icon: .chevronRight, size: .tiny)
                    .foregroundStyle(Color.piTextSecondary)
            }
            HStack(spacing: DSSpacing.sm) {
                if session.live || session.hasRunningBackgroundTasks {
                    WorkbenchStatusBadge(session: session)
                }
                Text(WorkbenchFormatting.projectName(session))
                    .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
            }
        }
        .frame(minHeight: DSHitTarget.minimum)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
    }

    private var timeText: String {
        AppFormatting.sessionTime(session.updatedAt, language: settings.effectiveLanguage)
    }

    private var accessibilityText: String {
        WorkbenchFormatting.accessibilityLabel(session, settings: settings, includeMessages: false)
    }
}

/// Full-width home directory/ledger entry. Uses the same `DSCard` surface weight as
/// the session cards above so the two exit points read as destinations rather than
/// faint footer links.
struct WorkbenchDirectoryCard: View {
    let icon: DSIcon
    let title: String
    var subtitle: String? = nil
    var showsAttention: Bool = false
    var isHighlighted: Bool = false
    @Environment(\.appScale) private var scale

    private var iconColor: Color {
        if isHighlighted { return .piAccent }
        return showsAttention ? .piWarning : .piTextSecondary
    }

    var body: some View {
        DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
            HStack(spacing: DSSpacing.lg) {
                DSIconView(icon: icon, size: .regular)
                    .foregroundStyle(iconColor)
                    .frame(width: 36, height: 36)
                    .dsSurface(Color.piElevated, cornerRadius: DSRadius.sm)
                VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                    Text(title)
                        .font(piFont(17, weight: .semibold, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                    if let subtitle, !subtitle.isEmpty {
                        HStack(spacing: DSSpacing.xs) {
                            if showsAttention {
                                DSIconView(icon: .warning, size: .micro)
                                    .foregroundStyle(Color.piWarning)
                            }
                            Text(subtitle)
                                .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                                .monospacedDigit()
                                .foregroundStyle(Color.piTextSecondary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                        }
                    }
                }
                Spacer(minLength: 0)
                DSIconView(icon: .chevronRight, size: .tiny)
                    .foregroundStyle(isHighlighted ? Color.piAccent : Color.piTextSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct WorkbenchStatusBadge: View {
    let session: SessionSummary
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        if !session.waiting.isEmpty {
            LiveBadge(text: waitLabel, color: .piWarning)
        } else if session.busy || session.hasRunningBackgroundTasks {
            LiveBadge(text: settings.t("project.session.running"), color: .piAccent, animated: true)
        } else {
            LiveBadge(text: settings.t("project.session.live"), color: .piSuccess)
        }
    }

    private var waitLabel: String {
        let key = "session.waiting.\(session.waiting)"
        let value = settings.t(key)
        return value == key ? session.waiting : value
    }
}

struct FocusPickerSheet: View {
    @ObservedObject var vm: WorkbenchViewModel
    let onSelect: (String?) -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    private var candidates: [SessionSummary] {
        var out: [SessionSummary] = []
        var seen = Set<String>()
        let ordered = [vm.focus].compactMap { $0 } + vm.attention + vm.recent
        for session in ordered where seen.insert(session.id).inserted {
            out.append(session)
        }
        return out
    }

    private var pinnedEffective: String {
        candidates.contains(where: { $0.id == vm.pinnedFocusId }) ? vm.pinnedFocusId : ""
    }

    var body: some View {
        DSSheetScaffold(
            title: settings.t("home.workbench.focus.picker"),
            doneTitle: settings.t("common.done"),
            doneIdentifier: "focus.done"
        ) {
            List {
                Section {
                    Button {
                        choose(nil)
                    } label: {
                        DSListRow(
                            title: settings.t("home.workbench.focus.auto"),
                            subtitle: settings.t("home.workbench.focus.auto.subtitle"),
                            icon: .refreshCircle,
                            iconColor: .piAccent,
                            trailing: {
                                if pinnedEffective.isEmpty {
                                    DSIconView(icon: .checkmark, size: .regular, weight: .semibold)
                                        .foregroundStyle(Color.piAccent)
                                }
                            }
                        )
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.piBackground)
                    .listRowSeparatorTint(Color.piSeparator)
                    .accessibilityAddTraits(pinnedEffective.isEmpty ? [.isSelected] : [])
                    .accessibilityValue(pinnedEffective.isEmpty ? settings.t("home.workbench.focus.selected") : "")
                    .accessibilityIdentifier("home.focus.option.auto")
                }
                if !candidates.isEmpty {
                    Section {
                        ForEach(candidates) { session in
                            Button {
                                choose(session.id)
                            } label: {
                                DSListRow(
                                    title: session.title.isEmpty
                                        ? settings.t("project.untitled")
                                        : session.title,
                                    subtitle: focusSubtitle(session),
                                    trailing: {
                                        if pinnedEffective == session.id {
                                            DSIconView(icon: .checkmark, size: .regular, weight: .semibold)
                                                .foregroundStyle(Color.piAccent)
                                        }
                                    }
                                )
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.piBackground)
                            .listRowSeparatorTint(Color.piSeparator)
                            .accessibilityAddTraits(pinnedEffective == session.id ? [.isSelected] : [])
                            .accessibilityValue(pinnedEffective == session.id ? settings.t("home.workbench.focus.selected") : "")
                            .accessibilityIdentifier("home.focus.option.\(session.id)")
                        }
                    } header: {
                        DSSectionHeader(title: settings.t("home.workbench.focus.sessions"))
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.piBackground.ignoresSafeArea())
        }
    }

    private func choose(_ id: String?) {
        onSelect(id)
    }

    private func focusSubtitle(_ session: SessionSummary) -> String {
        let time = AppFormatting.sessionTime(session.updatedAt, language: settings.effectiveLanguage)
        let project = WorkbenchFormatting.projectName(session)
        return time.isEmpty ? project : "\(project) · \(time)"
    }
}

enum WorkbenchFormatting {
    static func projectName(_ session: SessionSummary) -> String {
        let name = session.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let cwd = session.cwd.isEmpty ? session.project : session.cwd
        let base = (cwd as NSString).lastPathComponent
        return base.isEmpty ? cwd : base
    }

    @MainActor
    static func title(_ session: SessionSummary, settings: AppSettings) -> String {
        session.title.isEmpty ? settings.t("project.untitled") : session.title
    }

    @MainActor
    static func statusLabel(_ session: SessionSummary, settings: AppSettings) -> String? {
        guard session.live || session.hasRunningBackgroundTasks else { return nil }
        if !session.waiting.isEmpty {
            let key = "session.waiting.\(session.waiting)"
            let value = settings.t(key)
            return value == key ? session.waiting : value
        }
        let running = session.busy || session.hasRunningBackgroundTasks
        return settings.t(running ? "project.session.running" : "project.session.live")
    }

    /// Single VoiceOver label shared by attention/focus/recent rows: title → status →
    /// project → time → message count. Keeps the three row types consistent.
    @MainActor
    static func accessibilityLabel(
        _ session: SessionSummary,
        settings: AppSettings,
        includeMessages: Bool
    ) -> String {
        var parts = [title(session, settings: settings)]
        if let status = statusLabel(session, settings: settings) {
            parts.append(status)
        }
        parts.append(projectName(session))
        let time = AppFormatting.sessionTime(session.updatedAt, language: settings.effectiveLanguage)
        if !time.isEmpty { parts.append(time) }
        if includeMessages && session.messageCount > 0 {
            parts.append(String(format: settings.t("project.messages"), session.messageCount))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
