import SwiftUI
import PiKit

private struct SubagentDetailContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct SubagentDetailViewportHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Read-only live view of one async subagent run. Polls the detail endpoint while
/// the run is active so tool calls, thinking and outputs appear as the child writes
/// them; once terminal it stops polling and stays open for review.
struct SubagentDetailView: View {
    let sessionId: String
    let initialRun: SubagentRun
    let api: APIClient

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    @State private var detail: SubagentDetail?
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var followTail = true
    @State private var followTask: Task<Void, Never>?
    @State private var transcriptContentHeight: CGFloat = 0
    @State private var transcriptViewportHeight: CGFloat = 0

    private let bottomID = "subagent.detail.bottom"

    private var run: SubagentRun { detail?.run ?? initialRun }
    private var runId: String {
        (initialRun.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        DSSheetScaffold(
            title: settings.t("subagents.detail.title"),
            cancelTitle: settings.t("common.close"),
            cancelIdentifier: "subagent.detail.close"
        ) {
            VStack(spacing: .zero) {
                header
                Rectangle()
                    .fill(Color.piSeparator)
                    .frame(height: 0.5)
                    .accessibilityHidden(true)
                if let errorMessage, detail != nil {
                    DSBanner(
                        icon: .warning,
                        text: errorMessage,
                        color: .piDanger,
                        retryTitle: settings.t("common.retry"),
                        retryIdentifier: "subagent.detail.retry",
                        onRetry: { Task { await load() } },
                        identifier: "subagent.detail.errorBanner"
                    )
                }
                content
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("subagent.detail.sheet")
        }
        .task(id: runId) { await poll() }
        .onDisappear {
            followTask?.cancel()
            followTask = nil
        }
    }

    // MARK: - Header

    private var agentName: String {
        let agent = run.agent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !agent.isEmpty { return agent }
        let ident = (run.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return ident.isEmpty ? settings.t("cards.subagents") : ident
    }

    private var taskText: String {
        var task = run.task.trimmingCharacters(in: .whitespacesAndNewlines)
        let agent = run.agent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !agent.isEmpty, task.lowercased().hasPrefix(agent.lowercased() + ":") {
            task = String(task.dropFirst(agent.count + 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return task == agent ? "" : task
    }

    private var metaText: String {
        var parts: [String] = []
        if run.stepCount > 1 {
            parts.append(String(format: settings.t("cards.steps"), run.step, run.stepCount))
        }
        if run.tokens > 0 { parts.append(UsageFormatting.tokens(run.tokens)) }
        if run.cost > 0 { parts.append(UsageFormatting.cost(run.cost)) }
        if run.turns > 0 || run.tools > 0 {
            parts.append(String(format: settings.t("cards.turnsTools"), run.turns, run.tools))
        }
        return parts.joined(separator: " · ")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            HStack(spacing: DSSpacing.sm) {
                DSIconView(icon: .people, size: .regular)
                    .foregroundStyle(run.active ? Color.piAccent : Color.piTextSecondary)
                Text(agentName)
                    .font(piFont(16, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineLimit(1)
                    .accessibilityIdentifier("subagent.detail.agent")
                if run.active {
                    LiveBadge(
                        text: AppFormatting.statusLabel(run.state, settings: settings),
                        color: .piWarning,
                        animated: true
                    )
                    .accessibilityIdentifier("subagent.detail.status")
                } else if !run.state.isEmpty {
                    StatusBadge(
                        text: AppFormatting.statusLabel(run.state, settings: settings),
                        color: stateColor(run.state)
                    )
                    .accessibilityIdentifier("subagent.detail.status")
                }
                Spacer(minLength: 0)
                if isLoading, detail == nil {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            if !taskText.isEmpty {
                Text(taskText)
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("subagent.detail.task")
            }
            HStack(spacing: DSSpacing.xs) {
                if !metaText.isEmpty {
                    Text(metaText)
                        .font(piFont(11, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("subagent.detail.meta")
                }
                if run.active || run.ms > 0 || (run.startTime ?? 0) > 0 {
                    if !metaText.isEmpty {
                        Text("·")
                            .font(piFont(11, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .accessibilityHidden(true)
                    }
                    elapsedView
                }
            }
            if run.active, !run.lastTool.isEmpty {
                HStack(spacing: DSSpacing.xs) {
                    DSIconView(icon: .arrowDownRight, size: .micro)
                    Text(run.lastTool)
                        .lineLimit(1)
                }
                .font(piFont(11, design: .monospaced, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("subagent.detail.tool")
            }
            if let detail, detail.truncated {
                Text(String(format: settings.t("subagents.detail.truncated"), detail.messages.count))
                    .font(piFont(11, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .accessibilityIdentifier("subagent.detail.truncated")
            }
        }
        .padding(.horizontal, DSSpacing.gutter)
        .padding(.vertical, DSSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var elapsedView: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let now = AppFormatting.nowMilliseconds()
            let ms = run.active
                ? max(0, now - (run.startTime ?? now))
                : max(0, run.ms)
            if ms > 0 {
                Text(TimeFormatting.elapsed(milliseconds: ms))
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .monospacedDigit()
                    .foregroundStyle(Color.piTextSecondary)
                    .accessibilityIdentifier("subagent.detail.elapsed")
            }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if isLoading, detail == nil {
            LoadingStateView(text: settings.t("subagents.detail.loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, detail == nil {
            ErrorStateView(
                message: errorMessage,
                retryTitle: settings.t("common.retry")
            ) {
                Task { await load() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let detail {
            if detail.messages.isEmpty {
                if run.active, !detail.hasTranscript {
                    LoadingStateView(text: settings.t("subagents.detail.waiting"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    EmptyStateView(
                        icon: .people,
                        title: settings.t("subagents.detail.empty.title"),
                        message: settings.t("subagents.detail.empty.message")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: .zero) {
                    HStack(spacing: DSSpacing.xs) {
                        DSIconView(icon: .terminal, size: .tiny)
                            .foregroundStyle(Color.piTextSecondary)
                        Text(settings.t("subagents.detail.process"))
                            .font(piFont(11, weight: .semibold, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                        Spacer(minLength: 0)
                        Text("\(detail.messages.count)")
                            .font(piFont(11, design: .monospaced, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                    }
                    .padding(.horizontal, DSSpacing.gutter)
                    .padding(.vertical, DSSpacing.sm)
                    .frame(minHeight: DSHitTarget.minimum)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("subagent.detail.process")
                    Rectangle()
                        .fill(Color.piSeparator)
                        .frame(height: 0.5)
                        .accessibilityHidden(true)
                    transcript(detail)
                }
            }
        } else {
            LoadingStateView(text: settings.t("subagents.detail.loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func transcript(_ detail: SubagentDetail) -> some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DSSpacing.lg) {
                        ForEach(Array(detail.messages.enumerated()), id: \.element.id) { pair in
                            SubagentDetailMessageRow(message: pair.element, scale: scale)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id(bottomID)
                    }
                    .padding(.horizontal, DSSpacing.gutter)
                    .padding(.vertical, DSSpacing.lg)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: SubagentDetailContentHeightKey.self,
                                value: geo.size.height
                            )
                        }
                    )
                }
                .defaultScrollAnchor(.bottom)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: SubagentDetailViewportHeightKey.self,
                            value: geo.size.height
                        )
                    }
                )
                .onPreferenceChange(SubagentDetailContentHeightKey.self) { height in
                    guard height.isFinite, abs(transcriptContentHeight - height) > 0.5 else { return }
                    transcriptContentHeight = height
                }
                .onPreferenceChange(SubagentDetailViewportHeightKey.self) { height in
                    guard height.isFinite, abs(transcriptViewportHeight - height) > 0.5 else { return }
                    transcriptViewportHeight = height
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 10)
                        .onChanged { _ in
                            if followTail { followTail = false }
                        }
                )
                .onChange(of: detail.messages.count) { _, _ in
                    scheduleFollow(proxy: proxy)
                }
                .onChange(of: detail.messages.last?.id) { _, _ in
                    scheduleFollow(proxy: proxy)
                }
                .accessibilityIdentifier("subagent.detail.transcript")

                if !followTail, !detail.messages.isEmpty {
                    Button {
                        followTail = true
                        scheduleFollow(proxy: proxy, delayMs: 0)
                    } label: {
                        DSIconView(icon: .chevronDown, size: .regular, weight: .bold)
                            .foregroundStyle(Color.piTextPrimary)
                            .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                            .background(.regularMaterial)
                            .clipShape(Circle())
                            .dsShadow(DSShadow.floating)
                    }
                    .buttonStyle(.plain)
                    .padding(DSSpacing.cardInset)
                    .accessibilityLabel(settings.t("subagents.detail.jumpBottom"))
                    .accessibilityIdentifier("subagent.detail.jumpBottom")
                }
            }
        }
    }

    /// Short transcripts already fit in the viewport; an explicit scrollTo(bottomID)
    /// on iOS 27 pushes them offscreen (blank sheet after a live append). Match the
    /// main transcript: only repin when the content can actually scroll.
    private var transcriptFitsViewport: Bool {
        transcriptContentHeight > 0 && transcriptViewportHeight > 0
            && transcriptContentHeight <= transcriptViewportHeight + 1
    }

    private func scheduleFollow(proxy: ScrollViewProxy, delayMs: UInt64 = 30) {
        guard followTail, !transcriptFitsViewport else { return }
        followTask?.cancel()
        followTask = Task { @MainActor in
            if delayMs > 0 {
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            }
            guard !Task.isCancelled, followTail, !transcriptFitsViewport else { return }
            proxy.scrollTo(bottomID, anchor: .bottom)
        }
    }

    // MARK: - Polling

    private func poll() async {
        guard !runId.isEmpty else {
            errorMessage = settings.t("subagents.detail.error")
            return
        }
        while !Task.isCancelled {
            await load()
            guard !Task.isCancelled else { return }
            guard run.active else { return }
            do {
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } catch {
                return
            }
        }
    }

    private func load() async {
        guard !runId.isEmpty, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let fresh = try await api.subagentDetail(sessionId: sessionId, runId: runId, limit: 60)
            guard !Task.isCancelled else { return }
            detail = fresh
            errorMessage = nil
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            errorMessage = APIErrorMessage.describe(error, settings: settings)
        }
    }
}

private struct SubagentDetailMessageRow: View {
    let message: Message
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            switch message.role {
            case .user:
                let text = message.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    SubagentDetailBlock(
                        label: settings.t("subagents.detail.task"),
                        icon: .docText,
                        text: message.plainText,
                        monospaced: false,
                        isError: false,
                        scale: scale
                    )
                }
            case .assistant:
                if hasAssistantContent {
                    ForEach(Array(message.blocks.enumerated()), id: \.offset) { pair in
                        blockView(pair.element)
                    }
                }
            case .tool:
                toolResultView
            default:
                let text = message.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    Text(text)
                        .font(piFont(12, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("subagent.detail.message.\(message.id)")
    }

    private var hasAssistantContent: Bool {
        if !message.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        for block in message.blocks {
            switch block {
            case .text(let text):
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            case .thinking(let text):
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            case .toolCall:
                return true
            case .image, .unknown:
                continue
            }
        }
        return false
    }

    @ViewBuilder
    private func blockView(_ block: MessageBlock) -> some View {
        switch block {
        case .text(let text):
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                MarkdownTextView(text: text, scale: scale)
            }
        case .thinking(let text):
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                SubagentDetailBlock(
                    label: settings.t("subagents.detail.thinking"),
                    icon: .sparkle,
                    text: text,
                    monospaced: false,
                    isError: false,
                    scale: scale
                )
            }
        case .toolCall(let name, let arguments):
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                HStack(spacing: DSSpacing.xs) {
                    DSIconView(icon: .terminal, size: .tiny)
                        .foregroundStyle(Color.piTextSecondary)
                    Text(settings.t("subagents.detail.tool"))
                        .font(piFont(11, weight: .semibold, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                    Text(name)
                        .font(piFont(11.5, weight: .semibold, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piAccent)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                let args = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                if !args.isEmpty {
                    Text(arguments)
                        .font(piFont(11.5, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding(DSSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dsSurface(Color.piSurface, cornerRadius: DSRadius.field)
        case .image, .unknown:
            EmptyView()
        }
    }

    @ViewBuilder
    private var toolResultView: some View {
        let text = message.blocks.compactMap { block -> String? in
            if case .text(let value) = block { return value }
            return nil
        }.joined(separator: "\n")
        let toolName = (message.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let baseLabel = settings.t("subagents.detail.result")
        let label = toolName.isEmpty ? baseLabel : baseLabel + " · " + toolName
        SubagentDetailBlock(
            label: label,
            icon: message.isError ? .warningFill : .arrowDownDoc,
            text: text.isEmpty ? "…" : text,
            monospaced: true,
            isError: message.isError,
            scale: scale
        )
    }
}

private struct SubagentDetailBlock: View {
    let label: String
    let icon: DSIcon
    let text: String
    let monospaced: Bool
    let isError: Bool
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings
    @State private var expanded = false

    private var isLong: Bool {
        text.count > 500 || text.split(separator: "\n", omittingEmptySubsequences: true).count > 8
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            HStack(spacing: DSSpacing.xs) {
                DSIconView(icon: icon, size: .tiny)
                    .foregroundStyle(isError ? Color.piDanger : Color.piTextSecondary)
                Text(label)
                    .font(piFont(11, weight: .semibold, scale: scale))
                    .foregroundStyle(isError ? Color.piDanger : Color.piTextSecondary)
                Spacer(minLength: 0)
            }
            Text(text)
                .font(monospaced
                      ? piFont(11.5, design: .monospaced, scale: scale)
                      : piFont(12, scale: scale))
                .foregroundStyle(isError ? Color.piDanger : Color.piTextSecondary)
                .lineLimit(expanded ? nil : 8)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            if isLong {
                Button {
                    expanded.toggle()
                } label: {
                    Text(expanded ? settings.t("note.collapse") : settings.t("note.expand"))
                        .font(piFont(12, weight: .medium, scale: scale))
                        .frame(minHeight: DSHitTarget.minimum)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.piAccent)
                .accessibilityIdentifier("subagent.detail.expand")
            }
        }
        .padding(DSSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.field)
    }
}
