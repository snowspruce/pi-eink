import SwiftUI
import PiKit

/// Read-only supervisor brief pushed from the work-ledger page. Shows the last
/// schema-validated report (progress/changes/risks/suggestions + evidence); never
/// executes suggestions automatically.
struct SupervisorBriefView: View {
    @ObservedObject var vm: WorkbenchViewModel
    let canWrite: Bool
    var onOpenSession: ((String) -> Void)? = nil

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var actionError = ""
    @State private var actionMessage = ""
    @State private var copiedSuggestionId = ""
    @State private var expandedBriefSections: Set<String> = []

    var body: some View {
        VStack(spacing: .zero) {
            header
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.piBackground.ignoresSafeArea())
        #if os(iOS)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .edgeSwipeBack()
        #endif
        .task {
            await vm.refreshSupervisorBrief()
            markReadIfNeeded()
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
            .accessibilityIdentifier("supervisor.back")
            Text(settings.t("workLedger.briefEntry"))
                .font(piFont(17, weight: .semibold, scale: scale))
                .foregroundStyle(Color.piTextPrimary)
                .lineLimit(1)
            Spacer(minLength: DSSpacing.sm)
            if canWrite, vm.supervisorBrief?.state == "ready" {
                DSIconButton(
                    icon: .play,
                    label: settings.t("workLedger.brief.run"),
                    identifier: "supervisor.run",
                    isDisabled: busy,
                    isBusy: busy
                ) {
                    runSupervisor()
                }
            }
            DSIconButton(
                icon: .refresh,
                label: settings.t("workLedger.brief.refresh"),
                identifier: "supervisor.refresh",
                isDisabled: busy,
                isBusy: busy
            ) {
                refresh()
            }
        }
        .padding(.horizontal, DSSpacing.sm)
        .frame(minHeight: DSHitTarget.minimum)
        .background(Color.piBackground)
    }

    @ViewBuilder
    private var content: some View {
        if let brief = vm.supervisorBrief {
            switch brief.state {
            case "ready":
                reportView(brief)
            case "unavailable":
                stateView(
                    icon: .warning,
                    title: settings.t("workLedger.brief.unavailable"),
                    message: localizedBriefError(brief.error ?? ""),
                    identifier: "supervisor.unavailable"
                )
            case "invalid":
                stateView(
                    icon: .warning,
                    title: settings.t("workLedger.brief.invalid"),
                    message: localizedBriefError(brief.error ?? ""),
                    identifier: "supervisor.invalid"
                )
            case "disabled":
                stateView(
                    icon: .sparkle,
                    title: settings.t("workLedger.brief.disabled.title"),
                    message: settings.t("workLedger.brief.disabled.message"),
                    identifier: "supervisor.disabled",
                    canRun: false
                )
            default:
                stateView(
                    icon: .sparkle,
                    title: settings.t("workLedger.brief.never.title"),
                    message: settings.t("workLedger.brief.never.message"),
                    identifier: "supervisor.never"
                )
            }
        } else if vm.hasLoadedSupervisorBrief, let error = vm.supervisorBriefError {
            ScrollView {
                VStack(spacing: DSSpacing.lg) {
                    ErrorStateView(
                        message: APIErrorMessage.describe(error, settings: settings),
                        retryTitle: settings.t("common.retry")
                    ) {
                        refresh()
                    }
                    .accessibilityIdentifier("supervisor.errorState")
                    if !actionError.isEmpty {
                        Text(actionError)
                            .font(piFont(12, scale: scale))
                            .foregroundStyle(Color.piDanger)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("supervisor.error")
                    }
                }
                .padding(DSSpacing.gutter)
                .frame(maxWidth: PiLayout.regularMaxContentWidth)
                .frame(maxWidth: .infinity)
            }
        } else {
            LoadingStateView(text: settings.t("common.loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func stateView(icon: DSIcon, title: String, message: String,
                           identifier: String, canRun: Bool = true) -> some View {
        ScrollView {
            VStack(spacing: DSSpacing.lg) {
                EmptyStateView(icon: icon, title: title, message: message)
                    .accessibilityIdentifier(identifier)
                if !actionError.isEmpty {
                    Text(actionError)
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piDanger)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("supervisor.error")
                }
                if !actionMessage.isEmpty {
                    Text(actionMessage)
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piSuccess)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("supervisor.message")
                }
                if canWrite && canRun {
                    Button {
                        runSupervisor()
                    } label: {
                        HStack(spacing: DSSpacing.sm) {
                            if busy { ProgressView().controlSize(.small) }
                            Text(settings.t("workLedger.brief.run"))
                        }
                    }
                    .buttonStyle(DSSecondaryButtonStyle(scale: scale, size: .compact))
                    .disabled(busy)
                    .accessibilityIdentifier("supervisor.run")
                } else if !canRun {
                    EmptyView()
                } else {
                    Text(settings.t("error.readonly"))
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(DSSpacing.gutter)
            .frame(maxWidth: PiLayout.regularMaxContentWidth)
            .frame(maxWidth: .infinity)
        }
    }

    private func reportView(_ brief: SupervisorBrief) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DSSpacing.lg) {
                if let rawError = brief.error, !rawError.isEmpty {
                    DSBanner(
                        icon: .warning,
                        text: settings.t("workLedger.brief.lastError") + " · " + localizedBriefError(rawError),
                        color: .piWarning,
                        identifier: "supervisor.lastError"
                    )
                }
                if !actionError.isEmpty {
                    Text(actionError)
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piDanger)
                        .accessibilityIdentifier("supervisor.error")
                }
                if !actionMessage.isEmpty {
                    Text(actionMessage)
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piSuccess)
                        .accessibilityIdentifier("supervisor.message")
                }
                archiveLine(brief)
                if let report = brief.report {
                    let goal = report.overallGoal?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let summary = report.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !goal.isEmpty || !summary.isEmpty {
                        goalCard(goal.isEmpty ? summary : goal)
                    }
                    if !goal.isEmpty && !summary.isEmpty {
                        summarySection(summary)
                    }
                    if report.projects.isEmpty {
                        Text(settings.t("workLedger.brief.emptyReport"))
                            .font(piFont(15, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                    } else {
                        DSSectionHeader(title: String(format: settings.t("supervisor.allProjects"),
                                                      report.projects.count))
                            .accessibilityIdentifier("supervisor.allProjects")
                        ForEach(Array(report.projects.enumerated()), id: \.offset) { item in
                            projectCard(item.element)
                        }
                    }
                    if !report.openLoops.isEmpty {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            DSSectionHeader(title: settings.t("supervisor.openLoops"))
                            DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
                                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                                    ForEach(Array(report.openLoops.enumerated()), id: \.offset) { item in
                                        HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                                            DSIconView(icon: .warning, size: .tiny)
                                                .foregroundStyle(Color.piWarning)
                                            Text(item.element)
                                                .font(piFont(14, scale: scale))
                                                .foregroundStyle(Color.piTextPrimary)
                                                .lineSpacing(2)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        .accessibilityElement(children: .combine)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("supervisor.openLoops.card")
                        }
                    }
                } else {
                    Text(settings.t("workLedger.brief.emptyReport"))
                        .font(piFont(15, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
            .padding(DSSpacing.gutter)
            .frame(maxWidth: PiLayout.regularMaxContentWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .refreshable {
            await vm.refreshSupervisorBrief()
            markReadIfNeeded()
        }
    }

    /// Step 2: every successful publish is archived (30 kept). Servers predating
    /// the count omit it, which reads as unknown rather than zero.
    private func archiveLine(_ brief: SupervisorBrief) -> some View {
        Text(brief.historyCount.map { String(format: settings.t("supervisor.history.count"), $0) }
             ?? settings.t("supervisor.history.unknown"))
            .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
            .monospacedDigit()
            .foregroundStyle(Color.piTextSecondary)
            .accessibilityIdentifier("supervisor.history")
    }

    private func goalCard(_ text: String) -> some View {
        DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                Text(settings.t("supervisor.overallGoal"))
                    .font(piFont(11, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .accessibilityIdentifier("supervisor.overallGoal")
                Text(text)
                    .font(piFont(text.count > 120 ? 15 : 19,
                                 weight: text.count > 120 ? .medium : .semibold,
                                 scale: scale))
                    .foregroundStyle(text.count > 120 ? Color.piTextSecondary : Color.piTextPrimary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("supervisor.overallGoal.text")
            }
        }
    }

    private func summarySection(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSSectionHeader(title: settings.t("supervisor.windowSummary"))
            DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                    ForEach(Array(summaryBullets(summary).enumerated()), id: \.offset) { item in
                        HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                            Text("•")
                                .font(piFont(15, weight: .bold, scale: scale))
                                .foregroundStyle(Color.piAccent)
                                .accessibilityHidden(true)
                            Text(item.element)
                                .font(piFont(15, scale: scale))
                                .foregroundStyle(Color.piTextPrimary)
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("supervisor.summary")
            }
        }
    }

    private func summaryBullets(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let explicit = trimmed.split(whereSeparator: { $0.isNewline }).map { line -> String in
            var value = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            for prefix in ["- ", "• ", "* "] where value.hasPrefix(prefix) {
                value.removeFirst(prefix.count)
            }
            return value
        }.filter { !$0.isEmpty }
        if explicit.count > 1 { return explicit }
        var sentences: [String] = []
        var current = ""
        for character in trimmed {
            if character == "；" || character == ";" {
                let sentence = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sentence.isEmpty { sentences.append(sentence) }
                current = ""
                continue
            }
            current.append(character)
            if "。！？!?".contains(character) {
                let sentence = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sentence.isEmpty { sentences.append(sentence) }
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { sentences.append(rest) }
        return sentences.isEmpty ? [trimmed] : sentences
    }

    private func projectCard(_ project: SupervisorProjectReport) -> some View {
        let status = project.status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let unchanged = status == "unchanged"
        return DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                HStack(alignment: .center, spacing: DSSpacing.sm) {
                    Text(project.name.isEmpty ? project.lineId : project.name)
                        .font(piFont(17, weight: .semibold, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .lineLimit(1)
                        .accessibilityIdentifier("supervisor.project.\(project.id)")
                    if !project.status.isEmpty {
                        StatusBadge(
                            text: SupervisorBriefFormatting.statusLabel(project.status, settings: settings),
                            color: SupervisorBriefFormatting.statusColor(project.status)
                        )
                    }
                    Spacer(minLength: 0)
                }
                if unchanged {
                    Text(settings.t("supervisor.unchangedProgress"))
                        .font(piFont(13, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    if !project.progress.isEmpty {
                        VStack(alignment: .leading, spacing: DSSpacing.xs) {
                            sectionCaption(settings.t("supervisor.progress"))
                            Text(project.progress)
                                .font(piFont(15, scale: scale))
                                .foregroundStyle(Color.piTextPrimary)
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !project.risks.isEmpty {
                        VStack(alignment: .leading, spacing: DSSpacing.xs) {
                            sectionCaption("\(settings.t("supervisor.risks")) · \(project.risks.count)")
                            ForEach(Array(project.risks.enumerated()), id: \.offset) { item in
                                HStack(alignment: .firstTextBaseline, spacing: DSSpacing.xs) {
                                    DSIconView(icon: .warning, size: .tiny)
                                        .foregroundStyle(Color.piWarning)
                                    Text(item.element)
                                        .font(piFont(14, scale: scale))
                                        .foregroundStyle(Color.piTextPrimary)
                                        .lineSpacing(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                    if !project.suggestions.isEmpty {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            sectionCaption("\(settings.t("supervisor.suggestions")) · \(project.suggestions.count)")
                            ForEach(Array(project.suggestions.enumerated()), id: \.offset) { item in
                                suggestionRow(item.element)
                            }
                        }
                    }
                    if !project.changes.isEmpty {
                        changesDisclosure(project)
                    }
                }
            }
        }
    }

    private func sectionCaption(_ text: String) -> some View {
        Text(text)
            .font(piFont(11, weight: .semibold, scale: scale))
            .foregroundStyle(Color.piTextSecondary)
    }

    private func toggle(_ key: String) {
        if expandedBriefSections.contains(key) {
            expandedBriefSections.remove(key)
        } else {
            expandedBriefSections.insert(key)
        }
    }

    private func changesDisclosure(_ project: SupervisorProjectReport) -> some View {
        let key = "changes:\(project.id)"
        let expanded = expandedBriefSections.contains(key)
        return VStack(alignment: .leading, spacing: DSSpacing.xs) {
            Button {
                toggle(key)
            } label: {
                HStack(spacing: DSSpacing.xs) {
                    Text("\(settings.t("supervisor.changes")) · \(project.changes.count)")
                        .font(piFont(12, weight: .medium, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                    DSIconView(icon: expanded ? .chevronUp : .chevronDown, size: .tiny)
                        .foregroundStyle(Color.piTextSecondary)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: DSHitTarget.minimum, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("supervisor.changes.toggle.\(project.id)")
            if expanded {
                VStack(alignment: .leading, spacing: DSSpacing.xs) {
                    ForEach(Array(project.changes.enumerated()), id: \.offset) { item in
                        VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                            Text(item.element.summary)
                                .font(piFont(13, scale: scale))
                                .foregroundStyle(Color.piTextPrimary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("\(item.element.kind):\(item.element.ref)")
                                .font(piFont(10, design: .monospaced, scale: scale))
                                .foregroundStyle(Color.piTextSecondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(item.element.kind):\(item.element.ref) \(item.element.summary)")
                    }
                }
            }
        }
    }

    private func suggestionRow(_ suggestion: SupervisorSuggestion) -> some View {
        let evidenceKey = "evidence:\(suggestion.id)"
        let evidenceExpanded = expandedBriefSections.contains(evidenceKey)
        return VStack(alignment: .leading, spacing: DSSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                Text(suggestion.title)
                    .font(piFont(15, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let onOpenSession,
                   let sessionRef = suggestion.evidence.first(where: { $0.kind == "session" })?.ref,
                   !sessionRef.isEmpty {
                    Button(settings.t("workLedger.brief.openSession")) {
                        onOpenSession(sessionRef)
                    }
                    .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .inline))
                    .accessibilityIdentifier("supervisor.suggestion.open.\(suggestion.id)")
                }
                Button(copiedSuggestionId == suggestion.id
                       ? settings.t("workLedger.brief.copied")
                       : settings.t("workLedger.brief.copy")) {
                    let text = [suggestion.title, suggestion.rationale, suggestion.nextAction]
                        .filter { !$0.isEmpty }.joined(separator: "\n")
                    PlatformPasteboard.copy(text)
                    PlatformHaptics.play(.light, tag: "supervisor.copy")
                    copiedSuggestionId = suggestion.id
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        if copiedSuggestionId == suggestion.id { copiedSuggestionId = "" }
                    }
                }
                .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .inline))
                .accessibilityIdentifier("supervisor.suggestion.copy.\(suggestion.id)")
            }
            if !suggestion.rationale.isEmpty {
                Text(suggestion.rationale)
                    .font(piFont(13, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !suggestion.nextAction.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                    Text(settings.t("workLedger.next"))
                        .font(piFont(10, weight: .semibold, scale: scale))
                        .tracking(0.4)
                        .foregroundStyle(Color.piTextSecondary)
                        .fixedSize()
                    Text(suggestion.nextAction)
                        .font(piFont(14, weight: .medium, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !suggestion.evidence.isEmpty {
                Button {
                    toggle(evidenceKey)
                } label: {
                    HStack(spacing: DSSpacing.xs) {
                        Text("\(settings.t("supervisor.evidence")) · \(suggestion.evidence.count)")
                            .font(piFont(12, weight: .medium, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                        DSIconView(icon: evidenceExpanded ? .chevronUp : .chevronDown, size: .tiny)
                            .foregroundStyle(Color.piTextSecondary)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: DSHitTarget.minimum, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("supervisor.evidence.toggle.\(suggestion.id)")
                if evidenceExpanded {
                    ForEach(Array(suggestion.evidence.enumerated()), id: \.offset) { item in
                        VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                            Text("\(item.element.kind):\(item.element.ref)")
                                .font(piFont(10, design: .monospaced, scale: scale))
                                .foregroundStyle(Color.piTextSecondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            if !item.element.quote.isEmpty {
                                Text(item.element.quote)
                                    .font(piFont(12, scale: scale))
                                    .foregroundStyle(Color.piTextSecondary)
                                    .lineLimit(3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(item.element.kind):\(item.element.ref) \(item.element.quote)")
                    }
                }
            }
        }
        .padding(.top, DSSpacing.xs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("supervisor.suggestion.\(suggestion.id)")
    }

    private func localizedBriefError(_ raw: String) -> String {
        let code = raw.lowercased()
        if code.hasPrefix("report_invalid") { return settings.t("workLedger.brief.invalid") }
        if code == "supervisor_unavailable" || code == "bridge_error"
            || code == "report_timeout" || code.hasPrefix("supervisor_unavailable") {
            return settings.t("workLedger.brief.unavailable")
        }
        return raw
    }

    private func markReadIfNeeded() {
        guard canWrite, let brief = vm.supervisorBrief,
              brief.state == "ready", !brief.read else { return }
        Task { await vm.markSupervisorRead() }
    }

    private func refresh() {
        guard !busy else { return }
        busy = true
        actionError = ""
        actionMessage = ""
        Task { @MainActor in
            await vm.refreshSupervisorBrief()
            if let error = vm.supervisorBriefError {
                actionError = APIErrorMessage.describe(error, settings: settings)
            }
            markReadIfNeeded()
            busy = false
        }
    }

    private func runSupervisor() {
        guard canWrite, !busy else { return }
        busy = true
        actionError = ""
        actionMessage = ""
        Task { @MainActor in
            do {
                let result = try await vm.runSupervisor()
                if result.ok {
                    actionMessage = settings.t("workLedger.brief.runQueued")
                    if result.accepted {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        await vm.refreshSupervisorBrief()
                        markReadIfNeeded()
                    }
                } else if let error = result.error, !error.isEmpty {
                    actionError = localizedBriefError(error)
                }
            } catch {
                actionError = APIErrorMessage.describe(error, settings: settings)
            }
            busy = false
        }
    }
}
