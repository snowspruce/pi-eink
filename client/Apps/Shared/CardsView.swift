import SwiftUI
import PiKit

// MARK: - Busy indicator

struct BusyIndicator: View {
    let busy: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(primaryText)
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
                .foregroundStyle(.secondary)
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
                    .foregroundStyle(.orange)
                Text(settings.t("approval.title"))
                    .font(piFont(14, weight: .semibold, scale: scale))
                Spacer(minLength: 0)
                if let timeout = card.timeoutMs, timeout > 0 {
                    Text(String(format: settings.t("approval.timeout"), timeout / 1000))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if !card.reason.isEmpty {
                Text(card.reason)
                    .font(piFont(13, scale: scale))
                    .foregroundStyle(.secondary)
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
                Button(action: onApprove) {
                    Label(settings.t("approval.approve"), systemImage: "checkmark.circle.fill")
                        .font(piFont(14, weight: .semibold, scale: scale))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(isBusy || app.isReadOnly)
                .accessibilityLabel(settings.t("approval.approve"))
                .accessibilityIdentifier("approval.approve")

                Button(action: onDeny) {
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
                .stroke(Color.orange.opacity(0.5), lineWidth: 1)
        )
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
                    .foregroundStyle(.orange)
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
                    .foregroundStyle(.red)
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

                Button(action: onCancel) {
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
                .stroke(Color.orange.opacity(0.45), lineWidth: 1)
        )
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
            return
        }
        showValidation = false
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
                    .foregroundStyle(.secondary)
            }
            Text(question.question.isEmpty ? "?" : question.question)
                .font(piFont(14, weight: .medium, scale: scale))
                .fixedSize(horizontal: false, vertical: true)
            if question.multiSelect {
                Text(settings.t("ask.multiHint"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(question.options.enumerated()), id: \.offset) { item in
                optionRow(optionIndex: item.offset, option: item.element)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(settings.t("ask.custom"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                            .foregroundStyle(.secondary)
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
        .accessibilityLabel(option.label)
        .accessibilityIdentifier("ask.option.\(questionIndex).\(optionIndex)")
        .accessibilityAddTraits(selected ? AccessibilityTraits.isSelected : AccessibilityTraits())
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
    private let content: Content

    init(title: String, icon: String, trailingText: String = "", @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.trailingText = trailingText
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if !trailingText.isEmpty {
                    Text(trailingText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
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
                trailingText: "\(items.filter { $0.isCompleted }.count)/\(items.count)"
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(items.prefix(12).enumerated()), id: \.offset) { item in
                        todoRow(item.element)
                    }
                    if items.count > 12 {
                        Text(String(format: settings.t("common.more"), items.count - 12))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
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
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Text(String(format: settings.t("cards.id"), todo.id))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .frame(minHeight: 24)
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
        case .completed: return .green
        case .inProgress: return .orange
        case .pending: return .secondary
        case .deleted, .other: return .secondary
        }
    }
}

struct WorkflowsCardView: View {
    let workflows: [WorkflowCard]

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        InfoCard(
            title: settings.t("cards.workflow"),
            icon: "flowchart",
            trailingText: "\(workflows.count)"
        ) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(workflows.prefix(3).enumerated()), id: \.offset) { item in
                    workflowRow(item.element)
                }
                if workflows.count > 3 {
                    Text(String(format: settings.t("common.more"), workflows.count - 3))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func workflowRow(_ workflow: WorkflowCard) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(stateColor(workflow.state))
                    .frame(width: 6, height: 6)
                Text(workflow.name.isEmpty ? settings.t("cards.workflow") : workflow.name)
                    .font(piFont(13, weight: .semibold, scale: scale))
                    .lineLimit(1)
                if !workflow.phase.isEmpty {
                    Text("\(settings.t("cards.phase")) \(workflow.phase)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if !workflow.state.isEmpty {
                    StatusBadge(text: workflow.state, color: stateColor(workflow.state))
                }
            }
            if !phasePath(workflow).isEmpty {
                Text(phasePath(workflow))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if !totalsText(workflow).isEmpty {
                Text(totalsText(workflow))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            ForEach(Array(workflow.agents.prefix(4).enumerated()), id: \.offset) { item in
                agentRow(item.element)
            }
            if workflow.agents.count > 4 {
                Text(String(format: settings.t("common.more"), workflow.agents.count - 4))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func agentRow(_ agent: WorkflowAgent) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "cpu")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
            Text(agent.label.isEmpty ? "—" : agent.label)
                .font(piFont(12, scale: scale))
                .lineLimit(1)
            if !agent.state.isEmpty {
                Text(agent.state)
                    .font(.caption2)
                    .foregroundStyle(stateColor(agent.state))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(agentMeta(agent))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func agentMeta(_ agent: WorkflowAgent) -> String {
        var parts: [String] = []
        let model = AppFormatting.modelShortName(agent.model)
        if !model.isEmpty { parts.append(model) }
        if agent.tokens > 0 { parts.append(UsageFormatting.tokens(agent.tokens)) }
        if agent.cost > 0 { parts.append(UsageFormatting.cost(agent.cost)) }
        if agent.ms > 0 {
            parts.append(TimeFormatting.elapsed(milliseconds: TimeFormatting.floorToRunningBucket(milliseconds: agent.ms)))
        }
        return parts.joined(separator: " · ")
    }

    private func phasePath(_ workflow: WorkflowCard) -> String {
        workflow.history.map(\.phase).filter { !$0.isEmpty }.joined(separator: " → ")
    }

    private func totalsText(_ workflow: WorkflowCard) -> String {
        var parts: [String] = []
        if workflow.tokens > 0 { parts.append("\(UsageFormatting.tokens(workflow.tokens)) \(settings.t("cards.tokens"))") }
        if workflow.cost > 0 { parts.append(UsageFormatting.cost(workflow.cost)) }
        if workflow.ms > 0 {
            parts.append(
                "\(settings.t("cards.duration")) \(TimeFormatting.elapsed(milliseconds: TimeFormatting.floorToRunningBucket(milliseconds: workflow.ms)))"
            )
        }
        return parts.joined(separator: " · ")
    }
}

struct SubagentsCardView: View {
    let subagents: [SubagentRun]

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            content(nowMs: Int(context.date.timeIntervalSince1970 * 1000))
        }
    }

    private func content(nowMs: Int) -> some View {
        InfoCard(
            title: settings.t("cards.subagents"),
            icon: "person.2.fill",
            trailingText: "\(subagents.count)"
        ) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(subagents.prefix(6).enumerated()), id: \.offset) { item in
                    subagentRow(item.element, nowMs: nowMs)
                }
                if subagents.count > 6 {
                    Text(String(format: settings.t("common.more"), subagents.count - 6))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func subagentRow(_ run: SubagentRun, nowMs: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle()
                    .fill(run.active ? Color.orange : stateColor(run.state))
                    .frame(width: 6, height: 6)
                Text(run.agent.isEmpty ? (run.id ?? settings.t("cards.subagents")) : run.agent)
                    .font(piFont(13, weight: .semibold, scale: scale))
                    .lineLimit(1)
                if !run.state.isEmpty {
                    StatusBadge(text: run.state, color: run.active ? .orange : stateColor(run.state))
                }
                Spacer(minLength: 0)
                Text(
                    AppFormatting.durationText(
                        ms: run.ms,
                        startTime: run.startTime,
                        endTime: run.endTime,
                        running: run.active,
                        nowMilliseconds: nowMs
                    )
                )
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
            }
            if !run.task.isEmpty {
                Text(run.task)
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if !subagentMeta(run).isEmpty {
                Text(subagentMeta(run))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    private func subagentMeta(_ run: SubagentRun) -> String {
        var parts: [String] = []
        if run.stepCount > 0 {
            parts.append(String(format: settings.t("cards.steps"), run.step, run.stepCount))
        }
        if run.tokens > 0 { parts.append(UsageFormatting.tokens(run.tokens)) }
        if run.cost > 0 { parts.append(UsageFormatting.cost(run.cost)) }
        if run.turns > 0 { parts.append(String(format: settings.t("cards.turns"), run.turns)) }
        if run.tools > 0 { parts.append(String(format: settings.t("cards.tools"), run.tools)) }
        if !run.lastTool.isEmpty { parts.append("\(settings.t("cards.lastTool")) \(run.lastTool)") }
        return parts.joined(separator: " · ")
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

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            content(nowMs: Int(context.date.timeIntervalSince1970 * 1000))
        }
    }

    private func content(nowMs: Int) -> some View {
        InfoCard(
            title: settings.t("cards.background"),
            icon: "gearshape.2.fill",
            trailingText: "\(tasks.count)"
        ) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(tasks.prefix(6).enumerated()), id: \.offset) { item in
                    taskRow(item.element, nowMs: nowMs)
                }
                if tasks.count > 6 {
                    Text(String(format: settings.t("common.more"), tasks.count - 6))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func taskRow(_ task: PiKit.BackgroundTask, nowMs: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle()
                    .fill(task.isRunning ? Color.orange : stateColor(task.status))
                    .frame(width: 6, height: 6)
                Text(task.name.isEmpty ? task.id : task.name)
                    .font(piFont(13, weight: .semibold, scale: scale))
                    .lineLimit(1)
                if !task.status.isEmpty {
                    StatusBadge(text: task.status, color: task.isRunning ? .orange : stateColor(task.status))
                }
                if let exit = task.exitCode {
                    Text(String(format: settings.t("cards.exit"), exit))
                        .font(.caption2)
                        .foregroundStyle(exit == 0 ? Color.secondary : Color.red)
                }
                Spacer(minLength: 0)
                Text(
                    AppFormatting.durationText(
                        ms: 0,
                        startTime: task.startTime,
                        endTime: task.endTime,
                        running: task.isRunning,
                        nowMilliseconds: nowMs
                    )
                )
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                if !task.id.isEmpty {
                    Button {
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
                    .accessibilityIdentifier("bg.log.\(task.id)")
                }
                if canKill && task.isRunning {
                    Button {
                        onKill(task.id)
                    } label: {
                        Image(systemName: "xmark.octagon")
                            .foregroundStyle(.red)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy || app.isReadOnly)
                    .accessibilityLabel(settings.t("cards.kill"))
                }
            }
            if !task.error.isEmpty {
                Text(task.error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
            if !task.outputPath.isEmpty {
                Text(task.outputPath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 2)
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
                        .foregroundStyle(.secondary)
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
        return .green
    case "failed", "error", "stopped", "killed":
        return .red
    case "running", "active", "in_progress", "in-progress", "queued", "pending", "starting", "blocked":
        return .orange
    default:
        return .gray
    }
}
