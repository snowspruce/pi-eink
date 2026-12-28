import SwiftUI
import PiKit

/// Home business-line card: declared stage/summary/next/blocker + live/awaiting counts
/// and metric chips. Used by the iOS workbench list and the macOS workbench canvas.
struct PortfolioLineCard: View {
    let line: PortfolioLine
    var awaiting: Int = 0
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                HStack(alignment: .center, spacing: DSSpacing.sm) {
                    Text(line.name)
                        .font(piFont(17, weight: .semibold, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .lineLimit(1)
                    if !line.stage.isEmpty {
                        StatusBadge(text: line.stage, color: .piInfo)
                    }
                    Spacer(minLength: 0)
                    DSIconView(icon: .chevronRight, size: .tiny)
                        .foregroundStyle(Color.piTextSecondary)
                }
                PortfolioLineFacts(line: line)
                PortfolioLineFooter(line: line, awaiting: awaiting)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(
            PortfolioLineFormatting.accessibilityLabel(
                line: line, awaiting: awaiting, settings: settings)))
    }
}

/// Summary + next step + blocker rows shared by the card and the detail pages.
struct PortfolioLineFacts: View {
    let line: PortfolioLine
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        if !line.summary.isEmpty || !line.next.isEmpty || !line.blocker.isEmpty {
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                if !line.summary.isEmpty {
                    Text(line.summary)
                        .font(piFont(13, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
            } else {
                Text(settings.t("portfolio.idle"))
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
            }
            if awaiting > 0 {
                LiveBadge(text: String(format: settings.t("portfolio.awaiting"), awaiting),
                          color: .piWarning)
            }
            ForEach(line.metrics, id: \.self) { metric in
                Text(metric.value.isEmpty ? metric.label : "\(metric.label) \(metric.value)")
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .monospacedDigit()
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
    let onOpenSession: (SessionSummary) -> Void
    let onOpenProject: (Project) -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss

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
                            if !line.stage.isEmpty {
                                StatusBadge(text: line.stage, color: .piInfo)
                            }
                            PortfolioLineFacts(line: line)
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
            VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                Text(line.name)
                    .font(piFont(17, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineLimit(1)
                if !line.stage.isEmpty {
                    Text(line.stage)
                        .font(piFont(11, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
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
    /// A line demands a spot on the workbench only when it has a declared blocker or
    /// one of its live sessions is waiting for the user; everything else lives behind
    /// the secondary business-lines entry.
    func needsAttention(in sessions: [SessionSummary]) -> Bool {
        !blocker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || attentionCount(in: sessions) > 0
    }
}

/// Secondary business-lines browser opened from the workbench quiet entry. Lists all
/// declared lines and pushes the existing line detail page.
struct PortfolioListView: View {
    @ObservedObject var vm: WorkbenchViewModel
    let onOpenLine: (PortfolioLine) -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss

    private let cardInsets = EdgeInsets(
        top: DSSpacing.sm,
        leading: DSSpacing.gutter,
        bottom: DSSpacing.sm,
        trailing: DSSpacing.gutter
    )

    var body: some View {
        VStack(spacing: .zero) {
            header
            if vm.portfolio.isEmpty {
                EmptyStateView(
                    icon: .flowchart,
                    title: settings.t("portfolio.empty.title"),
                    message: settings.t("portfolio.empty.message")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.piBackground.ignoresSafeArea())
            } else {
                List {
                    ForEach(vm.portfolio) { line in
                        Button {
                            onOpenLine(line)
                        } label: {
                            PortfolioLineCard(
                                line: line,
                                awaiting: line.attentionCount(in: vm.attention)
                            )
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparator(.hidden)
                        .listRowInsets(cardInsets)
                        .accessibilityHint(settings.t("home.workbench.open"))
                        .accessibilityIdentifier("portfolioList.line.\(line.id)")
                    }
                }
                .listStyle(.plain)
                #if os(iOS)
                .listSectionSpacing(DSSpacing.sm)
                #endif
                .scrollContentBackground(.hidden)
                .refreshable { await vm.load(silent: true) }
                .frame(maxWidth: PiLayout.regularMaxContentWidth)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.piBackground.ignoresSafeArea())
        #if os(iOS)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .edgeSwipeBack()
        #endif
        .task { await vm.load(silent: true) }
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
            Text(verbatim: "\(vm.portfolio.count)")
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
}

#if os(macOS)
/// macOS sheet opened from the workbench business-lines entry (or an exception card):
/// lists all lines, then shows one line's facts/projects inline; choosing a project
/// selects it in the sidebar. The single sheet keeps the Done button stable.
struct PortfolioListSheet: View {
    let lines: [PortfolioLine]
    let attention: [SessionSummary]
    let onOpenProject: (Project) -> Void
    @State private var selectedId: String?

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss

    init(
        lines: [PortfolioLine],
        attention: [SessionSummary],
        initialLineId: String? = nil,
        onOpenProject: @escaping (Project) -> Void
    ) {
        self.lines = lines
        self.attention = attention
        self.onOpenProject = onOpenProject
        _selectedId = State(initialValue: initialLineId)
    }

    private var selectedLine: PortfolioLine? {
        guard let selectedId else { return nil }
        return lines.first(where: { $0.id == selectedId })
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
            ScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.lg) {
                    ForEach(lines) { line in
                        Button {
                            selectedId = line.id
                        } label: {
                            PortfolioLineCard(
                                line: line,
                                awaiting: line.attentionCount(in: attention)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(settings.t("home.workbench.open"))
                        .accessibilityIdentifier("portfolioList.line.\(line.id)")
                    }
                }
                .padding(DSSpacing.gutter)
            }
            .background(Color.piBackground)
        }
    }

    private func lineDetail(_ line: PortfolioLine) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DSSpacing.lg) {
                DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
                    VStack(alignment: .leading, spacing: DSSpacing.sm) {
                        if !line.stage.isEmpty {
                            StatusBadge(text: line.stage, color: .piInfo)
                        }
                        PortfolioLineFacts(line: line)
                        PortfolioLineFooter(
                            line: line,
                            awaiting: line.attentionCount(in: attention)
                        )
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

enum PortfolioLineFormatting {
    @MainActor
    static func accessibilityLabel(
        line: PortfolioLine,
        awaiting: Int,
        settings: AppSettings
    ) -> String {
        var parts: [String] = [line.name]
        if !line.stage.isEmpty { parts.append(line.stage) }
        if !line.summary.isEmpty { parts.append(line.summary) }
        if !line.next.isEmpty { parts.append(settings.t("portfolio.next") + " " + line.next) }
        if !line.blocker.isEmpty {
            parts.append(settings.t("portfolio.blocker") + " " + line.blocker)
        }
        if line.liveSessionCount > 0 {
            parts.append(String(format: settings.t("portfolio.liveCount"), line.liveSessionCount))
        }
        if awaiting > 0 {
            parts.append(String(format: settings.t("portfolio.awaiting"), awaiting))
        }
        for metric in line.metrics where !metric.value.isEmpty {
            parts.append("\(metric.label) \(metric.value)")
        }
        return parts.joined(separator: ", ")
    }
}
