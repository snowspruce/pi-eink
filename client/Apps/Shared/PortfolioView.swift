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
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false

    private var line: PortfolioLine {
        vm.portfolio.first(where: { $0.id == lineId })
            ?? PortfolioLine(id: lineId, name: fallbackName)
    }

    private var lineSessions: [SessionSummary] {
        var seen = Set<String>()
        var out: [SessionSummary] = []
        let ordered = [vm.focus].compactMap { $0 } + vm.attention + vm.recent
        for session in ordered where line.contains(cwd: session.cwd) {
            guard seen.insert(session.id).inserted else { continue }
            out.append(session)
        }
        return Array(out.prefix(5))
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
                                        if project.live {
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
                    if lineSessions.isEmpty {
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
        .task { await vm.refreshLedger() }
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

    private var filteredLines: [PortfolioLine] {
        let matched = vm.portfolio.filter { $0.matchesLedgerFilter(filter) }
        return matched.enumerated().sorted { lhs, rhs in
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
                        DSListRow(
                            title: settings.t("workLedger.briefEntry"),
                            subtitle: briefSubtitle,
                            icon: .sparkle,
                            iconColor: briefUnread ? .piAccent : .piTextSecondary,
                            showsChevron: true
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
                            DSListRow(
                                title: line.name,
                                subtitle: line.next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? settings.t("workLedger.noNext") : line.next,
                                showsChevron: true,
                                trailing: { ledgerTrailing(line) }
                            )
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
        var parts = [line.name]
        let next = line.next.trimmingCharacters(in: .whitespacesAndNewlines)
        parts.append(next.isEmpty ? settings.t("workLedger.noNext") : next)
        let blocker = line.blocker.trimmingCharacters(in: .whitespacesAndNewlines)
        if !blocker.isEmpty {
            parts.append(settings.t("portfolio.blocker") + ": " + blocker)
        }
        if let status = line.derived?.status, !status.isEmpty {
            parts.append(settings.t("workLedger.status.\(status)"))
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

    private var briefSubtitle: String {
        guard let brief = vm.supervisorBrief else { return settings.t("workLedger.brief.never.title") }
        switch brief.state {
        case "ready":
            if briefUnread { return settings.t("workLedger.briefUnread") }
            if let generated = brief.generatedAt {
                return AppFormatting.sessionTime(String(generated), language: settings.effectiveLanguage)
            }
            return settings.t("common.done")
        case "unavailable": return settings.t("workLedger.brief.unavailable")
        case "invalid": return settings.t("workLedger.brief.invalid")
        default: return settings.t("workLedger.brief.never.title")
        }
    }

    @ViewBuilder
    private func ledgerTrailing(_ line: PortfolioLine) -> some View {
        VStack(alignment: .trailing, spacing: DSSpacing.xxs) {
            HStack(spacing: DSSpacing.xs) {
                if !line.blocker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    DSIconView(icon: .warning, size: .tiny)
                        .foregroundStyle(Color.piWarning)
                        .accessibilityHidden(true)
                }
                let status = line.derived?.status ?? ""
                if !status.isEmpty, status != "no_sessions" {
                    Text(statusLabel(status))
                        .font(piFont(11, weight: .semibold, scale: scale))
                        .foregroundStyle(statusColor(status))
                        .lineLimit(1)
                }
            }
            Text(reviewedText(line.reviewedAt))
                .font(piFont(10, design: .monospaced, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .lineLimit(1)
        }
    }

    private func statusLabel(_ status: String) -> String {
        settings.t("workLedger.status.\(status)")
    }

    private func statusColor(_ status: String) -> Color {
        switch status {
        case "waiting": return .piWarning
        case "busy": return .piAccent
        case "live": return .piSuccess
        default: return .piTextSecondary
        }
    }

    private func reviewedText(_ reviewedAt: Int?) -> String {
        guard let reviewedAt, reviewedAt > 0 else { return settings.t("workLedger.neverReviewed") }
        let raw = AppFormatting.sessionTime(String(reviewedAt), language: settings.effectiveLanguage)
        return String(format: settings.t("workLedger.reviewed"), raw)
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
    let loadError: Error?
    let onRetry: (() -> Void)?
    @State private var selectedId: String?
    @State private var filter: WorkLedgerFilter
    @State private var editTarget: PortfolioLine?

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
        loadError: Error? = nil,
        onRetry: (() -> Void)? = nil
    ) {
        self.lines = lines
        self.attention = attention
        self.brief = brief
        self.onOpenProject = onOpenProject
        self.onOpenBrief = onOpenBrief
        self.onSave = onSave
        self.loadError = loadError
        self.onRetry = onRetry
        _selectedId = State(initialValue: initialLineId)
        _filter = State(initialValue: initialFilter)
    }

    private var selectedLine: PortfolioLine? {
        guard let selectedId else { return nil }
        return lines.first(where: { $0.id == selectedId })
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
    }

    private var backToListButton: some View {
        Button(settings.t("common.back")) {
            selectedId = nil
        }
        .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .compact))
        .accessibilityIdentifier("portfolioList.back")
    }

    private var briefSubtitle: String {
        guard let brief else { return settings.t("workLedger.brief.never.title") }
        switch brief.state {
        case "ready":
            if !brief.read { return settings.t("workLedger.briefUnread") }
            if let generated = brief.generatedAt {
                return AppFormatting.sessionTime(String(generated), language: settings.effectiveLanguage)
            }
            return settings.t("common.done")
        case "unavailable": return settings.t("workLedger.brief.unavailable")
        case "invalid": return settings.t("workLedger.brief.invalid")
        default: return settings.t("workLedger.brief.never.title")
        }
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
                                DSListRow(
                                    title: settings.t("workLedger.briefEntry"),
                                    subtitle: briefSubtitle,
                                    icon: .sparkle,
                                    iconColor: (brief?.state == "ready" && brief?.read == false)
                                        ? .piAccent : .piTextSecondary,
                                    showsChevron: true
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
                                    DSListRow(
                                        title: line.name,
                                        subtitle: line.next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                            ? settings.t("workLedger.noNext") : line.next,
                                        showsChevron: true,
                                        trailing: {
                                            VStack(alignment: .trailing, spacing: DSSpacing.xxs) {
                                                HStack(spacing: DSSpacing.xs) {
                                                    if !line.blocker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                                        DSIconView(icon: .warning, size: .tiny)
                                                            .foregroundStyle(Color.piWarning)
                                                            .accessibilityHidden(true)
                                                    }
                                                    if let status = line.derived?.status,
                                                       status != "no_sessions" {
                                                        Text(settings.t("workLedger.status.\(status)"))
                                                            .font(piFont(11, weight: .semibold, scale: scale))
                                                            .foregroundStyle(status == "waiting" ? Color.piWarning
                                                                             : (status == "busy" ? Color.piAccent
                                                                                : (status == "live" ? Color.piSuccess : Color.piTextSecondary)))
                                                    }
                                                }
                                                Text(reviewedText(line.reviewedAt))
                                                    .font(piFont(10, design: .monospaced, scale: scale))
                                                    .foregroundStyle(Color.piTextSecondary)
                                            }
                                        }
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
        var parts = [line.name]
        let next = line.next.trimmingCharacters(in: .whitespacesAndNewlines)
        parts.append(next.isEmpty ? settings.t("workLedger.noNext") : next)
        let blocker = line.blocker.trimmingCharacters(in: .whitespacesAndNewlines)
        if !blocker.isEmpty {
            parts.append(settings.t("portfolio.blocker") + ": " + blocker)
        }
        if let status = line.derived?.status, !status.isEmpty {
            parts.append(settings.t("workLedger.status.\(status)"))
        }
        parts.append(reviewedText(line.reviewedAt))
        return parts.joined(separator: ", ")
    }

    private func lineDetail(_ line: PortfolioLine) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DSSpacing.lg) {
                DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
                    VStack(alignment: .leading, spacing: DSSpacing.sm) {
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
                                        if project.live {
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
