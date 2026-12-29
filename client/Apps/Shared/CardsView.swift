import SwiftUI
import PiKit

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
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            HStack(spacing: DSSpacing.sm) {
                DSIconView(icon: .shieldFill, size: .regular)
                    .foregroundStyle(Color.piWarning)
                Text(settings.t("approval.title"))
                    .font(piFont(14, weight: .semibold, scale: scale))
                Spacer(minLength: 0)
                if let timeout = card.timeoutMs, timeout > 0 {
                    Text(String(format: settings.t("approval.timeout"), timeout / 1000))
                        .font(piFont(11, scale: scale))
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
                        .font(piFont(12.5, design: .monospaced, scale: scale))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(DSSpacing.md)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.piCodeBackground)
                .clipShape(RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
            }
            HStack(spacing: DSSpacing.md) {
                Spacer(minLength: 0)
                Button {
                    PlatformHaptics.play(.warning, tag: "approval.deny")
                    onDeny()
                } label: {
                    DSLabel(title: settings.t("approval.deny"), icon: .close)
                }
                .buttonStyle(DSQuietButtonStyle(tint: .piDanger, scale: scale, size: .compact))
                .disabled(isBusy || app.isReadOnly)
                .accessibilityLabel(settings.t("approval.deny"))
                .accessibilityIdentifier("approval.deny")

                Button {
                    PlatformHaptics.play(.medium, tag: "approval.approve")
                    onApprove()
                } label: {
                    DSLabel(title: settings.t("approval.approve"), icon: .checkmark)
                }
                .buttonStyle(DSFilledButtonStyle(
                    tint: .piSuccess,
                    onTint: .piOnSuccess,
                    scale: scale,
                    size: .compact
                ))
                .disabled(isBusy || app.isReadOnly)
                .accessibilityLabel(settings.t("approval.approve"))
                .accessibilityIdentifier("approval.approve")
            }
        }
        .padding(DSSpacing.lg)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.card)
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

// MARK: - Blocking extension UI dialog (confirm / select / input)

struct UiDialogCardView: View {
    let dialog: UiDialog
    let isBusy: Bool
    let isSubmitting: Bool
    let onRespond: (String?, Bool) -> Void

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var app: AppModel
    @Environment(\.appScale) private var scale
    @State private var inputText = ""

    private var disabled: Bool { isBusy || app.isReadOnly }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.cardInset) {
            HStack(spacing: DSSpacing.sm) {
                DSIconView(icon: .questionBubbleFill, size: .regular)
                    .foregroundStyle(Color.piWarning)
                Text(settings.t("uiDialog.title"))
                    .font(piFont(14, weight: .semibold, scale: scale))
                Spacer(minLength: 0)
                if dialog.timeoutMs > 0 {
                    Text(String(format: settings.t("uiDialog.timeout"), dialog.timeoutMs / 1000))
                        .font(piFont(11, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
            if !dialog.title.isEmpty {
                Text(dialog.title)
                    .font(piFont(15, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !dialog.message.isEmpty {
                Text(dialog.message)
                    .font(piFont(13, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if dialog.kind == "select", !dialog.options.isEmpty {
                VStack(spacing: .zero) {
                    ForEach(Array(dialog.options.enumerated()), id: \.offset) { item in
                        Button {
                            PlatformHaptics.play(.light, tag: "uidialog.option")
                            onRespond(item.element, false)
                        } label: {
                            HStack(spacing: DSSpacing.sm) {
                                Text(item.element)
                                    .font(piFont(15, weight: .medium, scale: scale))
                                    .foregroundStyle(Color.piTextPrimary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                DSIconView(icon: .chevronRight, size: .tiny)
                                    .foregroundStyle(Color.piTextSecondary)
                            }
                            .frame(minHeight: DSHitTarget.minimum)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(disabled)
                        .accessibilityIdentifier("uidialog.option.\(item.offset)")
                    }
                }
            }
            if dialog.kind == "input" {
                DSInputField(
                    text: $inputText,
                    placeholder: dialog.placeholder.isEmpty
                        ? settings.t("uiDialog.input.placeholder") : dialog.placeholder,
                    background: .piElevated,
                    identifier: "uidialog.input",
                    submitLabel: .send,
                    onSubmit: { submitInput() }
                )
            }
            HStack(spacing: DSSpacing.md) {
                Spacer(minLength: 0)
                Button {
                    PlatformHaptics.play(.light, tag: "uidialog.cancel")
                    onRespond(nil, true)
                } label: {
                    Text(settings.t("common.cancel"))
                }
                .buttonStyle(DSQuietButtonStyle(tint: .piTextSecondary, scale: scale, size: .compact))
                .disabled(disabled)
                .accessibilityLabel(settings.t("common.cancel"))
                .accessibilityIdentifier("uidialog.cancel")

                if dialog.kind == "confirm" || dialog.kind == "input" {
                    Button {
                        if dialog.kind == "confirm" {
                            PlatformHaptics.play(.medium, tag: "uidialog.confirm")
                            onRespond("1", false)
                        } else {
                            submitInput()
                        }
                    } label: {
                        HStack(spacing: DSSpacing.xs) {
                            if isSubmitting {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                            Text(isSubmitting
                                 ? settings.t("uiDialog.sending")
                                 : settings.t(dialog.kind == "confirm" ? "uiDialog.confirm" : "uiDialog.send"))
                        }
                    }
                    .buttonStyle(DSFilledButtonStyle(
                        tint: .piAccent,
                        onTint: .piOnAccent,
                        scale: scale,
                        size: .compact
                    ))
                    .disabled(disabled || (dialog.kind == "input" && trimmedInput.isEmpty))
                    .accessibilityIdentifier(dialog.kind == "confirm" ? "uidialog.confirm" : "uidialog.submit")
                }
            }
        }
        .padding(DSSpacing.lg)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.card)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(settings.t("uiDialog.title"))
        .accessibilityIdentifier("card.uiDialog")
    }

    private var trimmedInput: String {
        inputText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submitInput() {
        guard !disabled, !trimmedInput.isEmpty else { return }
        PlatformHaptics.play(.light, tag: "uidialog.submit")
        onRespond(trimmedInput, false)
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
        VStack(alignment: .leading, spacing: DSSpacing.cardInset) {
            HStack(spacing: DSSpacing.sm) {
                DSIconView(icon: .questionBubbleFill, size: .regular)
                    .foregroundStyle(Color.piWarning)
                Text(settings.t("ask.title"))
                    .font(piFont(14, weight: .semibold, scale: scale))
                if card.questions.count > 1 {
                    StatusBadge(text: "\(card.questions.count)", color: .piWarning)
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
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piDanger)
                    .accessibilityIdentifier("ask.validation")
            }

            HStack(spacing: DSSpacing.md) {
                Spacer(minLength: 0)
                Button {
                    PlatformHaptics.play(.light, tag: "ask.cancel")
                    onCancel()
                } label: {
                    Text(settings.t("ask.cancel"))
                }
                .buttonStyle(DSQuietButtonStyle(tint: .piTextSecondary, scale: scale, size: .compact))
                .disabled(isBusy || app.isReadOnly)
                .accessibilityLabel(settings.t("ask.cancel"))
                .accessibilityIdentifier("ask.cancel")

                Button {
                    attemptSubmit()
                } label: {
                    HStack(spacing: 5) {
                        if isSubmitting {
                            ProgressView()
                                .controlSize(.mini)
                        }
                        Text(isSubmitting ? settings.t("ask.submitting") : settings.t("ask.submit"))
                    }
                }
                .buttonStyle(DSFilledButtonStyle(
                    tint: .piAccent,
                    onTint: .piOnAccent,
                    scale: scale,
                    size: .compact
                ))
                .disabled(isBusy || app.isReadOnly)
                .accessibilityLabel(settings.t("ask.submit"))
                .accessibilityIdentifier("ask.submit")
            }
        }
        .padding(DSSpacing.lg)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.card)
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
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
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
                    .font(piFont(11, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
            }
            ForEach(Array(question.options.enumerated()), id: \.offset) { item in
                optionRow(optionIndex: item.offset, option: item.element)
            }
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                Text(settings.t("ask.custom"))
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                DSInputField(
                    text: $customText,
                    placeholder: settings.t("ask.custom.placeholder"),
                    background: .piElevated,
                    readOnly: app.isReadOnly,
                    identifier: "ask.text.\(questionIndex)",
                    accessibilityLabel: settings.t("ask.custom.placeholder"),
                    clearAccessibilityLabel: settings.t("common.clear")
                )
            }
        }
        .padding(DSSpacing.cardInset)
    }

    private func optionRow(optionIndex: Int, option: AskOption) -> some View {
        let selected = isSelected(optionIndex)
        return Button {
            toggle(optionIndex)
        } label: {
            HStack(alignment: .top, spacing: DSSpacing.md) {
                DSIconView(icon: iconName(selected: selected), size: .regular)
                    .foregroundStyle(selected ? Color.piAccent : Color.piTextSecondary)
                VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                    Text(option.label.isEmpty ? "—" : option.label)
                        .font(piFont(14, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .multilineTextAlignment(.leading)
                    if !option.description.isEmpty {
                        Text(option.description)
                            .font(piFont(12, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DSSpacing.md)
            .padding(.vertical, DSSpacing.xs)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(selected ? Color.piAccent.opacity(0.12) : Color.piElevated)
            .clipShape(RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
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

    private func iconName(selected: Bool) -> DSIcon {
        if question.multiSelect {
            return selected ? .checkboxSelected : .checkbox
        }
        return selected ? .radioSelected : .radio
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
    let icon: DSIcon
    let trailingText: String
    let titleID: String
    let cardID: String
    @Environment(\.appScale) private var scale
    private let content: Content

    init(
        title: String,
        icon: DSIcon,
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
        DSCard(padding: 10, cornerRadius: DSRadius.cardCompact) {
            VStack(alignment: .leading, spacing: DSSpacing.md) {
                HStack(spacing: DSSpacing.sm) {
                    DSIconView(icon: icon, size: .small)
                        .foregroundStyle(Color.piAccent)
                    titleText
                    Spacer(minLength: 0)
                    if !trailingText.isEmpty {
                        Text(trailingText)
                            .font(piFont(11, design: .monospaced, scale: scale))
                            .monospacedDigit()
                            .foregroundStyle(Color.piTextSecondary)
                    }
                }
                content
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(cardID)
    }

    @ViewBuilder
    private var titleText: some View {
        if titleID.isEmpty {
            Text(title)
                .font(piFont(12, weight: .semibold, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
        } else {
            Text(title)
                .font(piFont(12, weight: .semibold, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .accessibilityIdentifier(titleID)
        }
    }
}

struct RuntimeCardsSection: View {
    @ObservedObject var vm: SessionViewModel
    let onOpenBgLog: (PiKit.BackgroundTask) -> Void
    let onOpenSubagent: ((PiKit.SubagentRun) -> Void)?

    init(vm: SessionViewModel,
         onOpenBgLog: @escaping (PiKit.BackgroundTask) -> Void = { _ in },
         onOpenSubagent: ((PiKit.SubagentRun) -> Void)? = nil) {
        self.vm = vm
        self.onOpenBgLog = onOpenBgLog
        self.onOpenSubagent = onOpenSubagent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.cardInset) {
            if !vm.cards.todos.isEmpty {
                TodosCardView(todos: vm.cards.todos)
            }
            if !vm.cards.workflows.isEmpty {
                WorkflowsCardView(workflows: vm.cards.workflows)
            }
            if !vm.cards.subagents.isEmpty {
                SubagentsCardView(subagents: vm.cards.subagents, onOpen: onOpenSubagent)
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
                icon: .checklist,
                trailingText: "\(items.filter { $0.isCompleted }.count)/\(items.count)",
                cardID: "card.todos"
            ) {
                VStack(alignment: .leading, spacing: DSSpacing.xs) {
                    ForEach(Array(items.prefix(12).enumerated()), id: \.offset) { item in
                        todoRow(item.element)
                    }
                    if items.count > 12 {
                        Text(String(format: settings.t("common.more"), items.count - 12))
                            .font(piFont(11, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                    }
                }
            }
        }
    }

    private func todoRow(_ todo: TodoItem) -> some View {
        HStack(alignment: .top, spacing: DSSpacing.sm) {
            DSIconView(icon: todoIcon(todo.status), size: .small)
                .foregroundStyle(todoColor(todo.status))
            VStack(alignment: .leading, spacing: 1) {
                Text(todoTitle(todo))
                    .font(piFont(13, scale: scale))
                    .strikethrough(todo.isCompleted, color: Color.piTextSecondary)
                    .foregroundStyle(todo.isCompleted ? Color.piTextSecondary : Color.piTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let blocked = todo.blockedBy.first {
                    Text(String(format: settings.t("cards.blockedBy"), blocked))
                        .font(piFont(11, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
            Spacer(minLength: 0)
            Text(String(format: settings.t("cards.id"), todo.id))
                .font(piFont(11, scale: scale).monospacedDigit())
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

    private func todoIcon(_ status: TodoStatus) -> DSIcon {
        switch status {
        case .completed: return .checkmarkCircleFill
        case .inProgress: return .todoInProgress
        case .pending: return .radio
        case .deleted, .other: return .todoRemoved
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
    static let activeStates: Set<String> = ["running", "waiting_for_child", "retrying"]
    static let pausedStates: Set<String> = ["paused", "pausing"]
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
            if slice.contains(where: { Self.activeStates.contains($0.state) }) {
                phaseState = "running"
            } else if slice.contains(where: { Self.failedStates.contains($0.state) }) {
                phaseState = "failed"
            } else if slice.contains(where: { Self.pausedStates.contains($0.state) }) {
                phaseState = "paused"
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
/// `paused`/`pausing` and `awaiting_input` are still active run states from
/// pi-extensible-workflows; they must not be mislabeled as queued/pending.
enum WorkflowMarkKind: Equatable {
    case running
    case paused
    case awaitingInput
    case completed
    case failed
    case pending

    init(state: String) {
        switch state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "running", "waiting_for_child", "retrying": self = .running
        case "paused", "pausing": self = .paused
        case "awaiting_input": self = .awaitingInput
        case "completed": self = .completed
        case "failed", "budget_exhausted": self = .failed
        default: self = .pending
        }
    }

    var icon: DSIcon {
        switch self {
        case .completed: return .checkmark
        case .failed: return .close
        case .paused: return .pauseFill
        case .awaitingInput: return .questionBubbleFill
        case .pending: return .ellipsis
        case .running: return .ellipsis
        }
    }

    var isDotMatrix: Bool { self == .running }

    var localizationKey: String {
        switch self {
        case .running: return "cards.running"
        case .paused: return "cards.paused"
        case .awaitingInput: return "cards.workflow.awaitingInput"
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

    /// Web `_wf_elapsed`: `MM:SS`, floored to the second only. The workflow head uses
    /// the API's `usage.durationMs` raw, matching Web `_wf_elapsed(w["ms"])`; bucketing
    /// it again would make a running 7.5 s workflow read `00:05` instead of `00:07`.
    static func elapsed(milliseconds: Int) -> String {
        TimeFormatting.elapsed(milliseconds: milliseconds)
    }

    /// Running agent rows mirror the Web bridge (`_WF_TICK_MS`): `_wf_agents` floors
    /// `now - startedAt` to 5 s so the digest stays stable between ticks. The server
    /// already sends bucketed values; floor defensively for raw/legacy payloads.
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
            elapsed(milliseconds: tree.ms),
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
            icon: .flowchart,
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
        VStack(alignment: .leading, spacing: DSSpacing.cardInset) {
            ForEach(Array(workflows.enumerated()), id: \.offset) { item in
                WorkflowTreeView(workflow: item.element, index: item.offset)
            }
        }
        .environment(\.workflowScanPhase, phase)
    }
}

/// Web-mobile phase tree (`_wf_rich`), laid out as a flow: head row with progress bar
/// and a left→right phase flow strip, then one rail row per phase; the current/last
/// running phase expands its last 4 agents and a hidden-agent count inside a
/// `DSFlowPanel` hanging off the same rail.
private struct WorkflowTreeView: View {
    let workflow: WorkflowCard
    let index: Int

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        let tree = WorkflowTree(workflow: workflow)
        VStack(alignment: .leading, spacing: .zero) {
            railRow(
                state: tree.state,
                showsAbove: false,
                showsBelow: !tree.phases.isEmpty
            ) {
                markView(state: tree.state, identifier: "\(headIdentifier).mark")
            } content: {
                headContent(tree)
            }
            railRow(
                state: tree.state,
                showsAbove: true,
                showsBelow: !tree.phases.isEmpty
            ) {
                Color.clear.frame(width: 0, height: 0)
            } content: {
                headDetail(tree)
            }
            ForEach(Array(tree.phases.enumerated()), id: \.element.id) { pair in
                let phase = pair.element
                let hasPanel = !phase.agents.isEmpty || phase.hiddenAgents > 0
                let hasFollowingPhase = pair.offset < tree.phases.count - 1
                railRow(
                    state: phase.state,
                    showsAbove: true,
                    showsBelow: hasPanel || hasFollowingPhase
                ) {
                    markView(state: phase.state, identifier: "\(phaseIdentifier(phase)).mark")
                } content: {
                    phaseRowContent(phase)
                }
                if hasPanel {
                    railRow(
                        state: phase.state,
                        showsAbove: true,
                        showsBelow: hasFollowingPhase
                    ) {
                        Color.clear.frame(width: 0, height: 0)
                    } content: {
                        DSFlowPanel { agentRows(phase) }
                    }
                }
            }
        }
        .padding(.vertical, DSSpacing.xxs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workflow.\(index)")
    }

    private var headIdentifier: String { "workflow.\(index).head" }

    /// Running rows read the shared scan phase themselves (via
    /// `WorkflowAnimatedRailRow`) so only they re-evaluate at the card's timeline rate;
    /// settled/pending rows stay static and never invalidate per frame.
    @ViewBuilder
    private func railRow<Mark: View, Content: View>(
        state: String,
        showsAbove: Bool,
        showsBelow: Bool,
        @ViewBuilder mark: @escaping () -> Mark,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        if state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "running" {
            WorkflowAnimatedRailRow(
                state: state,
                showsAbove: showsAbove,
                showsBelow: showsBelow,
                mark: mark,
                content: content
            )
        } else {
            DSFlowRow(
                state: state,
                showsAbove: showsAbove,
                showsBelow: showsBelow,
                flowPhase: 0,
                mark: mark,
                content: content
            )
        }
    }

    private func progressTint(_ state: String) -> Color {
        switch state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "running": return .piAccent
        case "paused", "pausing", "awaiting_input": return .piWarning
        case "failed", "budget_exhausted": return .piDanger
        default: return .piTextSecondary
        }
    }

    private func phaseIdentifier(_ phase: WorkflowTree.Phase) -> String {
        "workflow.\(index).phase.\(phase.index)"
    }

    @ViewBuilder
    private func markView(state: String, identifier: String) -> some View {
        let kind = WorkflowMarkKind(state: state)
        WorkflowMarkView(
            kind: kind,
            label: settings.t(kind.localizationKey),
            identifier: identifier,
            scale: scale
        )
    }

    private func headTitle(_ tree: WorkflowTree) -> String {
        let name = tree.name.isEmpty ? settings.t("cards.workflow") : tree.name
        return "\(name) · \(tree.doneAgents)/\(tree.totalAgents)"
    }

    @ViewBuilder
    private func headContent(_ tree: WorkflowTree) -> some View {
        HStack(alignment: .center, spacing: DSSpacing.xs) {
            Text(headTitle(tree))
                .font(piFont(12, weight: .semibold, design: .monospaced, scale: scale))
                .foregroundStyle(Color.piTextPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityIdentifier("\(headIdentifier).title")
            Spacer(minLength: 4)
            let stats = WorkflowCardFormatting.headStats(tree)
            if !stats.isEmpty {
                Text(stats)
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .accessibilityIdentifier("\(headIdentifier).stats")
            }
        }
        .padding(.vertical, DSSpacing.xxs)
        .frame(minHeight: 20, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(headIdentifier)
    }

    /// Progress bar + left→right phase flow strip, on the rail just under the head row
    /// so the head mark stays aligned with the head title.
    @ViewBuilder
    private func headDetail(_ tree: WorkflowTree) -> some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            DSProgressBar(value: tree.doneAgents, total: tree.totalAgents,
                          tint: progressTint(tree.state))
                .accessibilityLabel(Text(headTitle(tree)))
                .accessibilityIdentifier("\(headIdentifier).progress")
            DSPhaseFlowStrip(steps: tree.phases.map {
                DSPhaseFlowStrip.Step(id: $0.index, name: $0.name, state: $0.state)
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(tree.phases.map(\.name).joined(separator: " \u{2192} ")))
            .accessibilityIdentifier("workflow.\(index).flow")
        }
        .padding(.vertical, DSSpacing.xxs)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func phaseRowContent(_ phase: WorkflowTree.Phase) -> some View {
        HStack(alignment: .center, spacing: DSSpacing.xs) {
            Text("\(phase.name) · \(phase.doneAgents)/\(phase.totalAgents)")
                .font(piFont(11, design: .monospaced, scale: scale))
                .foregroundStyle(phase.state == "running" ? Color.piAccent : Color.piTextPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityIdentifier("\(phaseIdentifier(phase)).title")
            Spacer(minLength: 4)
            let stats = WorkflowCardFormatting.phaseStats(tokens: phase.tokens, cost: phase.cost)
            if !stats.isEmpty {
                Text(stats)
                    .font(piFont(10.5, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .accessibilityIdentifier("\(phaseIdentifier(phase)).stats")
            }
        }
        .padding(.vertical, DSSpacing.xxs)
        .frame(minHeight: 20, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(phaseIdentifier(phase))
    }

    @ViewBuilder
    private func agentRows(_ phase: WorkflowTree.Phase) -> some View {
        ForEach(Array(phase.agents.enumerated()), id: \.offset) { item in
            let agent = item.element
            let identifier = "\(phaseIdentifier(phase)).agent.\(item.offset)"
            HStack(alignment: .center, spacing: DSSpacing.xs) {
                DSFlowTick()
                markView(state: agent.state, identifier: "\(identifier).mark")
                Text(agent.label.isEmpty ? "—" : agent.label)
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("\(identifier).title")
                Spacer(minLength: 4)
                let stats = WorkflowCardFormatting.agentStats(agent)
                if !stats.isEmpty {
                    Text(stats)
                        .font(piFont(10.5, design: .monospaced, scale: scale))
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
        if phase.hiddenAgents > 0 {
            HStack(alignment: .center, spacing: DSSpacing.xs) {
                DSFlowTick()
                Text(String(format: settings.t("cards.workflow.moreAgents"), phase.hiddenAgents))
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("\(phaseIdentifier(phase)).more")
                Spacer(minLength: 0)
            }
            .frame(minHeight: 18, alignment: .leading)
        }
    }
}

/// Rail row for running workflow/phase rows: reads the card's shared timeline phase so
/// only animating rows participate in the 20 fps environment updates.
private struct WorkflowAnimatedRailRow<Mark: View, Content: View>: View {
    let state: String
    let showsAbove: Bool
    let showsBelow: Bool
    @ViewBuilder let mark: () -> Mark
    @ViewBuilder let content: () -> Content

    @Environment(\.workflowScanPhase) private var flowPhase

    var body: some View {
        DSFlowRow(
            state: state,
            showsAbove: showsAbove,
            showsBelow: showsBelow,
            flowPhase: flowPhase,
            mark: mark,
            content: content
        )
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
            DSIconView(icon: kind.icon, size: .tiny, weight: .semibold, label: label)
                .foregroundStyle(color)
                .accessibilityIdentifier("\(identifier).glyph")
        }
    }

    private var color: Color {
        switch kind {
        case .completed: return .piTextSecondary
        case .failed: return .piDanger
        case .paused, .awaitingInput: return .piWarning
        case .pending: return .piTextSecondary
        case .running: return .piAccent
        }
    }
}

/// Scan progress handed down from `WorkflowsCardView`'s single timeline (0 when the
/// card is static: no running workflow, or Reduce Motion enabled).
struct WorkflowScanPhaseKey: EnvironmentKey {
    static let defaultValue: Double = 0
}

extension EnvironmentValues {
    var workflowScanPhase: Double {
        get { self[WorkflowScanPhaseKey.self] }
        set { self[WorkflowScanPhaseKey.self] = newValue }
    }
}

/// 3x3 LED dot matrix used for workflow "running" marks. Mirrors the Web mobile
/// `.wf-dots` (3px pitch dots with a bright column scanning left→right every 1.2 s);
/// with Reduce Motion the scan is frozen on a static frame.
struct WorkflowDotMatrixMark: View {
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
                        with: .color(Color.piAccent.opacity(intensity))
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

    var icon: DSIcon {
        switch self {
        case .running: return .ellipsis
        case .completed: return .checkmark
        case .failed: return .close
        case .killed, .stopped: return .stopFill
        case .paused: return .pauseFill
        case .pending: return .ellipsis
        case .unknown: return .questionmark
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
        case .running: return .piAccent
        case .completed: return .piTextSecondary
        case .failed: return .piDanger
        case .killed: return .piTextSecondary
        case .stopped: return .piTextSecondary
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
            DSIconView(icon: mark.icon, size: .tiny, weight: .semibold, label: label)
                .foregroundStyle(mark.color)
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

    /// Terminal tasks stay visible for a short window after finishing (so a fresh
    /// failure can be noticed/logged) and then disappear instead of sticking to the
    /// bottom of the transcript forever. Running tasks are always kept.
    static let terminalRetentionMs = 5 * 60 * 1000

    init(_ tasks: [PiKit.BackgroundTask], nowMs: Int = AppFormatting.nowMilliseconds()) {
        let visible = tasks.filter { task in
            if task.isRunning { return true }
            let ended = task.endTime > 0 ? task.endTime : task.startTime
            guard ended > 0 else { return false }
            return nowMs >= ended && nowMs - ended <= Self.terminalRetentionMs
        }
        let sorted = visible.enumerated().sorted { lhs, rhs in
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

    /// Terminal runs stick around briefly so a fresh failure is visible, then drop
    /// out of the bottom card instead of accumulating forever. Running/queued runs
    /// are always kept; the durable transcript note remains as the history record.
    static let terminalRetentionMs = BackgroundTasksPresentation.terminalRetentionMs

    init(_ runs: [SubagentRun], nowMs: Int = AppFormatting.nowMilliseconds()) {
        let visible = runs.filter { run in
            if run.active { return true }
            let ended = run.endTime ?? run.startTime ?? 0
            guard ended > 0 else { return true }
            return nowMs >= ended && nowMs - ended <= Self.terminalRetentionMs
        }
        let sorted = visible.enumerated().sorted { lhs, rhs in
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
        var task = run.task.trimmingCharacters(in: .whitespacesAndNewlines)
        let agent = run.agent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !agent.isEmpty, task.lowercased().hasPrefix(agent.lowercased() + ":") {
            task = String(task.dropFirst(agent.count + 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if task == agent { task = "" }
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

private struct SubagentRowEntry: Identifiable {
    let id: String
    let index: Int
    let run: SubagentRun
}

private struct SubagentWorkflowGroup: Identifiable {
    let id: String
    let workflowId: String?
    var relation: String
    var rows: [SubagentRowEntry]
}

struct SubagentsCardView: View {
    let subagents: [SubagentRun]
    let onOpen: ((SubagentRun) -> Void)?

    init(subagents: [SubagentRun], onOpen: ((SubagentRun) -> Void)? = nil) {
        self.subagents = subagents
        self.onOpen = onOpen
    }

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.piReduceMotion) private var reduceMotion

    var body: some View {
        let presentation = SubagentsPresentation(subagents)
        if presentation.total == 0 {
            EmptyView()
        } else if presentation.activeCount > 0 && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: false)) { context in
                let nowMs = AppFormatting.nowMilliseconds()
                let current = SubagentsPresentation(subagents, nowMs: nowMs)
                if current.total > 0 {
                    content(current, nowMs: nowMs, phase: WorkflowDotMatrixMark.scanPhase(context.date))
                }
            }
        } else if presentation.activeCount > 0 {
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                let nowMs = AppFormatting.nowMilliseconds()
                let current = SubagentsPresentation(subagents, nowMs: nowMs)
                if current.total > 0 {
                    content(current, nowMs: nowMs, phase: 0)
                }
            }
        } else {
            // Only recent terminal runs: tick slowly so they disappear when the
            // retention window expires even if no new SSE snapshot arrives.
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                let nowMs = AppFormatting.nowMilliseconds()
                let current = SubagentsPresentation(subagents, nowMs: nowMs)
                if current.total > 0 {
                    content(current, nowMs: nowMs, phase: 0)
                }
            }
        }
    }

    private func content(
        _ presentation: SubagentsPresentation,
        nowMs: Int,
        phase: Double
    ) -> some View {
        InfoCard(
            title: String(format: settings.t("cards.subagents.head"), presentation.activeCount, presentation.total),
            icon: .people,
            titleID: "cards.subagents.header",
            cardID: "card.subagents"
        ) {
            VStack(alignment: .leading, spacing: DSSpacing.md) {
                ForEach(workflowGroups(presentation.shown)) { group in
                    if let workflowId = group.workflowId {
                        workflowGroupRows(group, workflowId: workflowId, nowMs: nowMs, phase: phase)
                    } else if let entry = group.rows.first {
                        subagentRow(entry.run, index: entry.index, nowMs: nowMs)
                    }
                }
                if presentation.hidden > 0 {
                    Text(String(format: settings.t("cards.more"), presentation.hidden))
                        .font(piFont(11, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .accessibilityIdentifier("cards.subagents.more")
                }
            }
            .environment(\.workflowScanPhase, phase)
        }
    }

    /// Group workflow children under one header. Groups keep the active-first order of
    /// the flat list, but rows inside a workflow are ordered by when they started
    /// (unstarted/queued last) so a serial rail reads top→bottom in execution order
    /// instead of reverse-ending/active-first order. Child identifiers stay
    /// `subagent.<index>` in final visual order.
    private func workflowGroups(_ shown: [SubagentRun]) -> [SubagentWorkflowGroup] {
        var groups: [SubagentWorkflowGroup] = []
        var byWorkflow: [String: Int] = [:]
        for (index, run) in shown.enumerated() {
            let entry = SubagentRowEntry(
                id: "\(index)-\(run.id ?? "")",
                index: index,
                run: run
            )
            let workflowId = (run.workflowId ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let relation = (run.workflowRelation ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !workflowId.isEmpty {
                if let groupIndex = byWorkflow[workflowId] {
                    groups[groupIndex].rows.append(entry)
                    if groups[groupIndex].relation.isEmpty, !relation.isEmpty {
                        groups[groupIndex].relation = relation
                    }
                } else {
                    byWorkflow[workflowId] = groups.count
                    groups.append(SubagentWorkflowGroup(
                        id: "wf-\(workflowId)",
                        workflowId: workflowId,
                        relation: relation,
                        rows: [entry]
                    ))
                }
            } else {
                groups.append(SubagentWorkflowGroup(
                    id: "run-\(index)-\(run.id ?? "")",
                    workflowId: nil,
                    relation: "",
                    rows: [entry]
                ))
            }
        }
        for groupIndex in groups.indices where groups[groupIndex].workflowId != nil {
            groups[groupIndex].rows.sort { lhs, rhs in
                let lStart = lhs.run.startTime ?? 0
                let rStart = rhs.run.startTime ?? 0
                let lKey = lStart > 0 ? lStart : Int.max
                let rKey = rStart > 0 ? rStart : Int.max
                if lKey != rKey { return lKey < rKey }
                return lhs.index < rhs.index
            }
        }
        var displayIndex = 0
        for groupIndex in groups.indices {
            for rowIndex in groups[groupIndex].rows.indices {
                let entry = groups[groupIndex].rows[rowIndex]
                groups[groupIndex].rows[rowIndex] = SubagentRowEntry(
                    id: "\(displayIndex)-\(entry.run.id ?? "")",
                    index: displayIndex,
                    run: entry.run
                )
                displayIndex += 1
            }
        }
        return groups
    }

    private func relationLabel(_ relation: String) -> String {
        let raw = relation.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key: String
        switch raw {
        case "parallel": key = "cards.subagents.relation.parallel"
        case "serial": key = "cards.subagents.relation.serial"
        case "mixed": key = "cards.subagents.relation.mixed"
        default: key = "cards.subagents.relation.unknown"
        }
        return settings.t(key)
    }

    private func railState(_ state: String) -> String {
        switch state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "complete", "completed", "done": return "completed"
        case "failed", "budget_exhausted": return "failed"
        case "running": return "running"
        default: return state
        }
    }

    @ViewBuilder
    private func workflowGroupRows(_ group: SubagentWorkflowGroup,
                                   workflowId: String,
                                   nowMs: Int,
                                   phase: Double) -> some View {
        let relation = relationLabel(group.relation)
        let activeCount = group.rows.filter { $0.run.active }.count
        let a11y = String(format: settings.t("cards.subagents.workflowAccessibility"),
                          relation, group.rows.count, activeCount)
        let relationKind = group.relation.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isSerial = relationKind == "serial"
        let isBranch = relationKind == "parallel" || relationKind == "mixed"
        let groupActive = activeCount > 0
        let rows = group.rows
        VStack(alignment: .leading, spacing: .zero) {
            HStack(spacing: DSSpacing.xs) {
                DSIconView(icon: .flowchart, size: .small)
                    .foregroundStyle(Color.piAccent)
                    .accessibilityHidden(true)
                Text(settings.t("cards.workflow"))
                    .font(piFont(11, weight: .semibold, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .accessibilityIdentifier("subagent.workflowLabel.\(workflowId)")
                Spacer(minLength: 0)
            }
            .padding(.bottom, DSSpacing.xxs)
            if isSerial {
                ForEach(Array(rows.enumerated()), id: \.element.id) { pair in
                    let entry = pair.element
                    DSFlowRow(
                        state: railState(entry.run.state),
                        showsAbove: pair.offset > 0,
                        showsBelow: pair.offset < rows.count - 1,
                        flowPhase: phase,
                        mark: {
                            CardMarkView(
                                mark: entry.run.active ? .running : CardRowMark.subagent(entry.run.state),
                                identifier: "subagent.\(entry.index)",
                                scale: scale
                            )
                            .padding(DSSpacing.xxs)
                            .background(Color.piSurface)
                        },
                        content: {
                            subagentRow(entry.run, index: entry.index, nowMs: nowMs,
                                        showsMark: false)
                        }
                    )
                }
            } else if isBranch {
                ForEach(Array(rows.enumerated()), id: \.element.id) { pair in
                    let entry = pair.element
                    HStack(alignment: .top, spacing: .zero) {
                        DSBranchRail(
                            showsAbove: pair.offset > 0,
                            showsBelow: pair.offset < rows.count - 1,
                            active: groupActive
                        )
                        subagentRow(entry.run, index: entry.index, nowMs: nowMs)
                    }
                }
            } else {
                // Missing/unknown relation must not be drawn as a parallel bracket.
                VStack(alignment: .leading, spacing: DSSpacing.xs) {
                    ForEach(rows) { entry in
                        subagentRow(entry.run, index: entry.index, nowMs: nowMs)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(a11y))
        .accessibilityIdentifier("subagent.workflow.\(workflowId)")
    }

    @ViewBuilder
    private func subagentRow(_ run: SubagentRun, index: Int, nowMs: Int,
                             showsMark: Bool = true) -> some View {
        let mark = run.active ? CardRowMark.running : CardRowMark.subagent(run.state)
        let meta = SubagentsPresentation.metaBits(run, nowMs: nowMs, settings: settings)
        let agentName = run.agent.isEmpty ? (run.id ?? settings.t("cards.subagents")) : run.agent
        let canOpen = onOpen != nil
            && !(run.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let row = VStack(alignment: .leading, spacing: DSSpacing.xxs) {
            HStack(spacing: DSSpacing.sm) {
                if showsMark {
                    CardMarkView(mark: mark, identifier: "subagent.\(index)", scale: scale)
                }
                Text(agentName)
                    .font(piFont(13, weight: .semibold, scale: scale))
                    .lineLimit(1)
                    .accessibilityIdentifier("subagent.\(index).name")
                if !run.state.isEmpty {
                    StatusBadge(
                        text: AppFormatting.statusLabel(run.state, settings: settings),
                        color: run.active ? .piWarning : stateColor(run.state)
                    )
                    .accessibilityIdentifier("subagent.\(index).state")
                }
                Spacer(minLength: 0)
                if canOpen {
                    DSIconView(icon: .chevronRight, size: .tiny)
                        .foregroundStyle(Color.piTextSecondary)
                        .accessibilityHidden(true)
                }
            }
            if !meta.isEmpty {
                Text(meta.joined(separator: " · "))
                    .font(piFont(11, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(2)
                    .accessibilityIdentifier("subagent.\(index).meta")
            }
            if !run.lastTool.isEmpty {
                HStack(spacing: DSSpacing.xs) {
                    DSIconView(icon: .arrowDownRight, size: .micro)
                    Text(run.lastTool)
                        .lineLimit(1)
                }
                .font(piFont(11, design: .monospaced, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("subagent.\(index).tool")
            }
        }
        .padding(.vertical, DSSpacing.xxs)
        .frame(minHeight: DSHitTarget.minimum, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            guard canOpen, let onOpen else { return }
            PlatformHaptics.play(.light, tag: "subagent.open")
            onOpen(run)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text(settings.t("subagents.detail.open"))) {
            guard canOpen, let onOpen else { return }
            onOpen(run)
        }
        .accessibilityHint(canOpen ? settings.t("subagents.detail.open") : "")
        .accessibilityIdentifier("subagent.row.\(index)")
        row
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
        if presentation.total == 0 {
            EmptyView()
        } else if presentation.activeCount > 0 && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: false)) { context in
                let nowMs = AppFormatting.nowMilliseconds()
                let current = BackgroundTasksPresentation(tasks, nowMs: nowMs)
                if current.total > 0 {
                    content(
                        current,
                        nowMs: nowMs,
                        phase: WorkflowDotMatrixMark.scanPhase(context.date)
                    )
                }
            }
        } else if presentation.activeCount > 0 {
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                let nowMs = AppFormatting.nowMilliseconds()
                let current = BackgroundTasksPresentation(tasks, nowMs: nowMs)
                if current.total > 0 {
                    content(current, nowMs: nowMs, phase: 0)
                }
            }
        } else {
            // Only recent terminal tasks: tick slowly so they disappear when the
            // retention window expires even if no new SSE snapshot arrives.
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                let nowMs = AppFormatting.nowMilliseconds()
                let current = BackgroundTasksPresentation(tasks, nowMs: nowMs)
                if current.total > 0 {
                    content(current, nowMs: nowMs, phase: 0)
                }
            }
        }
    }

    private func content(
        _ presentation: BackgroundTasksPresentation,
        nowMs: Int,
        phase: Double
    ) -> some View {
        InfoCard(
            title: String(format: settings.t("cards.bg.head"), presentation.activeCount, presentation.total),
            icon: .gears,
            titleID: "cards.bg.header",
            cardID: "card.bg"
        ) {
            VStack(alignment: .leading, spacing: DSSpacing.md) {
                ForEach(Array(presentation.shown.enumerated()), id: \.offset) { item in
                    taskRow(item.element, index: item.offset, nowMs: nowMs)
                }
                if presentation.hidden > 0 {
                    Text(String(format: settings.t("cards.more"), presentation.hidden))
                        .font(piFont(11, scale: scale))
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
        return VStack(alignment: .leading, spacing: DSSpacing.xxs) {
            HStack(spacing: DSSpacing.sm) {
                CardMarkView(mark: mark, identifier: "bg.task.\(index)", scale: scale)
                Text(title)
                    .font(piFont(13, weight: .semibold, scale: scale))
                    .lineLimit(1)
                    .accessibilityIdentifier("bg.task.\(index).title")
                if !task.status.isEmpty {
                    StatusBadge(
                        text: AppFormatting.statusLabel(task.status, settings: settings),
                        color: task.isRunning ? .piWarning : stateColor(task.status)
                    )
                    .accessibilityIdentifier("bg.task.\(index).state")
                }
                if let exit = task.exitCode {
                    Text(String(format: settings.t("cards.exit"), exit))
                        .font(piFont(11, scale: scale))
                        .foregroundStyle(exit == 0 ? Color.piTextSecondary : Color.piDanger)
                        .accessibilityIdentifier("bg.task.\(index).exit")
                }
                Spacer(minLength: 0)
                if !duration.isEmpty {
                    Text("· \(duration)")
                        .font(piFont(11, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .accessibilityIdentifier("bg.task.\(index).duration")
                }
                if !task.id.isEmpty {
                    Button {
                        PlatformHaptics.play(.light, tag: "bg.log")
                        onLog(task.id)
                    } label: {
                        Text(settings.t("cards.bg.log"))
                    }
                    .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .inline))
                    .accessibilityLabel(settings.t("cards.bg.log"))
                    .accessibilityHint(settings.t("a11y.cards.bg.log.hint"))
                    .accessibilityIdentifier("bg.log.\(task.id)")
                }
                if canKill && task.isRunning {
                    Button {
                        PlatformHaptics.play(.warning, tag: "bg.kill")
                        onKill(task.id)
                    } label: {
                        DSIconView(icon: .closeOctagon, size: .regular, weight: .medium)
                    }
                    .buttonStyle(DSQuietButtonStyle(tint: .piDanger, scale: scale, size: .inline))
                    .disabled(isBusy || app.isReadOnly)
                    .accessibilityLabel(settings.t("cards.kill"))
                    .accessibilityHint(settings.t("a11y.cards.kill.hint"))
                    .accessibilityIdentifier("bg.kill.\(task.id)")
                }
            }
            if !task.error.isEmpty {
                Text(task.error)
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piDanger)
                    .lineLimit(2)
                    .accessibilityIdentifier("bg.task.\(index).error")
            }
            if !task.outputPath.isEmpty {
                Text(task.outputPath)
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("bg.task.\(index).output")
            }
        }
        .padding(.vertical, DSSpacing.xxs)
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
        DSSheetScaffold(
            title: settings.t("bglog.title"),
            cancelTitle: settings.t("bglog.close"),
            cancelIdentifier: "bglog.close",
            trailing: AnyView(
                Button {
                    copyLog()
                } label: {
                    DSLabel(
                        title: copied ? settings.t("common.copied") : settings.t("common.copy"),
                        icon: copied ? .checkmark : .docOnDoc
                    )
                }
                .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .compact))
                .disabled((logText ?? "").isEmpty)
                .accessibilityLabel(settings.t("common.copy"))
                .accessibilityIdentifier("bglog.copy")
            )
        ) {
            VStack(spacing: 0) {
                header
                Divider()
                logContent
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("bglog.sheet")
        }
        .task(id: logTask.id) { await load() }
    }

    private var header: some View {
        HStack(spacing: DSSpacing.md) {
            DSIconView(icon: .docText, size: .regular)
                .foregroundStyle(Color.piAccent)
            VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                Text(logTask.name.isEmpty ? logTask.id : logTask.name)
                    .font(piFont(14, weight: .semibold, scale: scale))
                    .lineLimit(1)
                if !logTask.outputPath.isEmpty {
                    Text(logTask.outputPath)
                        .font(piFont(11, design: .monospaced, scale: scale))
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
        .padding(.horizontal, DSSpacing.lg)
        .padding(.vertical, DSSpacing.md)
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
                    .font(piFont(12, design: .monospaced, scale: scale))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(DSSpacing.lg)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("bglog.text")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyStateView(
                icon: .docText,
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
