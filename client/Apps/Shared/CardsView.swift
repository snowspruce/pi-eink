import SwiftUI
import PiKit

// MARK: - Busy indicator

struct BusyIndicator: View {
    let busy: Bool
    @Environment(\.piReduceMotion) private var reduceMotion

    var body: some View {
        if busy {
            if reduceMotion {
                dots(step: 0)
            } else {
                TimelineView(.periodic(from: .now, by: 0.4)) { context in
                    dots(step: step(for: context.date))
                }
            }
        } else {
            Circle()
                .fill(Color.secondary.opacity(0.5))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
        }
    }

    private func dots(step: Int) -> some View {
        HStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 5, height: 5)
                    .opacity(opacity(index: index, step: step))
            }
        }
        .accessibilityHidden(true)
    }

    private func opacity(index: Int, step: Int) -> Double {
        switch (index + step) % 3 {
        case 0: return 0.35
        case 1: return 0.65
        default: return 1.0
        }
    }

    private func step(for date: Date) -> Int {
        Int(date.timeIntervalSinceReferenceDate / 0.4) % 3
    }
}

// MARK: - Runtime status

struct RuntimeStatusBar: View {
    @ObservedObject var vm: SessionViewModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                BusyIndicator(busy: vm.sessionInfo.busy)
                Text(primaryText)
                    .font(piFont(12, weight: .medium, scale: scale))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if vm.sessionInfo.queued > 0 {
                    StatusBadge(
                        text: String(format: settings.t("runtime.queued"), vm.sessionInfo.queued),
                        color: .orange
                    )
                }
                if vm.sessionInfo.pending {
                    StatusBadge(text: settings.t("runtime.pending"), color: .blue)
                }
                elapsedView
            }
            if !detailsText.isEmpty {
                Text(detailsText)
                    .font(piFont(10.5, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(primaryText)
        .accessibilityValue(detailsText)
        .accessibilityIdentifier("runtime.status")
    }

    private var primaryText: String {
        let activity = vm.sessionInfo.activity.trimmingCharacters(in: .whitespacesAndNewlines)
        if vm.sessionInfo.busy {
            return activity.isEmpty ? settings.t("runtime.busy") : activity
        }
        if !vm.sessionInfo.live { return settings.t("runtime.offline") }
        return settings.t("runtime.idle")
    }

    @ViewBuilder
    private var elapsedView: some View {
        if vm.sessionInfo.busy, let start = vm.busySinceMs {
            TimelineView(.periodic(from: .now, by: 5)) { context in
                let nowMs = Int(context.date.timeIntervalSince1970 * 1000)
                Text(
                    AppFormatting.durationText(
                        ms: 0,
                        startTime: start,
                        endTime: nil,
                        running: true,
                        nowMilliseconds: nowMs
                    )
                )
                .font(.system(size: 11 * scale, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.piTextSecondary)
            }
        }
    }

    private var detailsText: String {
        var parts: [String] = []
        let model = AppFormatting.modelShortName(vm.sessionInfo.model)
        if !model.isEmpty { parts.append(model) }
        let thinking = vm.sessionInfo.thinking.trimmingCharacters(in: .whitespacesAndNewlines)
        if !thinking.isEmpty {
            parts.append("\(settings.t("runtime.thinking")) \(thinking)")
        }
        if let context = vm.sessionInfo.context, context.window > 0 || context.tokens > 0 {
            parts.append(UsageFormatting.context(context))
        }
        let usage = vm.sessionInfo.usage
        if usage.input > 0 || usage.output > 0 {
            parts.append(UsageFormatting.usage(usage))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Approval

struct ApprovalCardView: View {
    let card: ApprovalCard
    let isBusy: Bool
    let onApprove: () -> Void
    let onDeny: () -> Void

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var app: AppModel
    @Environment(\.appScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(Color.piWarning)
                    .accessibilityHidden(true)
                Text(settings.t("approval.title"))
                    .font(piFont(14, weight: .semibold, scale: scale))
                Spacer(minLength: 0)
                if let timeout = card.timeoutMs, timeout > 0 {
                    Text(String(format: settings.t("approval.timeout"), timeout / 1000))
                        .font(.caption2)
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
            if !card.reason.isEmpty {
                Text(card.reason)
                    .font(piFont(13, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !card.command.isEmpty {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(card.command)
                        .font(.system(size: 12.5, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.piCodeBackground)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            HStack(spacing: 10) {
                Button {
                    PlatformHaptics.play(.medium, tag: "approval.approve")
                    onApprove()
                } label: {
                    Label(settings.t("approval.approve"), systemImage: "checkmark.circle.fill")
                        .font(piFont(14, weight: .semibold, scale: scale))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(isBusy || app.isReadOnly)
                .accessibilityLabel(settings.t("approval.approve"))
                .accessibilityIdentifier("approval.approve")

                Button {
                    PlatformHaptics.play(.warning, tag: "approval.deny")
                    onDeny()
                } label: {
                    Label(settings.t("approval.deny"), systemImage: "xmark.circle.fill")
                        .font(piFont(14, weight: .semibold, scale: scale))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .disabled(isBusy || app.isReadOnly)
                .accessibilityLabel(settings.t("approval.deny"))
                .accessibilityIdentifier("approval.deny")
            }
        }
        .padding(12)
        .background(Color.piSurface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.piWarning.opacity(0.5), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(settings.t("approval.title"))
        .accessibilityHint(settings.t("a11y.approval.hint"))
        .accessibilityIdentifier("card.approval")
        .accessibilityAction(named: Text(settings.t("approval.approve"))) {
            guard !isBusy, !app.isReadOnly else { return }
            PlatformHaptics.play(.medium, tag: "approval.approve")
            onApprove()
        }
        .accessibilityAction(named: Text(settings.t("approval.deny"))) {
            guard !isBusy, !app.isReadOnly else { return }
            PlatformHaptics.play(.warning, tag: "approval.deny")
            onDeny()
        }
    }
}

// MARK: - Ask questionnaires

struct AskCardView: View {
    @EnvironmentObject private var app: AppModel
    let card: AskCard
    let isBusy: Bool
    let isSubmitting: Bool
    let onSubmit: ([AskAnswer]) -> Void
    let onCancel: () -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    @State private var singleSelections: [Int: Int] = [:]
    @State private var multiSelections: [Int: Set<Int>] = [:]
    @State private var customTexts: [Int: String] = [:]
    @State private var showValidation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.bubble.fill")
                    .foregroundStyle(Color.piWarning)
                    .accessibilityHidden(true)
                Text(settings.t("ask.title"))
                    .font(piFont(14, weight: .semibold, scale: scale))
                if card.questions.count > 1 {
                    StatusBadge(text: "\(card.questions.count)", color: .orange)
                }
                Spacer(minLength: 0)
            }

            ForEach(Array(card.questions.enumerated()), id: \.offset) { item in
                AskQuestionView(
                    questionIndex: item.offset,
                    question: item.element,
                    selectedSingle: Binding(
                        get: { singleSelections[item.offset] },
                        set: { singleSelections[item.offset] = $0 }
                    ),
                    selectedMulti: Binding(
                        get: { multiSelections[item.offset] ?? [] },
                        set: { multiSelections[item.offset] = $0 }
                    ),
                    customText: Binding(
                        get: { customTexts[item.offset] ?? "" },
                        set: { customTexts[item.offset] = $0 }
                    )
                )
                .id("\(card.toolCallId)-q-\(item.offset)")
            }

            if showValidation && !isComplete {
                Text(settings.t("ask.validation"))
                    .font(.caption)
                    .foregroundStyle(Color.piDanger)
                    .accessibilityIdentifier("ask.validation")
            }

            HStack(spacing: 10) {
                Button {
                    attemptSubmit()
                } label: {
                    HStack(spacing: 6) {
                        if isSubmitting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(isSubmitting ? settings.t("ask.submitting") : settings.t("ask.submit"))
                            .font(piFont(14, weight: .semibold, scale: scale))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isBusy || app.isReadOnly)
                .accessibilityLabel(settings.t("ask.submit"))
                .accessibilityIdentifier("ask.submit")

                Button {
                    PlatformHaptics.play(.light, tag: "ask.cancel")
                    onCancel()
                } label: {
                    Text(settings.t("ask.cancel"))
                        .font(piFont(14, scale: scale))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(isBusy || app.isReadOnly)
                .accessibilityLabel(settings.t("ask.cancel"))
                .accessibilityIdentifier("ask.cancel")
            }
        }
        .padding(12)
        .background(Color.piSurface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.piWarning.opacity(0.45), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(settings.t("ask.title"))
        .accessibilityHint(settings.t("a11y.ask.hint"))
        .accessibilityIdentifier("card.ask")
    }

    private var isComplete: Bool {
        if card.questions.isEmpty { return true }
        for (index, question) in card.questions.enumerated() {
            let custom = (customTexts[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if question.multiSelect {
                let picked = multiSelections[index] ?? []
                if picked.isEmpty && custom.isEmpty { return false }
            } else {
                if singleSelections[index] == nil && custom.isEmpty { return false }
            }
        }
        return true
    }

    private func attemptSubmit() {
        guard isComplete else {
            showValidation = true
            PlatformHaptics.play(.warning, tag: "ask.validation")
            return
        }
        showValidation = false
        PlatformHaptics.play(.light, tag: "ask.submit")
        onSubmit(buildAnswers())
    }

    private func buildAnswers() -> [AskAnswer] {
        var answers: [AskAnswer] = []
        for (index, question) in card.questions.enumerated() {
            var indexes: [Int] = []
            if question.multiSelect {
                indexes = Array(multiSelections[index] ?? []).sorted()
            } else if let single = singleSelections[index] {
                indexes = [single]
            }
            let text = (customTexts[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            answers.append(AskAnswer(questionIndex: index, optionIndexes: indexes, text: text))
        }
        return answers
    }
}

struct AskQuestionView: View {
    @EnvironmentObject private var app: AppModel
    let questionIndex: Int
    let question: AskQuestion
    @Binding var selectedSingle: Int?
    @Binding var selectedMulti: Set<Int>
    @Binding var customText: String

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !question.header.isEmpty {
                Text(question.header)
                    .font(piFont(11, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
            }
            Text(question.question.isEmpty ? "?" : question.question)
                .font(piFont(14, weight: .medium, scale: scale))
                .fixedSize(horizontal: false, vertical: true)
            if question.multiSelect {
                Text(settings.t("ask.multiHint"))
                    .font(.caption2)
                    .foregroundStyle(Color.piTextSecondary)
            }
            ForEach(Array(question.options.enumerated()), id: \.offset) { item in
                optionRow(optionIndex: item.offset, option: item.element)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(settings.t("ask.custom"))
                    .font(.caption)
                    .foregroundStyle(Color.piTextSecondary)
                TextField(settings.t("ask.custom.placeholder"), text: $customText)
                    .textFieldStyle(.plain)
                    .font(piFont(14, scale: scale))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(Color.piElevated)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .disabled(app.isReadOnly)
                    .accessibilityIdentifier("ask.text.\(questionIndex)")
            }
        }
        .padding(10)
        .background(Color.piBackground.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func optionRow(optionIndex: Int, option: AskOption) -> some View {
        let selected = isSelected(optionIndex)
        return Button {
            toggle(optionIndex)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: iconName(selected: selected))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label.isEmpty ? "—" : option.label)
                        .font(piFont(14, scale: scale))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                    if !option.description.isEmpty {
                        Text(option.description)
                            .font(.caption)
                            .foregroundStyle(Color.piTextSecondary)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.12) : Color.piSurface)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(app.isReadOnly)
        .accessibilityLabel(optionAccessibilityLabel(option))
        .accessibilityHint(settings.t(question.multiSelect ? "a11y.ask.option.multi" : "a11y.ask.option.single"))
        .accessibilityIdentifier("ask.option.\(questionIndex).\(optionIndex)")
        .accessibilityAddTraits(selected ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }

    private func optionAccessibilityLabel(_ option: AskOption) -> String {
        let label = option.label.isEmpty ? "—" : option.label
        let description = option.description.trimmingCharacters(in: .whitespacesAndNewlines)
        return description.isEmpty ? label : "\(label), \(description)"
    }

    private func isSelected(_ optionIndex: Int) -> Bool {
        if question.multiSelect {
            return selectedMulti.contains(optionIndex)
        }
        return selectedSingle == optionIndex
    }

    private func iconName(selected: Bool) -> String {
        if question.multiSelect {
            return selected ? "checkmark.square.fill" : "square"
        }
        return selected ? "largecircle.fill.circle" : "circle"
    }

    private func toggle(_ optionIndex: Int) {
        if question.multiSelect {
            var next = selectedMulti
            if next.contains(optionIndex) {
                next.remove(optionIndex)
            } else {
                next.insert(optionIndex)
            }
            selectedMulti = next
        } else {
            selectedSingle = optionIndex
        }
    }
}

// MARK: - Runtime cards

struct InfoCard<Content: View>: View {
    let title: String
    let icon: String
    let trailingText: String
    let titleID: String
    let cardID: String
    private let content: Content

    init(
        title: String,
        icon: String,
        trailingText: String = "",
        titleID: String = "",
        cardID: String = "",
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.trailingText = trailingText
        self.titleID = titleID
        self.cardID = cardID
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                titleText
                Spacer(minLength: 0)
                if !trailingText.isEmpty {
                    Text(trailingText)
                        .font(.caption2)
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.piSurface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.piSeparator.opacity(0.4), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(cardID)
    }

    @ViewBuilder
    private var titleText: some View {
        if titleID.isEmpty {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.piTextSecondary)
        } else {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.piTextSecondary)
                .accessibilityIdentifier(titleID)
        }
    }
}

struct RuntimeCardsSection: View {
    @ObservedObject var vm: SessionViewModel
    let onOpenBgLog: (PiKit.BackgroundTask) -> Void

    init(vm: SessionViewModel, onOpenBgLog: @escaping (PiKit.BackgroundTask) -> Void = { _ in }) {
        self.vm = vm
        self.onOpenBgLog = onOpenBgLog
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !vm.cards.todos.isEmpty {
                TodosCardView(todos: vm.cards.todos)
            }
            if !vm.cards.workflows.isEmpty {
                WorkflowsCardView(workflows: vm.cards.workflows)
            }
            if !vm.cards.subagents.isEmpty {
                SubagentsCardView(subagents: vm.cards.subagents)
            }
            if !vm.cards.bg.isEmpty {
                BackgroundCardView(
                    tasks: vm.cards.bg,
                    canKill: vm.sessionInfo.canWrite,
                    isBusy: vm.busyAction != nil,
                    onKill: { id in
                        Task { await vm.killBackground(id: id) }
                    },
                    onLog: { id in
                        let task = vm.cards.bg.first { $0.id == id } ?? PiKit.BackgroundTask(id: id)
                        onOpenBgLog(task)
                    }
                )
            }
        }
    }
}

struct TodosCardView: View {
    let todos: [TodoItem]

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    private var visibleTodos: [TodoItem] {
        todos.filter { !$0.isDeleted }
    }

    var body: some View {
        let items = visibleTodos
        if !items.isEmpty {
            InfoCard(
                title: settings.t("cards.todos"),
                icon: "checklist",
                trailingText: "\(items.filter { $0.isCompleted }.count)/\(items.count)",
                cardID: "card.todos"
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(items.prefix(12).enumerated()), id: \.offset) { item in
                        todoRow(item.element)
                    }
                    if items.count > 12 {
                        Text(String(format: settings.t("common.more"), items.count - 12))
                            .font(.caption2)
                            .foregroundStyle(Color.piTextSecondary)
                    }
                }
            }
        }
    }

    private func todoRow(_ todo: TodoItem) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: todoIcon(todo.status))
                .font(.caption)
                .foregroundStyle(todoColor(todo.status))
            VStack(alignment: .leading, spacing: 1) {
                Text(todoTitle(todo))
                    .font(piFont(13, scale: scale))
                    .strikethrough(todo.isCompleted, color: .secondary)
                    .foregroundStyle(todo.isCompleted ? Color.secondary : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let blocked = todo.blockedBy.first {
                    Text(String(format: settings.t("cards.blockedBy"), blocked))
                        .font(.caption2)
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
            Spacer(minLength: 0)
            Text(String(format: settings.t("cards.id"), todo.id))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Color.piTextSecondary)
        }
        .frame(minHeight: 28)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(todoAccessibilityLabel(todo))
    }

    private func todoAccessibilityLabel(_ todo: TodoItem) -> String {
        let status: String
        switch todo.status {
        case .completed: status = settings.t("a11y.cards.todos.completed")
        case .inProgress: status = settings.t("a11y.cards.todos.inProgress")
        case .pending: status = settings.t("a11y.cards.todos.pending")
        default: status = settings.t("a11y.cards.todos.other")
        }
        return "\(status), \(todoTitle(todo)), #\(todo.id)"
    }

    private func todoTitle(_ todo: TodoItem) -> String {
        if todo.status == .inProgress, let active = todo.activeForm, !active.isEmpty {
            return active
        }
        if !todo.subject.isEmpty { return todo.subject }
        return todo.description ?? ""
    }

    private func todoIcon(_ status: TodoStatus) -> String {
        switch status {
        case .completed: return "checkmark.circle.fill"
        case .inProgress: return "circle.lefthalf.filled"
        case .pending: return "circle"
        case .deleted, .other: return "minus.circle"
        }
    }

    private func todoColor(_ status: TodoStatus) -> Color {
        switch status {
        case .completed: return .piSuccess
        case .inProgress: return .piWarning
        case .pending: return .piTextSecondary
        case .deleted, .other: return .piTextSecondary
        }
    }
}

/// Presentation model for the workflow rich card. Mirrors the Web mobile renderer
/// (`_wf_rich` in `viewer/server.py`):
/// - head row: state mark + name + `done/total` (settled = completed/failed/cancelled)
///   plus tokens / cost / 5 s-bucketed elapsed;
/// - one summary row per `phaseHistory` entry, agents sliced by `after` (clamped);
/// - phase state precedence: running > failed (`failed`/`budget_exhausted`) >
///   completed (non-empty slice where every agent is settled) > pending;
/// - only the last phase or a running phase expands its agents (last 4) plus a hidden
///   count row; every other phase stays collapsed to its summary row.
struct WorkflowTree {
    static let settledStates: Set<String> = ["completed", "failed", "cancelled"]
    static let failedStates: Set<String> = ["failed", "budget_exhausted"]
    static let expandedAgentLimit = 4

    struct Phase: Identifiable {
        let index: Int
        let name: String
        let state: String
        let doneAgents: Int
        let totalAgents: Int
        let tokens: Int
        let cost: Double
        let isLast: Bool
        /// Expanded agents (last `expandedAgentLimit` of the slice), empty when collapsed.
        let agents: [WorkflowAgent]
        let hiddenAgents: Int

        var id: Int { index }
    }

    let name: String
    let state: String
    let doneAgents: Int
    let totalAgents: Int
    let tokens: Int
    let cost: Double
    let ms: Int
    let phases: [Phase]

    init(workflow: WorkflowCard) {
        let allAgents = workflow.agents
        let total = allAgents.count
        self.name = workflow.name
        self.state = workflow.state
        self.doneAgents = allAgents.filter { Self.settledStates.contains($0.state) }.count
        self.totalAgents = total
        self.tokens = workflow.tokens
        self.cost = workflow.cost
        self.ms = workflow.ms

        var history = workflow.history.filter {
            !$0.phase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if history.isEmpty {
            let trimmedPhase = workflow.phase.trimmingCharacters(in: .whitespacesAndNewlines)
            history = [WorkflowPhase(phase: trimmedPhase.isEmpty ? workflow.name : trimmedPhase, after: 0)]
        }

        var built: [Phase] = []
        for (i, entry) in history.enumerated() {
            let start = min(max(0, entry.after), total)
            let nextAfter = i + 1 < history.count ? history[i + 1].after : total
            let end = min(max(start, nextAfter), total)
            let slice = Array(allAgents[start..<end])

            let phaseState: String
            if slice.contains(where: { $0.state == "running" }) {
                phaseState = "running"
            } else if slice.contains(where: { Self.failedStates.contains($0.state) }) {
                phaseState = "failed"
            } else if !slice.isEmpty && slice.allSatisfy({ Self.settledStates.contains($0.state) }) {
                phaseState = "completed"
            } else {
                phaseState = "pending"
            }

            let isLast = i == history.count - 1
            // Web expands the last phase or any running phase; the rest stay collapsed.
            let expand = (isLast || phaseState == "running") && !slice.isEmpty
            let shown = expand ? Array(slice.suffix(Self.expandedAgentLimit)) : []
            let hidden = expand ? max(0, slice.count - shown.count) : 0
            let tokens = slice.reduce(0) { $0 + max(0, $1.tokens) }
            let cost = slice.reduce(0.0) { running, agent in
                running + (agent.cost.isFinite ? max(0, agent.cost) : 0)
            }

            built.append(Phase(
                index: i,
                name: entry.phase,
                state: phaseState,
                doneAgents: slice.filter { Self.settledStates.contains($0.state) }.count,
                totalAgents: slice.count,
                tokens: tokens,
                cost: cost,
                isLast: isLast,
                agents: shown,
                hiddenAgents: hidden
            ))
        }
        self.phases = built
    }
}

/// `_wf_mark` in the Web renderer: running is the 3x3 dot matrix, the rest are glyphs.
enum WorkflowMarkKind: Equatable {
    case running
    case completed
    case failed
    case pending

    init(state: String) {
        switch state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "running": self = .running
        case "completed": self = .completed
        case "failed", "budget_exhausted": self = .failed
        default: self = .pending
        }
    }

    var glyph: String {
        switch self {
        case .completed: return "✓"
        case .failed: return "✗"
        case .pending: return "·"
        case .running: return ""
        }
    }

    var isDotMatrix: Bool { self == .running }

    var localizationKey: String {
        switch self {
        case .running: return "cards.running"
        case .completed: return "cards.workflow.completed"
        case .failed: return "cards.workflow.failed"
        case .pending: return "cards.workflow.pending"
        }
    }
}

enum WorkflowCardFormatting {
    static func stats(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func tokens(_ value: Int) -> String {
        UsageFormatting.tokens(value)
    }

    static func cost(_ value: Double) -> String {
        UsageFormatting.cost(value)
    }

    /// Web `_wf_elapsed`: `MM:SS`, floored to the second only. Settled/failed/pending
    /// durations keep their raw value so a completed 7.3 s run reads `00:07` like Web.
    static func elapsed(milliseconds: Int) -> String {
        TimeFormatting.elapsed(milliseconds: milliseconds)
    }

    /// Running durations use the same 5 s bucket as the Web bridge (`_WF_TICK_MS`):
    /// `_wf_agents` floors `now - startedAt` to 5 s so the digest stays stable between
    /// ticks. Only the running state is bucketed.
    static func runningElapsed(milliseconds: Int) -> String {
        elapsed(milliseconds: TimeFormatting.floorToRunningBucket(milliseconds: milliseconds))
    }

    static func elapsed(milliseconds: Int, state: String) -> String {
        WorkflowMarkKind(state: state) == .running
            ? runningElapsed(milliseconds: milliseconds)
            : elapsed(milliseconds: milliseconds)
    }

    static func headStats(_ tree: WorkflowTree) -> String {
        stats([
            tokens(tree.tokens),
            cost(tree.cost),
            elapsed(milliseconds: tree.ms, state: tree.state),
        ])
    }

    static func phaseStats(tokens: Int, cost: Double) -> String {
        stats([self.tokens(tokens), self.cost(cost)])
    }

    static func agentStats(_ agent: WorkflowAgent) -> String {
        stats([
            AppFormatting.modelShortName(agent.model),
            tokens(agent.tokens),
            cost(agent.cost),
            elapsed(milliseconds: agent.ms, state: agent.state),
        ])
    }
}

struct WorkflowsCardView: View {
    let workflows: [WorkflowCard]

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.piReduceMotion) private var reduceMotion

    var body: some View {
        InfoCard(
            title: settings.t("cards.workflow"),
            icon: "flowchart",
            trailingText: "\(workflows.count)",
            cardID: "card.workflows"
        ) {
            if !reduceMotion && hasRunningMark {
                // One 20 fps timeline drives every dot-matrix mark of the card, so a card
                // with several running rows still only owns a single display link.
                TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: false)) { context in
                    content(phase: WorkflowDotMatrixMark.scanPhase(context.date))
                }
            } else {
                content(phase: 0)
            }
        }
    }

    private var hasRunningMark: Bool {
        workflows.contains { workflow in
            WorkflowMarkKind(state: workflow.state) == .running
                || workflow.agents.contains { WorkflowMarkKind(state: $0.state) == .running }
        }
    }

    private func content(phase: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(workflows.enumerated()), id: \.offset) { item in
                WorkflowTreeView(workflow: item.element, index: item.offset)
            }
        }
        .environment(\.workflowScanPhase, phase)
    }
}

/// Web-mobile phase tree (`_wf_rich`): head row + one summary row per phase, with the
/// current/last running phase expanding its last 4 agents and a hidden-agent count.
private struct WorkflowTreeView: View {
    let workflow: WorkflowCard
    let index: Int

    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        let tree = WorkflowTree(workflow: workflow)
        VStack(alignment: .leading, spacing: 2) {
            WorkflowTreeRow(
                identifier: "workflow.\(index).head",
                prefix: "",
                markState: tree.state,
                title: headTitle(tree),
                stats: WorkflowCardFormatting.headStats(tree),
                isHead: true
            )
            ForEach(tree.phases) { phase in
                WorkflowTreeRow(
                    identifier: "workflow.\(index).phase.\(phase.index)",
                    prefix: phase.isLast ? "╰─ " : "├─ ",
                    markState: phase.state,
                    title: "\(phase.name) · \(phase.doneAgents)/\(phase.totalAgents)",
                    stats: WorkflowCardFormatting.phaseStats(tokens: phase.tokens, cost: phase.cost),
                    isHead: false
                )
                ForEach(Array(phase.agents.enumerated()), id: \.offset) { item in
                    WorkflowTreeRow(
                        identifier: "workflow.\(index).phase.\(phase.index).agent.\(item.offset)",
                        prefix: agentPrefix(phase: phase, isLastAgent: item.offset == phase.agents.count - 1),
                        markState: item.element.state,
                        title: item.element.label.isEmpty ? "—" : item.element.label,
                        stats: WorkflowCardFormatting.agentStats(item.element),
                        isHead: false
                    )
                }
                if phase.hiddenAgents > 0 {
                    WorkflowMoreRow(
                        identifier: "workflow.\(index).phase.\(phase.index).more",
                        prefix: phase.isLast ? "   " : "  │",
                        text: String(format: settings.t("cards.workflow.moreAgents"), phase.hiddenAgents)
                    )
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workflow.\(index)")
    }

    private func headTitle(_ tree: WorkflowTree) -> String {
        let name = tree.name.isEmpty ? settings.t("cards.workflow") : tree.name
        return "\(name) · \(tree.doneAgents)/\(tree.totalAgents)"
    }

    private func agentPrefix(phase: WorkflowTree.Phase, isLastAgent: Bool) -> String {
        let stem = phase.isLast ? "   " : "  │"
        let branch = isLastAgent ? "└─" : "├─"
        return "\(stem) \(branch) "
    }
}

private struct WorkflowTreeRow: View {
    let identifier: String
    let prefix: String
    let markState: String
    let title: String
    let stats: String
    let isHead: Bool

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        let kind = WorkflowMarkKind(state: markState)
        HStack(alignment: .center, spacing: 4) {
            if !prefix.isEmpty {
                Text(prefix)
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            WorkflowMarkView(
                kind: kind,
                label: settings.t(kind.localizationKey),
                identifier: "\(identifier).mark",
                scale: scale
            )
            Text(title)
                .font(piFont(isHead ? 12 : 11, weight: isHead ? .semibold : .regular, design: .monospaced, scale: scale))
                .foregroundStyle(isHead ? Color.primary : Color.primary.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityIdentifier("\(identifier).title")
            Spacer(minLength: 4)
            if !stats.isEmpty {
                Text(stats)
                    .font(piFont(isHead ? 11 : 10.5, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .accessibilityIdentifier("\(identifier).stats")
            }
        }
        .frame(minHeight: 20, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

private struct WorkflowMoreRow: View {
    let identifier: String
    let prefix: String
    let text: String

    @Environment(\.appScale) private var scale

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            if !prefix.isEmpty {
                Text(prefix)
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(piFont(11, design: .monospaced, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .lineLimit(1)
                .accessibilityIdentifier(identifier)
        }
        .frame(minHeight: 18, alignment: .leading)
    }
}

private struct WorkflowMarkView: View {
    let kind: WorkflowMarkKind
    let label: String
    let identifier: String
    let scale: CGFloat

    var body: some View {
        if kind.isDotMatrix {
            WorkflowDotMatrixMark(label: label, identifier: "\(identifier).dots", scale: scale)
        } else {
            Text(kind.glyph)
                .font(piFont(11, weight: .semibold, design: .monospaced, scale: scale))
                .foregroundStyle(color)
                .accessibilityLabel(Text(label))
                .accessibilityIdentifier("\(identifier).glyph")
        }
    }

    private var color: Color {
        switch kind {
        case .completed: return .piSuccess
        case .failed: return .piDanger
        case .pending: return .piTextSecondary
        case .running: return .accentColor
        }
    }
}

/// Scan progress handed down from `WorkflowsCardView`'s single timeline (0 when the
/// card is static: no running workflow, or Reduce Motion enabled).
private struct WorkflowScanPhaseKey: EnvironmentKey {
    static let defaultValue: Double = 0
}

extension EnvironmentValues {
    fileprivate var workflowScanPhase: Double {
        get { self[WorkflowScanPhaseKey.self] }
        set { self[WorkflowScanPhaseKey.self] = newValue }
    }
}

/// 3x3 LED dot matrix used for workflow "running" marks. Mirrors the Web mobile
/// `.wf-dots` (3px pitch dots with a bright column scanning left→right every 1.2 s);
/// with Reduce Motion the scan is frozen on a static frame.
private struct WorkflowDotMatrixMark: View {
    let label: String
    let identifier: String
    let scale: CGFloat

    @Environment(\.workflowScanPhase) private var scanPhase
    @Environment(\.piReduceMotion) private var reduceMotion

    private static let columns = 3
    private static let rows = 3
    private static let pitch: CGFloat = 3
    private static let dot: CGFloat = 2
    static let scanPeriod: TimeInterval = 1.2

    var body: some View {
        let side = Self.pitch * CGFloat(Self.columns) * scale
        grid(phase: reduceMotion ? 0 : scanPhase)
            .frame(width: side, height: side)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(label))
            .accessibilityIdentifier(identifier)
    }

    private func grid(phase: Double) -> some View {
        Canvas { context, _ in
            // The highlight sweeps one full width per cycle and wraps modulo the
            // matrix width so the last frame flows into the first (Web `.wf-dots`
            // mask repeats every 9px, so its 9px→0px loop is seamless too).
            let center = phase * Double(Self.columns)
            let width = Double(Self.columns)
            for row in 0..<Self.rows {
                for column in 0..<Self.columns {
                    let raw = abs(Double(column) - center)
                    let distance = min(raw, width - raw)
                    let intensity = max(0.2, 1.0 - distance * 0.4)
                    let rect = CGRect(
                        x: CGFloat(column) * Self.pitch * scale,
                        y: CGFloat(row) * Self.pitch * scale,
                        width: Self.dot * scale,
                        height: Self.dot * scale
                    )
                    context.fill(
                        Path(ellipseIn: rect),
                        with: .color(Color.accentColor.opacity(intensity))
                    )
                }
            }
        }
    }

    static func scanPhase(_ date: Date) -> Double {
        let elapsed = date.timeIntervalSinceReferenceDate
            .truncatingRemainder(dividingBy: scanPeriod)
        return max(0, elapsed / scanPeriod)
    }
}

enum CardRowMark: Equatable {
    case running
    case completed
    case failed
    case killed
    case stopped
    case paused
    case pending
    case unknown

    var isDotMatrix: Bool { self == .running }

    var glyph: String {
        switch self {
        case .running: return ""
        case .completed: return "✓"
        case .failed: return "✗"
        case .killed, .stopped: return "■"
        case .paused: return "‖"
        case .pending: return "·"
        case .unknown: return "?"
        }
    }

    var labelKey: String {
        switch self {
        case .running: return "cards.running"
        case .completed: return "cards.workflow.completed"
        case .failed: return "cards.workflow.failed"
        case .killed: return "cards.killed"
        case .stopped: return "cards.stopped"
        case .paused: return "cards.paused"
        case .pending: return "cards.workflow.pending"
        case .unknown: return "cards.state"
        }
    }

    var color: Color {
        switch self {
        case .running: return .accentColor
        case .completed: return .piSuccess
        case .failed: return .piDanger
        case .killed: return .piDanger
        case .stopped: return .piDanger
        case .paused: return .piWarning
        case .pending: return .piTextSecondary
        case .unknown: return .piTextSecondary
        }
    }

    static func background(_ status: String) -> CardRowMark {
        switch status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "running": return .running
        case "completed", "complete", "done": return .completed
        case "failed", "error": return .failed
        case "killed": return .killed
        default: return .unknown
        }
    }

    static func subagent(_ state: String) -> CardRowMark {
        switch state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "running", "queued", "blocked", "starting", "pending": return .running
        case "completed", "complete", "done": return .completed
        case "failed", "error": return .failed
        case "stopped": return .stopped
        case "paused": return .paused
        default: return .pending
        }
    }
}

private struct CardMarkView: View {
    let mark: CardRowMark
    let identifier: String
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        let label = settings.t(mark.labelKey)
        if mark.isDotMatrix {
            WorkflowDotMatrixMark(label: label, identifier: "\(identifier).dots", scale: scale)
        } else {
            Text(mark.glyph)
                .font(piFont(11, weight: .semibold, design: .monospaced, scale: scale))
                .foregroundStyle(mark.color)
                .accessibilityLabel(Text(label))
                .accessibilityIdentifier("\(identifier).glyph")
        }
    }
}

/// Presentation sorted/folded like the Web mobile `bg_html` renderer: running first
/// (newest start first), then terminal tasks by end/start time, max 6 rows.
struct BackgroundTasksPresentation {
    let shown: [PiKit.BackgroundTask]
    let hidden: Int
    let activeCount: Int
    let total: Int

    init(_ tasks: [PiKit.BackgroundTask]) {
        let sorted = tasks.enumerated().sorted { lhs, rhs in
            let left = lhs.element
            let right = rhs.element
            if left.isRunning != right.isRunning { return left.isRunning }
            let leftTime = left.isRunning ? left.startTime : (left.endTime > 0 ? left.endTime : left.startTime)
            let rightTime = right.isRunning ? right.startTime : (right.endTime > 0 ? right.endTime : right.startTime)
            if leftTime != rightTime { return leftTime > rightTime }
            return lhs.offset < rhs.offset
        }.map(\.element)
        self.total = sorted.count
        self.activeCount = sorted.filter { $0.isRunning }.count
        self.shown = Array(sorted.prefix(6))
        self.hidden = max(0, sorted.count - 6)
    }

    static func durationMilliseconds(_ task: PiKit.BackgroundTask, nowMs: Int) -> Int {
        if task.isRunning {
            guard task.startTime > 0 else { return 0 }
            return TimeFormatting.floorToRunningBucket(milliseconds: max(0, nowMs - task.startTime))
        }
        if task.endTime > 0, task.startTime > 0, task.endTime > task.startTime {
            return task.endTime - task.startTime
        }
        return 0
    }

    static func durationText(_ task: PiKit.BackgroundTask, nowMs: Int) -> String {
        let ms = durationMilliseconds(task, nowMs: nowMs)
        guard ms > 0 else { return "" }
        return TimeFormatting.elapsed(milliseconds: ms)
    }

    static func title(_ task: PiKit.BackgroundTask) -> String {
        let name = task.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = task.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return id }
        if id.isEmpty { return name }
        return "\(name) (\(id))"
    }
}

/// Presentation sorted/folded like Web `subagents_html`: active first (newest start
/// first), then terminal runs by end/start time, max 6 rows, task clipped to 80 chars.
struct SubagentsPresentation {
    let shown: [SubagentRun]
    let hidden: Int
    let activeCount: Int
    let total: Int

    init(_ runs: [SubagentRun]) {
        let sorted = runs.enumerated().sorted { lhs, rhs in
            let left = lhs.element
            let right = rhs.element
            if left.active != right.active { return left.active }
            let leftTime = left.endTime ?? left.startTime ?? 0
            let rightTime = right.endTime ?? right.startTime ?? 0
            if leftTime != rightTime { return leftTime > rightTime }
            return lhs.offset < rhs.offset
        }.map(\.element)
        self.total = sorted.count
        self.activeCount = sorted.filter { $0.active }.count
        self.shown = Array(sorted.prefix(6))
        self.hidden = max(0, sorted.count - 6)
    }

    static func durationMilliseconds(_ run: SubagentRun, nowMs: Int) -> Int {
        if run.active {
            if let start = run.startTime, start > 0 {
                return TimeFormatting.floorToRunningBucket(milliseconds: max(0, nowMs - start))
            }
            return TimeFormatting.floorToRunningBucket(milliseconds: run.ms)
        }
        return max(0, run.ms)
    }

    @MainActor static func metaBits(_ run: SubagentRun, nowMs: Int, settings: AppSettings) -> [String] {
        var parts: [String] = []
        let task = run.task.trimmingCharacters(in: .whitespacesAndNewlines)
        if !task.isEmpty {
            parts.append(task.count > 80 ? String(task.prefix(80)) : task)
        }
        if run.stepCount > 1 {
            parts.append(String(format: settings.t("cards.steps"), run.step, run.stepCount))
        }
        if run.tokens > 0 { parts.append(UsageFormatting.tokens(run.tokens)) }
        if run.cost > 0 { parts.append(UsageFormatting.cost(run.cost)) }
        let ms = durationMilliseconds(run, nowMs: nowMs)
        if ms > 0 { parts.append(TimeFormatting.elapsed(milliseconds: ms)) }
        if run.turns > 0 || run.tools > 0 {
            parts.append(String(format: settings.t("cards.turnsTools"), run.turns, run.tools))
        }
        return parts
    }
}

struct SubagentsCardView: View {
    let subagents: [SubagentRun]

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.piReduceMotion) private var reduceMotion

    var body: some View {
        let presentation = SubagentsPresentation(subagents)
        if presentation.activeCount > 0 && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: false)) { context in
                content(
                    presentation,
                    nowMs: Int(context.date.timeIntervalSince1970 * 1000),
                    phase: WorkflowDotMatrixMark.scanPhase(context.date)
                )
            }
        } else if presentation.activeCount > 0 {
            TimelineView(.periodic(from: .now, by: 5)) { context in
                content(
                    presentation,
                    nowMs: Int(context.date.timeIntervalSince1970 * 1000),
                    phase: 0
                )
            }
        } else {
            content(presentation, nowMs: AppFormatting.nowMilliseconds(), phase: 0)
        }
    }

    private func content(
        _ presentation: SubagentsPresentation,
        nowMs: Int,
        phase: Double
    ) -> some View {
        InfoCard(
            title: String(format: settings.t("cards.subagents.head"), presentation.activeCount, presentation.total),
            icon: "person.2.fill",
            titleID: "cards.subagents.header",
            cardID: "card.subagents"
        ) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(presentation.shown.enumerated()), id: \.offset) { item in
                    subagentRow(item.element, index: item.offset, nowMs: nowMs)
                }
                if presentation.hidden > 0 {
                    Text(String(format: settings.t("cards.more"), presentation.hidden))
                        .font(.caption2)
                        .foregroundStyle(Color.piTextSecondary)
                        .accessibilityIdentifier("cards.subagents.more")
                }
            }
            .environment(\.workflowScanPhase, phase)
        }
    }

    private func subagentRow(_ run: SubagentRun, index: Int, nowMs: Int) -> some View {
        let mark = run.active ? CardRowMark.running : CardRowMark.subagent(run.state)
        let meta = SubagentsPresentation.metaBits(run, nowMs: nowMs, settings: settings)
        let agentName = run.agent.isEmpty ? (run.id ?? settings.t("cards.subagents")) : run.agent
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                CardMarkView(mark: mark, identifier: "subagent.\(index)", scale: scale)
                Text(agentName)
                    .font(piFont(13, weight: .semibold, scale: scale))
                    .lineLimit(1)
                    .accessibilityIdentifier("subagent.\(index).name")
                if !run.state.isEmpty {
                    StatusBadge(text: run.state, color: run.active ? .orange : stateColor(run.state))
                        .accessibilityIdentifier("subagent.\(index).state")
                }
                Spacer(minLength: 0)
            }
            if !meta.isEmpty {
                Text(meta.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(2)
                    .accessibilityIdentifier("subagent.\(index).meta")
            }
            if !run.lastTool.isEmpty {
                Text("↳ \(run.lastTool)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("subagent.\(index).tool")
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("subagent.row.\(index)")
    }
}

struct BackgroundCardView: View {
    let tasks: [PiKit.BackgroundTask]
    let canKill: Bool
    let isBusy: Bool
    let onKill: (String) -> Void
    let onLog: (String) -> Void

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var app: AppModel
    @Environment(\.appScale) private var scale
    @Environment(\.piReduceMotion) private var reduceMotion

    var body: some View {
        let presentation = BackgroundTasksPresentation(tasks)
        if presentation.activeCount > 0 && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: false)) { context in
                content(
                    presentation,
                    nowMs: Int(context.date.timeIntervalSince1970 * 1000),
                    phase: WorkflowDotMatrixMark.scanPhase(context.date)
                )
            }
        } else if presentation.activeCount > 0 {
            TimelineView(.periodic(from: .now, by: 5)) { context in
                content(
                    presentation,
                    nowMs: Int(context.date.timeIntervalSince1970 * 1000),
                    phase: 0
                )
            }
        } else {
            content(presentation, nowMs: AppFormatting.nowMilliseconds(), phase: 0)
        }
    }

    private func content(
        _ presentation: BackgroundTasksPresentation,
        nowMs: Int,
        phase: Double
    ) -> some View {
        InfoCard(
            title: String(format: settings.t("cards.bg.head"), presentation.activeCount, presentation.total),
            icon: "gearshape.2.fill",
            titleID: "cards.bg.header",
            cardID: "card.bg"
        ) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(presentation.shown.enumerated()), id: \.offset) { item in
                    taskRow(item.element, index: item.offset, nowMs: nowMs)
                }
                if presentation.hidden > 0 {
                    Text(String(format: settings.t("cards.more"), presentation.hidden))
                        .font(.caption2)
                        .foregroundStyle(Color.piTextSecondary)
                        .accessibilityIdentifier("cards.bg.more")
                }
            }
            .environment(\.workflowScanPhase, phase)
        }
    }

    private func taskRow(_ task: PiKit.BackgroundTask, index: Int, nowMs: Int) -> some View {
        let mark = task.isRunning ? CardRowMark.running : CardRowMark.background(task.status)
        let duration = BackgroundTasksPresentation.durationText(task, nowMs: nowMs)
        let title = BackgroundTasksPresentation.title(task)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                CardMarkView(mark: mark, identifier: "bg.task.\(index)", scale: scale)
                Text(title)
                    .font(piFont(13, weight: .semibold, scale: scale))
                    .lineLimit(1)
                    .accessibilityIdentifier("bg.task.\(index).title")
                if !task.status.isEmpty {
                    StatusBadge(text: task.status, color: task.isRunning ? .piWarning : stateColor(task.status))
                        .accessibilityIdentifier("bg.task.\(index).state")
                }
                if let exit = task.exitCode {
                    Text(String(format: settings.t("cards.exit"), exit))
                        .font(.caption2)
                        .foregroundStyle(exit == 0 ? Color.piTextSecondary : Color.piDanger)
                        .accessibilityIdentifier("bg.task.\(index).exit")
                }
                Spacer(minLength: 0)
                if !duration.isEmpty {
                    Text("· \(duration)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.piTextSecondary)
                        .accessibilityIdentifier("bg.task.\(index).duration")
                }
                if !task.id.isEmpty {
                    Button {
                        PlatformHaptics.play(.light, tag: "bg.log")
                        onLog(task.id)
                    } label: {
                        Text(settings.t("cards.bg.log"))
                            .font(.caption.weight(.medium))
                            .frame(minHeight: 44)
                            .padding(.horizontal, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel(settings.t("cards.bg.log"))
                    .accessibilityHint(settings.t("a11y.cards.bg.log.hint"))
                    .accessibilityIdentifier("bg.log.\(task.id)")
                }
                if canKill && task.isRunning {
                    Button {
                        PlatformHaptics.play(.warning, tag: "bg.kill")
                        onKill(task.id)
                    } label: {
                        Image(systemName: "xmark.octagon")
                            .foregroundStyle(Color.piDanger)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy || app.isReadOnly)
                    .accessibilityLabel(settings.t("cards.kill"))
                    .accessibilityHint(settings.t("a11y.cards.kill.hint"))
                    .accessibilityIdentifier("bg.kill.\(task.id)")
                }
            }
            if !task.error.isEmpty {
                Text(task.error)
                    .font(.caption)
                    .foregroundStyle(Color.piDanger)
                    .lineLimit(2)
                    .accessibilityIdentifier("bg.task.\(index).error")
            }
            if !task.outputPath.isEmpty {
                Text(task.outputPath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("bg.task.\(index).output")
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bg.task.row.\(index)")
    }
}

struct BgLogSheet: View {
    let sessionId: String
    let logTask: PiKit.BackgroundTask
    let api: APIClient

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appScale) private var scale

    @State private var logText: String?
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var copied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Divider()
                logContent
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("bglog.sheet")
            .background(Color.piBackground.ignoresSafeArea())
            .navigationTitle(settings.t("bglog.title"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(settings.t("bglog.close")) { dismiss() }
                        .accessibilityIdentifier("bglog.close")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        copyLog()
                    } label: {
                        Label(
                            copied ? settings.t("common.copied") : settings.t("common.copy"),
                            systemImage: copied ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .disabled((logText ?? "").isEmpty)
                    .accessibilityLabel(settings.t("common.copy"))
                    .accessibilityIdentifier("bglog.copy")
                }
            }
        }
        .task(id: logTask.id) { await load() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.text")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(logTask.name.isEmpty ? logTask.id : logTask.name)
                    .font(piFont(14, weight: .semibold, scale: scale))
                    .lineLimit(1)
                if !logTask.outputPath.isEmpty {
                    Text(logTask.outputPath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            if isLoading {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var logContent: some View {
        if isLoading && logText == nil {
            LoadingStateView(text: settings.t("bglog.loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, logText == nil {
            ErrorStateView(
                message: errorMessage,
                retryTitle: settings.t("common.retry")
            ) {
                Task { await load() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let logText, !logText.isEmpty {
            ScrollView([.vertical, .horizontal]) {
                Text(logText)
                    .font(.system(size: 12 * scale, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("bglog.text")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyStateView(
                icon: "doc.text",
                title: settings.t("bglog.empty.title"),
                message: settings.t("bglog.empty.message")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let log = try await api.bgLog(sessionId: sessionId, id: logTask.id, max: 32000)
            let message = log.msg.trimmingCharacters(in: .whitespacesAndNewlines)
            if log.ok || (!log.text.isEmpty && message.isEmpty) {
                logText = log.text
                errorMessage = nil
            } else {
                errorMessage = message.isEmpty ? settings.t("bglog.error") : message
            }
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            errorMessage = APIErrorMessage.describe(error, settings: settings)
        }
    }

    private func copyLog() {
        guard let logText, !logText.isEmpty else { return }
        PlatformPasteboard.copy(logText)
        PlatformHaptics.play(.light, tag: "copy")
        copied = true
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = false
        }
    }
}

func stateColor(_ state: String) -> Color {
    switch state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "completed", "complete", "done", "settled", "success", "succeeded", "ok":
        return .piSuccess
    case "failed", "error", "stopped", "killed":
        return .piDanger
    case "running", "active", "in_progress", "in-progress", "queued", "pending", "starting", "blocked":
        return .piWarning
    default:
        return .piTextSecondary
    }
}
