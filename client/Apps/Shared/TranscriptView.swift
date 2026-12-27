import SwiftUI
import PiKit

private struct ScrollBottomPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ScrollTopPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = .greatestFiniteMagnitude

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = min(value, nextValue())
    }
}

/// Applies scroll tracking on iOS 18 / macOS 15+, where scroll phase and geometry are
/// available. On older systems the transcript falls back to preference-based tracking.
private struct ScrollFollowModifier: ViewModifier {
    @Binding var distanceFromBottom: CGFloat
    @Binding var userScrolling: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content
                .onScrollPhaseChange { _, newPhase in
                    let user = newPhase == .tracking || newPhase == .interacting || newPhase == .decelerating
                    if userScrolling != user {
                        userScrolling = user
                    }
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    let visibleBottom = geometry.contentOffset.y + geometry.containerSize.height - geometry.contentInsets.bottom
                    let value = geometry.contentSize.height - visibleBottom
                    return value.isFinite ? value : 0
                } action: { _, newValue in
                    let clamped = max(-48, newValue)
                    if abs(distanceFromBottom - clamped) > 0.5 {
                        distanceFromBottom = clamped
                    }
                }
        } else {
            content
        }
    }
}

struct TranscriptScrollView: View {
    @ObservedObject var vm: SessionViewModel
    let onOpenBgLog: (PiKit.BackgroundTask) -> Void
    let onOpenActivity: () -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize

    @State private var isFollowing = true
    @State private var userScrolling = false
    @State private var distanceFromBottom: CGFloat = .greatestFiniteMagnitude
    @State private var nearTop = false
    @State private var anchorEligible = true
    @State private var autoLoadingOlder = false
    @State private var unreadWhileAway = false
    @State private var lastSeenTailId: String?
    @State private var modernScrollAPI = false

    private let bottomID = "pi.transcript.bottom"

    init(
        vm: SessionViewModel,
        onOpenBgLog: @escaping (PiKit.BackgroundTask) -> Void = { _ in },
        onOpenActivity: @escaping () -> Void = {}
    ) {
        self.vm = vm
        self.onOpenBgLog = onOpenBgLog
        self.onOpenActivity = onOpenActivity
        if #available(iOS 18.0, macOS 15.0, *) {
            _modernScrollAPI = State(initialValue: true)
        }
    }

    var body: some View {
        GeometryReader { outer in
            let contentMax = PiLayout.contentMaxWidth(
                width: outer.size.width,
                height: outer.size.height,
                horizontalSizeClass: hSize,
                verticalSizeClass: vSize
            )
            let visible = visibleMessages
            let finalAssistantId = visible.last(where: { $0.role == .assistant })?.id
            let artifacts = finalAssistantId.map {
                TurnArtifactExtractor.artifacts(from: vm.messages, finalAssistantId: $0)
            } ?? []
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 32) {
                        if vm.hasMoreHistory && !vm.messages.isEmpty {
                            loadOlderRow(proxy: proxy)
                        }
                        if visible.isEmpty {
                            emptyOrLoadingState
                        } else {
                            ForEach(visible) { message in
                                MessageRow(
                                    message: message,
                                    sessionId: vm.sessionId,
                                    scale: scale,
                                    runningActivity: message.id == runningAssistantId ? activityText : nil,
                                    runningActivityKind: activityKind,
                                    runningActivityStartedAt: vm.busySinceMs,
                                    artifacts: message.id == finalAssistantId ? artifacts : [],
                                    onOpenActivity: onOpenActivity
                                )
                                .equatable()
                                .id(message.id)
                            }
                            if vm.sessionInfo.busy && runningAssistantId == nil {
                                WorkingAgentRow(
                                    activity: activityText,
                                    activityKind: activityKind,
                                    startedAtMs: vm.busySinceMs,
                                    onOpenActivity: onOpenActivity
                                )
                            }
                        }
                        RuntimeCardsSection(vm: vm, onOpenBgLog: onOpenBgLog)
                        askCardsSection
                        approvalCardSection
                        bottomAnchor
                    }
                    .padding(.horizontal, DSSpacing.gutter)
                    .padding(.top, 14)
                    .padding(.bottom, 20)
                    .frame(maxWidth: contentMax, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: ScrollTopPreferenceKey.self,
                                value: geo.frame(in: .named("pi.transcript")).minY
                            )
                        }
                    )
                }
                .coordinateSpace(name: "pi.transcript")
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .modifier(
                    ScrollFollowModifier(
                        distanceFromBottom: $distanceFromBottom,
                        userScrolling: $userScrolling
                    )
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 10)
                        .onChanged { _ in
                            if !modernScrollAPI && !userScrolling {
                                userScrolling = true
                            }
                        }
                        .onEnded { _ in
                            if !modernScrollAPI && userScrolling {
                                userScrolling = false
                            }
                        }
                )
                .onChange(of: distanceFromBottom) { _, newValue in
                    handleDistance(newValue, proxy: proxy)
                }
                .onPreferenceChange(ScrollTopPreferenceKey.self) { topY in
                    guard topY.isFinite else { return }
                    let near = topY > -24
                    if near != nearTop {
                        nearTop = near
                    }
                    let eligible = topY > -260
                    if eligible != anchorEligible {
                        anchorEligible = eligible
                    }
                }
                .onChange(of: nearTop) { _, isNear in
                    if isNear {
                        maybeLoadOlder(proxy: proxy)
                    }
                }
                .onChange(of: userScrolling) { _, scrolling in
                    if scrolling && nearTop {
                        maybeLoadOlder(proxy: proxy)
                    }
                }
                .onChange(of: userScrolling) { _, scrolling in
                    if !scrolling {
                        handleScrollEnded()
                    }
                }
                .onAppear {
                    lastSeenTailId = vm.messages.last?.id
                }
                .onChange(of: vm.messages.last) { _, newLast in
                    // Initial load is anchored by `.defaultScrollAnchor(.bottom)`;
                    // calling scrollTo(bottomID) while LazyVStack heights are still
                    // estimated can land in a blank virtual gap on long sessions.
                    if lastSeenTailId == nil {
                        lastSeenTailId = newLast?.id
                        return
                    }
                    if isFollowing && !userScrolling {
                        proxy.scrollTo(bottomID, anchor: .bottom)
                    } else if !isFollowing, let newLast, newLast.id != lastSeenTailId {
                        unreadWhileAway = true
                    }
                    lastSeenTailId = newLast?.id
                }
                .onChange(of: vm.cards.approval?.id) { _, _ in
                    cardsChanged(proxy: proxy)
                }
                .onChange(of: vm.cards.ask.count) { _, _ in
                    cardsChanged(proxy: proxy)
                }
                .onPreferenceChange(ScrollBottomPreferenceKey.self) { bottomY in
                    guard !modernScrollAPI else { return }
                    let viewport = outer.size.height
                    guard viewport > 0 else { return }
                    let distance = bottomY - viewport
                    let clamped = max(-48, distance.isFinite ? distance : 0)
                    if abs(distanceFromBottom - clamped) > 0.5 {
                        distanceFromBottom = clamped
                    }
                }
                .overlay(alignment: .bottom) {
                    if !isFollowing && !vm.messages.isEmpty {
                        jumpToBottomButton(proxy: proxy)
                            .frame(maxWidth: contentMax, alignment: .trailing)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private var askCardsSection: some View {
        if !vm.cards.ask.isEmpty {
            VStack(spacing: DSSpacing.md) {
                ForEach(vm.cards.ask) { card in
                    AskCardView(
                        card: card,
                        isBusy: vm.busyAction != nil,
                        isSubmitting: vm.busyAction == "answer:\(card.toolCallId)",
                        onSubmit: { answers in
                            let toolCallId = card.toolCallId
                            Task { await vm.submitAsk(toolCallId: toolCallId, answers: answers) }
                        },
                        onCancel: {
                            let toolCallId = card.toolCallId
                            Task { await vm.cancelAsk(toolCallId: toolCallId) }
                        }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var approvalCardSection: some View {
        if let approval = vm.cards.approval {
            ApprovalCardView(
                card: approval,
                isBusy: vm.busyAction != nil,
                onApprove: { Task { await vm.performAction("approve") } },
                onDeny: { Task { await vm.performAction("deny") } }
            )
        }
    }

    /// Web-mobile parity: only the current turn's latest assistant message carries the
    /// live activity line; earlier turns stay compact and tool/thinking blocks are hidden.
    private var visibleMessages: [Message] {
        vm.messages.filter { $0.hasVisibleContent }
    }

    private var runningAssistantId: String? {
        guard vm.sessionInfo.busy else { return nil }
        let messages = visibleMessages
        var lastUser = -1
        for (index, message) in messages.enumerated() where message.role == .user {
            lastUser = index
        }
        for index in stride(from: messages.count - 1, to: lastUser, by: -1)
        where messages[index].role == .assistant {
            return messages[index].id
        }
        return nil
    }

    private var activityText: String {
        vm.sessionInfo.activity.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var activityKind: String {
        vm.sessionInfo.activityKind.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var bottomAnchor: some View {
        Color.clear
            .frame(height: 1)
            .id(bottomID)
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: ScrollBottomPreferenceKey.self,
                        value: geo.frame(in: .named("pi.transcript")).maxY
                    )
                }
            )
    }

    /// Auto-load older history when the reader scrolls to the top. The old first message
    /// stays anchored at the top after prepending so the viewport does not jump; the
    /// button remains as a fallback / accessible action.
    private func maybeLoadOlder(proxy: ScrollViewProxy) {
        guard vm.hasMoreHistory, !vm.isLoadingOlder, !autoLoadingOlder else { return }
        guard userScrolling || !isFollowing else { return }
        guard let anchor = vm.messages.first?.id, !anchor.isEmpty else { return }
        autoLoadingOlder = true
        Task { @MainActor in
            await vm.loadOlder()
            // Only adjust if the reader is still near the top; scrolling down while a
            // slow request is in flight must not yank them back up.
            if anchorEligible {
                proxy.scrollTo(anchor, anchor: .top)
            }
            autoLoadingOlder = false
        }
    }

    private func loadOlderRow(proxy: ScrollViewProxy) -> some View {
        HStack {
            Spacer(minLength: 0)
            if vm.isLoadingOlder {
                HStack(spacing: DSSpacing.sm) {
                    ProgressView()
                        .controlSize(.small)
                    Text(settings.t("transcript.loadingOlder"))
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("transcript.loadingOlder")
            } else {
                Button {
                    let anchor = vm.messages.first?.id
                    autoLoadingOlder = true
                    Task { @MainActor in
                        await vm.loadOlder()
                        if let anchor {
                            proxy.scrollTo(anchor, anchor: .top)
                        }
                        autoLoadingOlder = false
                    }
                } label: {
                    HStack(spacing: 5) {
                        DSIconView(icon: .arrowUpCircle, size: .small)
                        Text(settings.t("transcript.loadOlder"))
                            .font(piFont(13, weight: .medium, scale: scale))
                    }
                    .foregroundStyle(Color.piTextSecondary)
                    .frame(minHeight: 44)
                    .padding(.horizontal, DSSpacing.lg)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(settings.t("transcript.loadOlder"))
                .accessibilityIdentifier("transcript.loadOlder")
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var emptyOrLoadingState: some View {
        if vm.isLoading {
            LoadingStateView(text: settings.t("session.loading"))
                .padding(.top, 50)
        } else if let message = vm.errorMessage {
            ErrorStateView(
                message: message,
                retryTitle: settings.t("common.retry")
            ) {
                Task { await vm.retry() }
            }
            .padding(.top, 32)
        } else {
            EmptyStateView(
                icon: .textBubble,
                title: settings.t("session.empty.title"),
                message: settings.t("session.empty.message")
            )
            .padding(.top, 50)
        }
    }

    private func jumpToBottomButton(proxy: ScrollViewProxy) -> some View {
        Button {
            unreadWhileAway = false
            setFollowing(true)
            proxy.scrollTo(bottomID, anchor: .bottom)
        } label: {
            DSIconView(icon: unreadWhileAway ? .arrowDownCircleFill : .chevronDown, size: .regular, weight: .bold)
                .foregroundStyle(unreadWhileAway ? Color.piAccent : Color.piTextPrimary)
                .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                .background(.regularMaterial)
                .clipShape(Circle())
                .dsShadow(DSShadow.floating)
                .padding(.trailing, DSSpacing.lg)
                .padding(.bottom, DSSpacing.cardInset)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(unreadWhileAway ? settings.t("transcript.newMessages") : settings.t("transcript.jumpBottom"))
        .accessibilityHint(settings.t("a11y.transcript.jumpBottom.hint"))
        .accessibilityIdentifier("transcript.jumpBottom")
    }

    // MARK: - Follow logic

    private func cardsChanged(proxy: ScrollViewProxy) {
        if isFollowing && !userScrolling {
            proxy.scrollTo(bottomID, anchor: .bottom)
        } else if !isFollowing {
            unreadWhileAway = true
        }
    }

    private func handleDistance(_ value: CGFloat, proxy: ScrollViewProxy) {
        if modernScrollAPI {
            if userScrolling {
                if value <= 60 {
                    setFollowing(true)
                } else if isFollowing {
                    setFollowing(false)
                }
            } else if isFollowing {
                // Do not call `scrollTo` from inside the scroll-geometry observer:
                // keyboard/inset changes can make the pinned content oscillate and spin
                // SwiftUI's layout loop. Growth re-pinning is driven by message/card
                // onChange below instead.
                if value > 30 {
                    lastSeenTailId = vm.messages.last?.id
                }
            } else if value <= 60 {
                setFollowing(true)
            }
        } else {
            if value <= 80 {
                setFollowing(true)
            } else if userScrolling {
                setFollowing(false)
            }
        }
    }

    private func handleScrollEnded() {
        if distanceFromBottom <= 80 {
            setFollowing(true)
        } else if isFollowing {
            setFollowing(false)
        }
    }

    private func setFollowing(_ following: Bool) {
        if isFollowing != following {
            isFollowing = following
        }
        if following && unreadWhileAway {
            unreadWhileAway = false
        }
    }
}


private struct ActivityTapModifier: ViewModifier {
    let onTap: (() -> Void)?
    let hint: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if let onTap {
            content
                .contentShape(Rectangle())
                .onTapGesture(perform: onTap)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(Text(hint))
                .accessibilityAction { onTap() }
                .accessibilityIdentifier("activity.card")
        } else {
            content
        }
    }
}

/// Live “what is the agent doing now” strip under the assistant message/header.
/// Shows a phase (thinking / executing a tool / responding), animated pulse dots,
/// wall-clock elapsed time, and a one-line detail. Reduce Motion freezes the dots.
struct RunningActivityLine: View {
    let activity: String
    var kind: String = ""
    var startedAtMs: Int? = nil
    var onTap: (() -> Void)? = nil

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    private var normalized: String {
        var text = activity.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\u{25b8} ") { text.removeFirst(2) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var resolvedKind: String {
        let explicit = kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["tool", "thinking", "text"].contains(explicit) { return explicit }
        if normalized.isEmpty { return "starting" }
        let first = normalized.split(separator: " ", maxSplits: 1).first.map(String.init)?.lowercased() ?? ""
        let knownTools: Set<String> = [
            "bash", "read", "edit", "write", "grep", "find", "ls", "read_file",
            "web_search", "fetch_content", "web_fetch", "todo_write", "todos",
            "workflow", "subagent", "subagents", "ask_user_question", "schedule_prompt",
            "bg_run", "bg_status", "bg_logs", "bg_kill"
        ]
        return knownTools.contains(first) ? "tool" : "thinking"
    }

    private var phaseTitle: String {
        switch resolvedKind {
        case "tool": return settings.t("activity.tool")
        case "thinking": return settings.t("activity.thinking")
        case "text": return settings.t("activity.text")
        default: return settings.t("activity.starting")
        }
    }

    private var phaseIcon: DSIcon {
        switch resolvedKind {
        case "tool":
            let name = toolName.lowercased()
            if name.contains("bash") || name.contains("shell") || name.contains("bg_") { return .terminal }
            if name.contains("read") || name.contains("write") || name.contains("edit") || name.contains("file") { return .docText }
            if name.contains("grep") || name.contains("find") || name.contains("search") || name.contains("web") { return .search }
            if name.contains("photo") || name.contains("image") || name.contains("camera") { return .photo }
            if name.contains("workflow") || name.contains("subagent") || name.contains("todo") || name.contains("task") { return .flowchart }
            return .play
        case "text": return .textBubble
        case "thinking": return .sparkle
        default: return .cpu
        }
    }

    private var toolParts: (name: String, detail: String) {
        guard !normalized.isEmpty else { return ("", "") }
        let pieces = normalized.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        let name = pieces.first.map(String.init) ?? ""
        let detail = pieces.count > 1 ? String(pieces[1]) : ""
        return (name, detail)
    }

    private var toolName: String { toolParts.name }

    private var detailText: String {
        if normalized.isEmpty { return settings.t("activity.waiting") }
        return resolvedKind == "tool" ? toolParts.detail : normalized
    }

    var body: some View {
        activityContent
            .modifier(ActivityTapModifier(
                onTap: onTap,
                hint: settings.t("activity.detail.hint")
            ))
    }

    private var activityContent: some View {
        HStack(alignment: .top, spacing: DSSpacing.md) {
            DSIconView(icon: phaseIcon, size: .small, weight: .semibold)
                .foregroundStyle(Color.piAccent)
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: DSSpacing.sm) {
                    Text(phaseTitle)
                        .font(piFont(12, weight: .semibold, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .lineLimit(1)
                        .accessibilityIdentifier("activity.phase")
                    WorkingPulseDots(scale: scale)
                    Spacer(minLength: 0)
                    elapsedView
                }
                detailRow
            }
            if onTap != nil {
                DSIconView(icon: .chevronRight, size: .tiny)
                    .foregroundStyle(Color.piTextSecondary)
                    .padding(.top, DSSpacing.xxs)
            }
        }
        .padding(.horizontal, DSSpacing.lg)
        .padding(.vertical, DSSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.field)
    }

    @ViewBuilder
    private var detailRow: some View {
        if resolvedKind == "tool", !toolName.isEmpty {
            HStack(spacing: DSSpacing.xs) {
                Text(toolName)
                    .font(piFont(11, weight: .semibold, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piAccent)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.piElevated)
                    .clipShape(RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
                if !detailText.isEmpty {
                    Text(detailText)
                        .font(piFont(11.5, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(detailText.isEmpty ? toolName : "\(toolName) \(detailText)")
            .accessibilityIdentifier("activity.line")
        } else {
            Text(detailText)
                .font(resolvedKind == "thinking"
                      ? piFont(11.5, scale: scale)
                      : piFont(11.5, design: .monospaced, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("activity.line")
        }
    }

    @ViewBuilder
    private var elapsedView: some View {
        if let start = startedAtMs, start > 0 {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let nowMs = Int(context.date.timeIntervalSince1970 * 1000)
                Text(TimeFormatting.elapsed(milliseconds: max(0, nowMs - start)))
                    .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                    .monospacedDigit()
                    .foregroundStyle(Color.piTextSecondary)
                    .accessibilityIdentifier("activity.elapsed")
            }
        }
    }
}

/// Three small accent dots with a travelling highlight, signalling live work.
private struct WorkingPulseDots: View {
    let scale: CGFloat
    @Environment(\.piReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 12.0, paused: reduceMotion)) { context in
            let phase = reduceMotion
                ? 0.5
                : context.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: 1.1) / 1.1
            HStack(spacing: 3 * scale) {
                ForEach(0..<3, id: \.self) { index in
                    let pos = (phase + Double(index) / 3.0)
                        .truncatingRemainder(dividingBy: 1.0)
                    let glow = max(0.25, 1.0 - abs(pos - 0.5) * 1.6)
                    Circle()
                        .fill(Color.piAccent.opacity(reduceMotion ? 0.65 : glow))
                        .frame(width: 3.5 * scale, height: 3.5 * scale)
                }
            }
        }
        .frame(width: 18 * scale, height: 8 * scale)
        .accessibilityHidden(true)
    }
}

/// Fresh agent card shown while busy before this turn has produced an assistant message.
struct WorkingAgentRow: View {
    let activity: String
    var activityKind: String = ""
    var startedAtMs: Int? = nil
    var onOpenActivity: (() -> Void)? = nil
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSChatRoleHeader(
                role: .agent,
                name: settings.t("role.assistant"),
                scale: scale,
                running: true,
                dotsIdentifier: "activity.dots"
            )
            RunningActivityLine(
                activity: activity,
                kind: activityKind,
                startedAtMs: startedAtMs,
                onTap: onOpenActivity
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.working")
    }
}
