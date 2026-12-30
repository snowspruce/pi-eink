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

private struct TranscriptContentHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct MessageViewportPreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Applies scroll tracking on iOS 18 / macOS 15+, where scroll phase and geometry are
/// available. On older systems the transcript falls back to preference-based tracking.
private struct ScrollFollowModifier: ViewModifier {
    @Binding var distanceFromBottom: CGFloat
    @Binding var userScrolling: Bool
    @Binding var viewportHeight: CGFloat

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
                    geometry.containerSize.height
                } action: { _, newHeight in
                    if abs(viewportHeight - newHeight) > 0.5 {
                        viewportHeight = newHeight
                    }
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    // `containerSize` already excludes the scroll view's safe-area
                    // insets; the visible content bottom therefore includes the top
                    // inset (not minus the bottom inset, which made the bottom
                    // baseline read 2×inset and broke follow-mode thresholds).
                    let visibleBottom = geometry.contentOffset.y
                        + geometry.containerSize.height
                        + geometry.contentInsets.top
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

struct CompletedTurnActivity: Equatable {
    let assistantId: String
    let summary: String
    let elapsedMs: Int?
}

struct TranscriptScrollView: View {
    @ObservedObject var vm: SessionViewModel
    let onOpenBgLog: (PiKit.BackgroundTask) -> Void
    let onOpenSubagent: ((PiKit.SubagentRun) -> Void)?
    let onOpenActivity: () -> Void
    let onOpenFilesSwipe: (() -> Void)?
    let onOpenDocument: ((String) -> Void)?
    let onFork: ((Message) -> Void)?

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    @Environment(\.piReduceMotion) private var reduceMotion

    @State private var isFollowing = true
    @State private var userScrolling = false
    @State private var distanceFromBottom: CGFloat = .greatestFiniteMagnitude
    @State private var nearTop = false
    @State private var anchorEligible = true
    @State private var autoLoadingOlder = false
    @State private var unreadWhileAway = false
    @State private var lastSeenTailId: String?
    @State private var modernScrollAPI = false
    @State private var railActiveInputId: String?
    @State private var railHideTask: Task<Void, Never>?
    @State private var railJumpTask: Task<Void, Never>?
    @State private var railScrollOffset: CGFloat = 0
    @State private var railPinnedToEnd = true
    @State private var railDragY: CGFloat?
    @State private var railLensY: CGFloat?
    @State private var railCurrentInputId: String?
    @State private var railTouchMode: RailTouchMode?
    @State private var railTouchStartOffset: CGFloat = 0
    @State private var railTouchTranslation: CGFloat = 0
    @State private var lastRailHapticAt: TimeInterval = 0
    @State private var railHoldTask: Task<Void, Never>?
    @State private var railEdgeTask: Task<Void, Never>?
    @State private var railEdgeDirection = 0
    @State private var autoLoadingNewer = false
    @State private var useStaticTranscriptStack = false
    @State private var repinTask: Task<Void, Never>?
    @State private var scrollViewportHeight: CGFloat = 0
    @State private var scrollContentHeight: CGFloat = 0

    private let bottomID = "pi.transcript.bottom"
    private static let transcriptStackSpacing: CGFloat = 32

    init(
        vm: SessionViewModel,
        onOpenBgLog: @escaping (PiKit.BackgroundTask) -> Void = { _ in },
        onOpenSubagent: ((PiKit.SubagentRun) -> Void)? = nil,
        onOpenActivity: @escaping () -> Void = {},
        onOpenFilesSwipe: (() -> Void)? = nil,
        onOpenDocument: ((String) -> Void)? = nil,
        onFork: ((Message) -> Void)? = nil
    ) {
        self.vm = vm
        self.onOpenBgLog = onOpenBgLog
        self.onOpenSubagent = onOpenSubagent
        self.onOpenActivity = onOpenActivity
        self.onOpenFilesSwipe = onOpenFilesSwipe
        self.onOpenDocument = onOpenDocument
        self.onFork = onFork
        _useStaticTranscriptStack = State(
            initialValue: Self.requiresStaticTranscriptStack(
                vm.messages.filter { $0.hasVisibleContent }
            )
        )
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
            let forkableIds = Self.forkableAssistantIds(visible)
            let completedActivity = completedTurnActivity
            let artifactsByAssistant = vm.artifactsByAssistant()
            ScrollViewReader { proxy in
                ZStack(alignment: .trailing) {
                ScrollView {
                    Group {
                        if useStaticTranscriptStack {
                            VStack(alignment: .leading, spacing: Self.transcriptStackSpacing) {
                                transcriptContent(
                                    visible: visible,
                                    forkableIds: forkableIds,
                                    completedActivity: completedActivity,
                                    artifactsByAssistant: artifactsByAssistant,
                                    proxy: proxy
                                )
                            }
                        } else {
                            LazyVStack(alignment: .leading, spacing: Self.transcriptStackSpacing) {
                                transcriptContent(
                                    visible: visible,
                                    forkableIds: forkableIds,
                                    completedActivity: completedActivity,
                                    artifactsByAssistant: artifactsByAssistant,
                                    proxy: proxy
                                )
                            }
                        }
                    }
                    .padding(.horizontal, DSSpacing.gutter)
                    .padding(.top, 14)
                    .padding(.bottom, 20)
                    .frame(maxWidth: contentMax, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .preference(
                                    key: ScrollTopPreferenceKey.self,
                                    value: geo.frame(in: .named("pi.transcript")).minY
                                )
                                .preference(
                                    key: TranscriptContentHeightPreferenceKey.self,
                                    value: geo.size.height
                                )
                        }
                    )
                }
                .coordinateSpace(name: "pi.transcript")
                .defaultScrollAnchor(visible.isEmpty ? .top : .bottom)
                .scrollDismissesKeyboard(.interactively)
                .modifier(
                    ScrollFollowModifier(
                        distanceFromBottom: $distanceFromBottom,
                        userScrolling: $userScrolling,
                        viewportHeight: $scrollViewportHeight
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
                .onPreferenceChange(TranscriptContentHeightPreferenceKey.self) { height in
                    guard height.isFinite else { return }
                    if abs(scrollContentHeight - height) > 0.5 {
                        scrollContentHeight = height
                    }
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
                .onPreferenceChange(MessageViewportPreferenceKey.self) { frames in
                    let viewport = outer.frame(in: .global)
                    let insets = outer.safeAreaInsets
                    updateRailCurrentInput(
                        frames: frames,
                        visibleTop: viewport.minY + insets.top,
                        visibleBottom: viewport.maxY - insets.bottom
                    )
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
                    refreshStaticTranscriptStack(vm.messages)
                    repinTask?.cancel()
                    repinTask = nil
                    lastSeenTailId = vm.messages.last?.id
                    railHideTask?.cancel()
                    railHideTask = nil
                    railJumpTask?.cancel()
                    railJumpTask = nil
                    railEdgeTask?.cancel()
                    railEdgeTask = nil
                    railEdgeDirection = 0
                    railHoldTask?.cancel()
                    railHoldTask = nil
                    railTouchMode = nil
                    railLensY = nil
                    railCurrentInputId = nil
                    railTouchStartOffset = 0
                    railTouchTranslation = 0
                    railDragY = nil
                    railActiveInputId = nil
                    railScrollOffset = 0
                    railPinnedToEnd = true
                }
                .onChange(of: vm.messages) { _, messages in
                    refreshStaticTranscriptStack(messages)
                }
                .onChange(of: vm.messages.last) { _, newLast in
                    // Initial load is anchored by `.defaultScrollAnchor(.bottom)`;
                    // calling scrollTo(bottomID) while LazyVStack heights are still
                    // estimated can land in a blank virtual gap on long sessions.
                    if vm.isDetachedWindow {
                        lastSeenTailId = newLast?.id
                        return
                    }
                    if lastSeenTailId == nil {
                        lastSeenTailId = newLast?.id
                        return
                    }
                    if isFollowing && !userScrolling {
                        if useStaticTranscriptStack {
                            proxy.scrollTo(bottomID, anchor: .bottom)
                        } else if needsCardVisibilityRepin {
                            // LazyVStack follows normal appends via .defaultScrollAnchor(.bottom);
                            // only repin on message growth when an interactive approval/ask/ui
                            // card must stay reachable above the keyboard.
                            scheduleRepin(proxy: proxy, delayMs: 30)
                        }
                    } else if !isFollowing, let newLast, newLast.id != lastSeenTailId {
                        unreadWhileAway = true
                    }
                    lastSeenTailId = newLast?.id
                }
                .onChange(of: liveTailSignature) { _, _ in
                    cardsChanged(proxy: proxy)
                }
                .onChange(of: scrollViewportHeight) { oldHeight, newHeight in
                    guard oldHeight > 0, newHeight > 0, abs(oldHeight - newHeight) > 0.5 else { return }
                    // Keyboard/inset shrinks the viewport: keep the tail pinned. A growing
                    // viewport (keyboard hides, composer shrinks after send) needs no
                    // scrollTo — that was the iOS 27 blank-after-send trigger.
                    guard newHeight < oldHeight else { return }
                    scheduleRepin(proxy: proxy, delayMs: 80)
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
                .onDisappear {
                    // Do not mutate @State here: presenting execution detail as a
                    // fullScreenCover triggers onDisappear and a state update during
                    // the transition cancels the presentation. Clear stale preview
                    // state in onAppear instead; the 2s hide task still expires.
                    railHideTask?.cancel()
                    railJumpTask?.cancel()
                    railEdgeTask?.cancel()
                    railHoldTask?.cancel()
                }
                if let onOpenFilesSwipe {
                    // Edge swipe opens the project file browser. Kept below the input
                    // rail so touches on the rail reach its 44pt target instead of
                    // being swallowed by this transparent trailing strip.
                    Color.clear
                        .frame(width: 24)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 24)
                                .onEnded { value in
                                    if value.translation.width < -40 {
                                        onOpenFilesSwipe()
                                    }
                                }
                        )
                        .accessibilityHidden(true)
                }
                if !userInputs.isEmpty {
                    inputMinimap(proxy: proxy, viewport: outer.size)
                }
                }
            }
        }
    }

    /// Fork is only meaningful on the final assistant reply of a turn: forking an
    /// earlier tool-use assistant message would discard the rest of the answer. Track
    /// the last visible assistant between consecutive user messages.
    private static func forkableAssistantIds(_ visible: [Message]) -> Set<String> {
        var out = Set<String>()
        var pending: String?
        for message in visible {
            switch message.role {
            case .user:
                if let pending { out.insert(pending) }
                pending = nil
            case .assistant:
                pending = message.id
            default:
                break
            }
        }
        if let pending { out.insert(pending) }
        return out
    }

    /// LazyVStack's height estimation can park the viewport in a blank virtual gap
    /// when a single row is extremely tall (thousands of lines). Use a fully-measured
    /// VStack only for that pathological shape; normal transcripts keep the
    /// virtualized stack (lazy rows/images and lower memory on long sessions).
    /// Cached by `refreshStaticTranscriptStack` on message changes so scroll-frame
    /// body re-evaluations never recompute `plainText` for every loaded row.
    private static func requiresStaticTranscriptStack(_ visible: [Message]) -> Bool {
        var total = 0
        for message in visible {
            let count = message.plainText.count
            if count > 20_000 { return true }
            total += count
            if total > 40_000 { return true }
        }
        return false
    }

    private func refreshStaticTranscriptStack(_ messages: [Message]) {
        let next = Self.requiresStaticTranscriptStack(
            messages.filter { $0.hasVisibleContent }
        )
        if useStaticTranscriptStack != next {
            useStaticTranscriptStack = next
        }
    }

    /// Two-line rolling viewport body: multi-line tail of streamed assistant text
    /// (never thinking) when the server provides it.
    private var liveBodyText: String? {
        guard let body = vm.sessionInfo.liveBody?.trimmingCharacters(in: .whitespacesAndNewlines),
              !body.isEmpty else { return nil }
        return body
    }

    /// Two-line rolling viewport body while a tool executes: tail of streamed tool
    /// output from the bridge (bash/tool_execution_update).
    private var liveToolTextValue: String? {
        guard let body = vm.sessionInfo.liveToolText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !body.isEmpty else { return nil }
        return body
    }

    /// One-line fallback / fixed placeholder for the activity card viewport: live
    /// model text when available (older servers without liveBody), otherwise a stable
    /// localized placeholder so the row height never jumps. The pick is deterministic
    /// per run (run start / last user timestamp).
    private var liveStatusLine: String {
        let raw = (vm.sessionInfo.liveText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty && !vm.sessionInfo.liveTextPlaceholder {
            let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            return collapsed.count > 80 ? String(collapsed.prefix(79)) + "…" : collapsed
        }
        let placeholders = (1...5).map { settings.t("activity.live.placeholder.\($0)") }
        let seed = vm.busySinceMs
            ?? vm.messages.last(where: { $0.role == .user })?.timestamp
            ?? 0
        return placeholders[abs(seed) % placeholders.count]
    }

    @ViewBuilder
    private func transcriptContent(visible: [Message],
                                   forkableIds: Set<String>,
                                   completedActivity: CompletedTurnActivity?,
                                   artifactsByAssistant: [String: [TurnArtifact]],
                                   proxy: ScrollViewProxy) -> some View {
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
                    liveText: message.id == runningAssistantId ? liveStatusLine : "",
                    liveBody: message.id == runningAssistantId ? liveBodyText : nil,
                    liveToolText: message.id == runningAssistantId ? liveToolTextValue : nil,
                    completedActivity: message.id == completedActivity?.assistantId
                        ? completedActivity?.summary : nil,
                    completedActivityElapsedMs: message.id == completedActivity?.assistantId
                        ? completedActivity?.elapsedMs : nil,
                    artifacts: message.role == .assistant
                        ? (artifactsByAssistant[message.id] ?? [])
                        : [],
                    onOpenActivity: onOpenActivity,
                    onOpenDocument: onOpenDocument,
                    forkDisabled: !vm.sessionInfo.canWrite || vm.sessionInfo.busy
                        || vm.busyAction != nil,
                    onFork: vm.sessionInfo.live
                        ? onFork.map { handler in { handler(message) } }
                        : nil,
                    showsFork: sessionIdleForFork && onFork != nil
                        && forkableIds.contains(message.id)
                )
                .equatable()
                .id(message.id)
                .background(alignment: .top) {
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: MessageViewportPreferenceKey.self,
                            value: [
                                message.id: geo.frame(in: .global)
                            ]
                        )
                    }
                }
            }
        }
        if vm.showsLiveTailState && vm.sessionInfo.busy && runningAssistantId == nil {
            WorkingAgentRow(
                activity: activityText,
                activityKind: activityKind,
                startedAtMs: vm.busySinceMs,
                liveText: liveStatusLine,
                liveBody: liveBodyText,
                liveToolText: liveToolTextValue,
                onOpenActivity: onOpenActivity
            )
        }
        if vm.showsLiveTailState {
            RuntimeCardsSection(vm: vm, onOpenBgLog: onOpenBgLog, onOpenSubagent: onOpenSubagent)
            askCardsSection
            approvalCardSection
            uiDialogSection
        }
        bottomAnchor
    }

    // MARK: - User input minimap

    private func localInputItem(for message: Message) -> UserInputMinimapItem? {
        guard message.role == .user else { return nil }
        let text = message.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasImage = message.blocks.contains { block in
            if case .image = block { return true }
            return false
        }
        guard !text.isEmpty || hasImage else { return nil }
        let limit = 280
        let scalars = text.unicodeScalars
        let truncated = scalars.count > limit
        let preview = truncated
            ? String(String.UnicodeScalarView(scalars.prefix(limit)))
            : text
        return UserInputMinimapItem(
            id: message.id,
            preview: preview,
            hasImage: hasImage,
            truncated: truncated
        )
    }

    /// Prefer the whole-session outline (compact index) so every human input has a
    /// marker even when its message body has not been lazily loaded into memory yet.
    private var userInputs: [UserInputMinimapItem] {
        var loaded: [String: Message] = [:]
        for message in vm.messages where message.role == .user {
            loaded[message.id] = message
        }
        var out: [UserInputMinimapItem] = []
        var seen = Set<String>()
        for item in vm.inputOutline where seen.insert(item.id).inserted {
            if let message = loaded[item.id] {
                let text = message.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasImage = message.blocks.contains { block in
                    if case .image = block { return true }
                    return false
                } || item.hasImage
                out.append(UserInputMinimapItem(
                    id: item.id,
                    preview: text.isEmpty ? item.preview : text,
                    hasImage: hasImage,
                    truncated: text.isEmpty ? item.truncated : false
                ))
            } else {
                out.append(UserInputMinimapItem(
                    id: item.id,
                    preview: item.preview,
                    hasImage: item.hasImage,
                    truncated: item.truncated
                ))
            }
        }
        // A just-appended user message may arrive before the outline refresh completes.
        for message in vm.messages where message.role == .user && !seen.contains(message.id) {
            guard let item = localInputItem(for: message) else { continue }
            seen.insert(message.id)
            out.append(item)
        }
        if out.isEmpty {
            out = vm.messages.filter { $0.role == .user }.compactMap { localInputItem(for: $0) }
        }
        return out
    }

    private var activeRailIndex: Int? {
        guard let id = railActiveInputId else { return nil }
        return userInputs.firstIndex(where: { $0.id == id })
    }

    /// Right-edge floating markers: one short rounded horizontal tick per human input.
    /// Vertical spacing is clamped to [12, 28]pt center-to-center; when even the minimum
    /// spacing cannot fit, the rail becomes a clipped sliding window over all ticks.
    /// Touch/drag previews the visible tick; at the top/bottom edge the strip auto-slides
    /// to reveal hidden inputs; release either scrolls to a loaded row or lazily loads a
    /// bounded window around an unloaded one.
    @ViewBuilder
    private func inputMinimap(proxy: ScrollViewProxy, viewport: CGSize) -> some View {
        let inputs = userInputs
        let layout = UserInputMinimapLayout(count: inputs.count, viewportHeight: viewport.height)
        let offset = layout.clampedOffset(railPinnedToEnd ? layout.maxOffset : railScrollOffset)
        let activeIndex = railActiveInputId.flatMap { id in
            inputs.firstIndex(where: { $0.id == id })
        }
        let currentIndex: Int? = (isFollowing && !vm.isDetachedWindow)
            ? inputs.indices.last
            : railCurrentInputId.flatMap { id in
                inputs.firstIndex(where: { $0.id == id })
            }
        let previewWidth = min(280, max(160, viewport.width - 72))
        let bubbleOffset = activeIndex.map { index in
            layout.visibleCenterY(index: index, offset: offset) - layout.railHeight / 2
        } ?? 0
        ZStack(alignment: .trailing) {
            if let index = activeIndex, inputs.indices.contains(index) {
                InputPreviewBubble(input: inputs[index], scale: scale, width: previewWidth)
                    .padding(.trailing, UserInputMinimapLayout.railWidth + DSSpacing.sm)
                    .offset(y: bubbleOffset)
                    .allowsHitTesting(false)
            }
            UserInputMinimapRail(
                inputs: inputs,
                layout: layout,
                scrollOffset: offset,
                activeIndex: activeIndex,
                currentIndex: currentIndex,
                lensY: railLensY,
                scale: scale,
                onChanged: { y, translation in
                    railTouchChanged(
                        localY: y,
                        translation: translation,
                        layout: layout,
                        inputs: inputs
                    )
                },
                onEnded: { y, translation in
                    railTouchEnded(
                        localY: y,
                        translation: translation,
                        layout: layout,
                        inputs: inputs,
                        proxy: proxy
                    )
                },
                onStep: { delta in
                    railStepped(delta: delta, layout: layout, inputs: inputs, proxy: proxy)
                }
            )
            .onChange(of: currentIndex, initial: true) { _, index in
                revealRailCurrent(index: index, layout: layout)
            }
        }
        .frame(
            width: activeIndex == nil
                ? UserInputMinimapLayout.railWidth
                : previewWidth + UserInputMinimapLayout.railWidth + DSSpacing.sm,
            height: layout.railHeight,
            alignment: .trailing
        )
    }

    private func updateRailCurrentInput(frames: [String: CGRect],
                                         visibleTop: CGFloat,
                                         visibleBottom: CGFloat) {
        guard !frames.isEmpty, visibleBottom > visibleTop else { return }
        // The topmost row that still intersects the visible reading area. Rows kept
        // above the viewport by LazyVStack (or hidden behind the header) must not win;
        // otherwise the highlighted rail tick lags one full turn while scrolling.
        var topId: String?
        var topMinY = CGFloat.greatestFiniteMagnitude
        for (id, frame) in frames where frame.maxY > visibleTop && frame.minY < visibleBottom {
            if frame.minY < topMinY {
                topMinY = frame.minY
                topId = id
            }
        }
        guard let topId, let topIndex = vm.messages.firstIndex(where: { $0.id == topId }) else { return }
        var candidate: String?
        if let previous = vm.messages[...topIndex].last(where: {
            $0.role == .user && $0.hasVisibleContent
        }) {
            candidate = previous.id
        } else if let next = vm.messages[topIndex...].first(where: {
            $0.role == .user && $0.hasVisibleContent
        }) {
            candidate = next.id
        }
        if railCurrentInputId != candidate {
            railCurrentInputId = candidate
        }
    }

    private func revealRailCurrent(index: Int?, layout: UserInputMinimapLayout) {
        guard let index else { return }
        if isFollowing && !vm.isDetachedWindow {
            railPinnedToEnd = true
            railScrollOffset = layout.maxOffset
            return
        }
        let current = layout.clampedOffset(railPinnedToEnd ? layout.maxOffset : railScrollOffset)
        railPinnedToEnd = false
        guard layout.scrollable else {
            railScrollOffset = 0
            return
        }
        railScrollOffset = current
        let visibleY = layout.visibleCenterY(index: index, offset: current)
        let margin = UserInputMinimapLayout.markerHeight * 2
        if visibleY < margin || visibleY > layout.railHeight - margin {
            railScrollOffset = layout.clampedOffset(
                layout.centerY(index: index) - layout.railHeight / 2
            )
        }
    }

    private func railTouchChanged(localY: CGFloat, translation: CGFloat,
                                  layout: UserInputMinimapLayout,
                                  inputs: [UserInputMinimapItem]) {
        let y = min(max(localY, 0), layout.railHeight)
        let began = railTouchMode == nil
        if began {
            railHideTask?.cancel()
            railHideTask = nil
            railTouchMode = .undecided
            railTouchStartOffset = layout.clampedOffset(
                railPinnedToEnd ? layout.maxOffset : railScrollOffset
            )
            railTouchTranslation = translation
            startRailHoldTimer(layout: layout, inputs: inputs)
        }
        railLensY = y
        railTouchTranslation = translation
        let mode = began ? RailTouchMode.undecided : (railTouchMode ?? .undecided)
        switch mode {
        case .undecided:
            guard abs(translation) > UserInputMinimapLayout.touchSlop else { return }
            railHoldTask?.cancel()
            railHoldTask = nil
            railTouchMode = .browse
            stopRailEdgeScroll()
            railActiveInputId = nil
            railPinnedToEnd = false
            railScrollOffset = layout.clampedOffset(railTouchStartOffset - translation)
        case .browse:
            railPinnedToEnd = false
            railScrollOffset = layout.clampedOffset(railTouchStartOffset - translation)
        case .scrub:
            railDragY = y
            let current = layout.clampedOffset(railPinnedToEnd ? layout.maxOffset : railScrollOffset)
            selectRailInput(atLocalY: y, layout: layout, inputs: inputs, offset: current, haptic: true)
            updateRailEdgeScroll(localY: y, layout: layout, inputs: inputs)
        }
    }

    private func railTouchEnded(localY: CGFloat, translation: CGFloat,
                                layout: UserInputMinimapLayout,
                                inputs: [UserInputMinimapItem], proxy: ScrollViewProxy) {
        railHoldTask?.cancel()
        railHoldTask = nil
        let mode = railTouchMode ?? .undecided
        railTouchMode = nil
        railLensY = nil
        defer { railTouchTranslation = 0 }
        let y = min(max(localY, 0), layout.railHeight)
        let current = layout.clampedOffset(railPinnedToEnd ? layout.maxOffset : railScrollOffset)
        switch mode {
        case .scrub:
            stopRailEdgeScroll()
            railDragY = nil
            let index = layout.index(atLocalY: y, offset: current)
            guard inputs.indices.contains(index) else { return }
            railPinnedToEnd = false
            railScrollOffset = current
            jumpToInput(inputs[index], proxy: proxy)
        case .browse:
            stopRailEdgeScroll()
            railDragY = nil
            railActiveInputId = nil
            railPinnedToEnd = false
            railScrollOffset = layout.clampedOffset(railTouchStartOffset - translation)
        case .undecided:
            stopRailEdgeScroll()
            railDragY = nil
            if abs(translation) > UserInputMinimapLayout.touchSlop {
                railActiveInputId = nil
                railPinnedToEnd = false
                railScrollOffset = layout.clampedOffset(railTouchStartOffset - translation)
                return
            }
            let index = layout.index(atLocalY: y, offset: current)
            guard inputs.indices.contains(index) else { return }
            jumpToInput(inputs[index], proxy: proxy)
        }
    }

    private func startRailHoldTimer(layout: UserInputMinimapLayout,
                                    inputs: [UserInputMinimapItem]) {
        railHoldTask?.cancel()
        railHoldTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UserInputMinimapLayout.longPressDelayNs)
            guard !Task.isCancelled, railTouchMode == .undecided,
                  abs(railTouchTranslation) <= UserInputMinimapLayout.touchSlop,
                  let y = railLensY else { return }
            let current = layout.clampedOffset(
                railPinnedToEnd ? layout.maxOffset : railScrollOffset
            )
            railPinnedToEnd = false
            railScrollOffset = current
            railTouchMode = .scrub
            railDragY = y
            selectRailInput(atLocalY: y, layout: layout, inputs: inputs, offset: current, haptic: false)
            if railActiveInputId != nil {
                playRailSelectionHaptic(tag: "transcript.inputRail.scrub")
            }
            updateRailEdgeScroll(localY: y, layout: layout, inputs: inputs)
        }
    }

    private func selectRailInput(atLocalY y: CGFloat, layout: UserInputMinimapLayout,
                                 inputs: [UserInputMinimapItem], offset: CGFloat,
                                 haptic: Bool) {
        let index = layout.index(atLocalY: y, offset: offset)
        guard inputs.indices.contains(index) else { return }
        let id = inputs[index].id
        guard railActiveInputId != id else { return }
        railActiveInputId = id
        if haptic {
            playRailSelectionHaptic(tag: "transcript.inputRail.tick")
        }
    }

    private func playRailSelectionHaptic(tag: String) {
        let now = Date().timeIntervalSinceReferenceDate
        guard now - lastRailHapticAt >= 0.09 else { return }
        lastRailHapticAt = now
        PlatformHaptics.play(.selection, tag: tag)
    }

    private func railStepped(delta: Int, layout: UserInputMinimapLayout,
                             inputs: [UserInputMinimapItem], proxy: ScrollViewProxy) {
        guard !inputs.isEmpty else { return }
        let current = layout.clampedOffset(railPinnedToEnd ? layout.maxOffset : railScrollOffset)
        let base = activeRailIndex
            ?? layout.index(atLocalY: layout.railHeight / 2, offset: current)
        let target = min(max(base + delta, 0), inputs.count - 1)
        if layout.scrollable {
            let visibleY = layout.visibleCenterY(index: target, offset: current)
            let margin = UserInputMinimapLayout.markerHeight
            if visibleY < margin || visibleY > layout.railHeight - margin {
                railPinnedToEnd = false
                railScrollOffset = layout.clampedOffset(
                    layout.centerY(index: target) - layout.railHeight / 2
                )
            } else if railPinnedToEnd {
                railPinnedToEnd = false
                railScrollOffset = current
            }
        }
        jumpToInput(inputs[target], proxy: proxy)
    }

    private func stopRailEdgeScroll() {
        railEdgeTask?.cancel()
        railEdgeTask = nil
        railEdgeDirection = 0
    }

    private func updateRailEdgeScroll(localY: CGFloat, layout: UserInputMinimapLayout,
                                      inputs: [UserInputMinimapItem]) {
        guard layout.scrollable else {
            stopRailEdgeScroll()
            return
        }
        let band = min(max(22, layout.spacing * 1.5), layout.railHeight / 2)
        let direction = localY <= band ? -1 : (localY >= layout.railHeight - band ? 1 : 0)
        guard direction != 0 else {
            stopRailEdgeScroll()
            return
        }
        guard direction != railEdgeDirection || railEdgeTask == nil else { return }
        railEdgeTask?.cancel()
        railEdgeDirection = direction
        let startOffset = layout.clampedOffset(railPinnedToEnd ? layout.maxOffset : railScrollOffset)
        railEdgeTask = Task { @MainActor in
            var offset = startOffset
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000)
                if Task.isCancelled { break }
                guard let currentY = railDragY else { break }
                let next = layout.clampedOffset(offset + CGFloat(direction) * layout.spacing)
                if abs(next - offset) < 0.5 { break }
                offset = next
                railPinnedToEnd = false
                railScrollOffset = offset
                let index = layout.index(atLocalY: currentY, offset: offset)
                if inputs.indices.contains(index), railActiveInputId != inputs[index].id {
                    railActiveInputId = inputs[index].id
                }
            }
            if !Task.isCancelled {
                railEdgeDirection = 0
                railEdgeTask = nil
            }
        }
    }

    private func jumpToInput(_ input: UserInputMinimapItem, proxy: ScrollViewProxy) {
        railHideTask?.cancel()
        railHideTask = nil
        railJumpTask?.cancel()
        railJumpTask = nil
        railActiveInputId = input.id
        setFollowing(false)
        vm.cancelPendingWindowLoad()
        let target = input.id
        let reduce = reduceMotion
        let alreadyLoaded = vm.messages.contains(where: { $0.id == target })
        railJumpTask = Task { @MainActor in
            if !alreadyLoaded {
                let loaded = await vm.loadWindow(around: target)
                guard loaded, !Task.isCancelled else {
                    if !Task.isCancelled { scheduleRailHide() }
                    return
                }
                await Task.yield()
            }
            guard !Task.isCancelled else { return }
            // LazyVStack estimates unrealized row heights; a single scrollTo across
            // very tall messages can land far off target. Re-issue after rows realize.
            for attempt in 0..<4 {
                if attempt > 0 {
                    try? await Task.sleep(nanoseconds: 80_000_000)
                }
                if Task.isCancelled { return }
                if attempt == 3 {
                    piWithAnimation(reduce) {
                        proxy.scrollTo(target, anchor: .top)
                    }
                } else {
                    proxy.scrollTo(target, anchor: .top)
                }
            }
            if !Task.isCancelled { scheduleRailHide() }
        }
    }

    private func scheduleRailHide() {
        railHideTask?.cancel()
        railHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            railActiveInputId = nil
            railHideTask = nil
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

    @ViewBuilder
    private var uiDialogSection: some View {
        if let dialog = vm.sessionInfo.uiDialog {
            UiDialogCardView(
                dialog: dialog,
                isBusy: vm.busyAction != nil,
                isSubmitting: vm.busyAction == "uianswer:\(dialog.id)",
                onRespond: { value, cancel in
                    let current = dialog
                    Task { await vm.answerUiDialog(current, value: value, cancel: cancel) }
                }
            )
        }
    }

    /// Web-mobile parity: only the current turn's latest assistant message carries the
    /// live activity line; earlier turns stay compact and tool/thinking blocks are hidden.
    private var visibleMessages: [Message] {
        vm.messages.filter { $0.hasVisibleContent }
    }

    private var runningAssistantId: String? {
        guard vm.showsLiveTailState, vm.sessionInfo.busy else { return nil }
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

    /// Fork is only offered once the current run has ended (bridge idle, no pending
    /// decision/approval/dialog), never while a reply is still streaming.
    private var sessionIdleForFork: Bool {
        vm.sessionInfo.live
            && !vm.sessionInfo.busy
            && vm.sessionInfo.effectiveRunPhase == "idle"
            && vm.sessionInfo.waitingForUser == nil
            && vm.sessionInfo.uiDialog == nil
            && !vm.sessionInfo.pending
    }

    private static func compactToolSummary(name: String, arguments: String) -> String {
        let raw = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        var detail = raw
        if let data = raw.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            detail = ""
            var found = false
            if let questions = object["questions"] as? [[String: Any]], let first = questions.first {
                for key in ["question", "header"] {
                    if let value = first[key] as? String,
                       !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        detail = value
                        found = true
                        break
                    }
                }
            }
            if !found, let queries = object["queries"] as? [String],
               let first = queries.first, !first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                detail = first
                found = true
            }
            if !found {
                for key in ["command", "path", "file_path", "pattern", "query", "url", "description"] {
                    if let value = object[key] as? String,
                       !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        detail = value
                        found = true
                        break
                    }
                }
            }
            if !found {
                for key in object.keys.sorted() {
                    if let value = object[key] as? String,
                       !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        detail = value
                        break
                    }
                }
            }
        }
        let flat = detail.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let clipped = flat.count > 80 ? String(flat.prefix(80)) + "…" : flat
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty { return clipped }
        return clipped.isEmpty ? trimmedName : "\(trimmedName) \(clipped)"
    }

    /// After a turn finishes the running card is kept in place as a static execution
    /// summary; tapping it still opens the full execution trace for the last turn.
    private var completedTurnActivity: CompletedTurnActivity? {
        guard vm.showsLiveTailState, !vm.sessionInfo.busy else { return nil }
        let all = vm.messages
        guard let userIndex = all.lastIndex(where: { $0.role == .user }) else { return nil }
        let visibleIds = Set(visibleMessages.map(\.id))
        var assistantId: String?
        var thinkingCount = 0
        var toolCount = 0
        var resultCount = 0
        var lastTool = ""
        var elapsed: Int?
        for message in all[userIndex...] {
            switch message.role {
            case .assistant:
                if visibleIds.contains(message.id) { assistantId = message.id }
                if let ms = message.elapsedMs, ms >= 0 { elapsed = ms }
                for block in message.blocks {
                    switch block {
                    case .thinking(let text):
                        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            thinkingCount += 1
                        }
                    case .toolCall(let name, let arguments):
                        toolCount += 1
                        lastTool = Self.compactToolSummary(name: name, arguments: arguments)
                    case .text, .image, .unknown:
                        break
                    }
                }
            case .tool:
                let hasText = !message.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let hasImage = message.blocks.contains { block in
                    if case .image = block { return true }
                    return false
                }
                if hasText || hasImage {
                    resultCount += 1
                    if lastTool.isEmpty, let name = message.name, !name.isEmpty { lastTool = name }
                }
            default:
                break
            }
        }
        guard let assistantId else { return nil }
        var parts: [String] = []
        if !lastTool.isEmpty { parts.append(lastTool) }
        if thinkingCount > 0 { parts.append("\(settings.t("execution.thinking")) \(thinkingCount)") }
        if toolCount > 0 { parts.append("\(settings.t("execution.toolCall")) \(toolCount)") }
        if resultCount > 0 { parts.append("\(settings.t("execution.toolResult")) \(resultCount)") }
        guard !parts.isEmpty else { return nil }
        return CompletedTurnActivity(
            assistantId: assistantId,
            summary: parts.joined(separator: " · "),
            elapsedMs: elapsed
        )
    }

    /// Changes that add/remove rows at the live tail (working row, approval/ask/ui
    /// dialog, runtime cards) must re-pin or raise the unread indicator even when no
    /// message body changed.
    private var liveTailSignature: String {
        guard vm.showsLiveTailState else { return "hidden" }
        let approval = vm.cards.approval?.id ?? "-"
        let asks = vm.cards.ask.map(\.toolCallId).joined(separator: ",")
        let dialog = vm.sessionInfo.uiDialog?.id ?? "-"
        let busy = vm.sessionInfo.busy ? "1" : "0"
        let running = runningAssistantId ?? "-"
        let cards = [
            String(vm.cards.todos.count),
            String(vm.cards.workflows.count),
            String(vm.cards.subagents.count),
            String(vm.cards.bg.count),
        ].joined(separator: "|")
        return "\(busy)|\(running)|\(approval)|\(asks)|\(dialog)|\(cards)"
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
        } else if !vm.messages.isEmpty {
            if vm.isLoadingOlder || vm.isBackfillingVisibility {
                LoadingStateView(text: settings.t("transcript.loadingOlder"))
                    .padding(.top, DSSpacing.xxl)
            } else {
                EmptyStateView(
                    icon: .textBubble,
                    title: settings.t("session.hiddenOnly.title"),
                    message: settings.t("session.hiddenOnly.message")
                )
                .padding(.top, DSSpacing.xxl)
            }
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
        let hasUnread = unreadWhileAway || vm.hasNewLiveWhileDetached
        return Button {
            unreadWhileAway = false
            railJumpTask?.cancel()
            railJumpTask = nil
            railHideTask?.cancel()
            railHideTask = nil
            railHoldTask?.cancel()
            railHoldTask = nil
            railTouchMode = nil
            railLensY = nil
            railCurrentInputId = nil
            railTouchStartOffset = 0
            railTouchTranslation = 0
            stopRailEdgeScroll()
            railDragY = nil
            railActiveInputId = nil
            railPinnedToEnd = true
            railScrollOffset = 0
            let wasDetached = vm.isDetachedWindow
            vm.cancelPendingWindowLoad()
            vm.exitDetachedWindow()
            setFollowing(true)
            if wasDetached {
                Task { @MainActor in
                    await Task.yield()
                    for attempt in 0..<4 {
                        if attempt > 0 {
                            try? await Task.sleep(nanoseconds: 80_000_000)
                        }
                        proxy.scrollTo(bottomID, anchor: .bottom)
                    }
                }
            } else {
                proxy.scrollTo(bottomID, anchor: .bottom)
            }
        } label: {
            DSIconView(icon: hasUnread ? .arrowDownCircleFill : .chevronDown, size: .regular, weight: .bold)
                .foregroundStyle(hasUnread ? Color.piAccent : Color.piTextPrimary)
                .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                .background(.regularMaterial)
                .clipShape(Circle())
                .dsShadow(DSShadow.floating)
                .padding(.trailing, DSSpacing.lg)
                .padding(.bottom, DSSpacing.cardInset)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hasUnread ? settings.t("transcript.newMessages") : settings.t("transcript.jumpBottom"))
        .accessibilityHint(settings.t("a11y.transcript.jumpBottom.hint"))
        .accessibilityIdentifier("transcript.jumpBottom")
    }

    // MARK: - Follow logic

    private func cardsChanged(proxy: ScrollViewProxy) {
        guard !vm.isDetachedWindow else { return }
        if isFollowing && !userScrolling {
            if useStaticTranscriptStack {
                proxy.scrollTo(bottomID, anchor: .bottom)
            } else if needsCardVisibilityRepin {
                scheduleRepin(proxy: proxy, delayMs: 30)
            }
        } else if !isFollowing {
            unreadWhileAway = true
        }
    }

    /// Approval/ask/ui cards are interactive and must stay above the composer/keyboard;
    /// normal chat appends rely on `.defaultScrollAnchor(.bottom)` instead of an
    /// explicit scrollTo(bottomID), which on iOS 27 can blank the transcript after send.
    private var needsCardVisibilityRepin: Bool {
        vm.cards.approval != nil || !vm.cards.ask.isEmpty || vm.sessionInfo.uiDialog != nil
    }

    /// True when the transcript already fits inside the viewport. A 1pt `bottomID`
    /// anchor is already visible in that case, and an explicit `scrollTo(bottomID)`
    /// on iOS 27 pushes short transcripts completely offscreen (blank page after
    /// opening/sending in a short session).
    private var transcriptFitsViewport: Bool {
        // Small overflow (<= 200pt) is still treated as "fits": on iOS 27 an explicit
        // scrollTo(bottomID) near the fit boundary can push the transcript offscreen
        // (blank page after sending). DefaultScrollAnchor already keeps the tail visible.
        scrollContentHeight > 0 && scrollViewportHeight > 0
            && scrollContentHeight <= scrollViewportHeight + 200
    }

    /// Re-pin the live tail after layout-only changes (keyboard/bottom inset/viewport
    /// shrink) or LazyVStack append; unlike the scroll-geometry observer this runs
    /// outside layout, avoiding scrollTo oscillation and keeping pending cards hit-testable.
    private func scheduleRepin(proxy: ScrollViewProxy, delayMs: UInt64) {
        guard isFollowing, !userScrolling, !vm.isDetachedWindow else { return }
        if transcriptFitsViewport { return }
        repinTask?.cancel()
        repinTask = Task { @MainActor in
            if delayMs > 0 {
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            } else {
                await Task.yield()
            }
            guard !Task.isCancelled, isFollowing, !userScrolling,
                  !vm.isDetachedWindow, !transcriptFitsViewport else { return }
            proxy.scrollTo(bottomID, anchor: .bottom)
        }
    }

    private func handleDistance(_ value: CGFloat, proxy: ScrollViewProxy) {
        if vm.isDetachedWindow {
            if vm.hasNewerHistory, value <= 120, userScrolling {
                maybeLoadNewer()
            }
            return
        }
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

    private func maybeLoadNewer() {
        guard vm.isDetachedWindow, vm.hasNewerHistory,
              !vm.isLoadingNewer, !autoLoadingNewer else { return }
        autoLoadingNewer = true
        Task { @MainActor in
            await vm.loadNewer()
            autoLoadingNewer = false
        }
    }

    private func handleScrollEnded() {
        if vm.isDetachedWindow {
            if vm.hasNewerHistory, distanceFromBottom <= 120 {
                maybeLoadNewer()
            }
            return
        }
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


private enum RailTouchMode {
    case undecided
    case browse
    case scrub
}

private struct UserInputMinimapItem: Identifiable, Equatable {
    let id: String
    let preview: String
    let hasImage: Bool
    let truncated: Bool
}

private struct UserInputMinimapLayout {
    static let railWidth: CGFloat = DSHitTarget.minimum
    /// Only the trailing strip claims touches; the leading part of the 44pt frame
    /// stays transparent to transcript scrolling/buttons/links underneath.
    static let touchWidth: CGFloat = 24
    static let trailingInset: CGFloat = DSSpacing.xxs
    static let markerWidth: CGFloat = 12
    static let markerHeight: CGFloat = 3
    static let activeMarkerWidth: CGFloat = 18
    static let activeMarkerHeight: CGFloat = 4
    /// Center-to-center spacing bounds between adjacent ticks.
    static let minSpacing: CGFloat = 12
    static let maxSpacing: CGFloat = 28
    static let maxRailHeight: CGFloat = 420
    /// Height reserved for the tallest (active) marker in layout math.
    static let layoutMarkerHeight: CGFloat = 4
    /// Long-press hold before a rail touch enters scrub/positioning mode.
    static let longPressDelayNs: UInt64 = 300_000_000
    /// Finger movement before the hold delay that turns the gesture into rail browsing.
    static let touchSlop: CGFloat = 6
    /// Finger-centered lens: ticks near the touch grow, distant ticks recede.
    static let lensRadius: CGFloat = 84
    static let lensMinScale: CGFloat = 0.70
    static let lensMaxScale: CGFloat = 1.45
    static let lensMinOpacity: CGFloat = 0.55

    let count: Int
    let spacing: CGFloat
    let contentHeight: CGFloat
    let railHeight: CGFloat
    let scrollable: Bool
    let maxOffset: CGFloat
    let contentTopInset: CGFloat

    init(count: Int, viewportHeight: CGFloat) {
        self.count = max(0, count)
        let available = viewportHeight > 0 ? viewportHeight : 420
        let maxHeight = min(Self.maxRailHeight, max(DSHitTarget.minimum, available * 0.52))
        if self.count <= 1 {
            spacing = Self.maxSpacing
            contentHeight = Self.layoutMarkerHeight
            railHeight = DSHitTarget.minimum
            scrollable = false
            maxOffset = 0
            contentTopInset = (railHeight - contentHeight) / 2
        } else {
            let fit = (maxHeight - Self.layoutMarkerHeight) / CGFloat(self.count - 1)
            spacing = min(Self.maxSpacing, max(Self.minSpacing, fit))
            contentHeight = CGFloat(self.count - 1) * spacing + Self.layoutMarkerHeight
            railHeight = max(DSHitTarget.minimum, min(maxHeight, contentHeight))
            scrollable = contentHeight > railHeight + 0.5
            maxOffset = max(0, contentHeight - railHeight)
            contentTopInset = scrollable ? 0 : (railHeight - contentHeight) / 2
        }
    }

    func clampedOffset(_ offset: CGFloat) -> CGFloat {
        guard scrollable else { return 0 }
        return min(max(offset, 0), maxOffset)
    }

    func centerY(index: Int) -> CGFloat {
        contentTopInset + CGFloat(index) * spacing + Self.layoutMarkerHeight / 2
    }

    func visibleCenterY(index: Int, offset: CGFloat) -> CGFloat {
        centerY(index: index) - (scrollable ? clampedOffset(offset) : 0)
    }

    func index(atLocalY y: CGFloat, offset: CGFloat) -> Int {
        guard count > 0 else { return 0 }
        let contentY = y + (scrollable ? clampedOffset(offset) : 0)
        let raw = (contentY - contentTopInset - Self.layoutMarkerHeight / 2) / max(spacing, 1)
        return min(max(Int(raw.rounded()), 0), count - 1)
    }

    func visibleIndices(offset: CGFloat, padding: CGFloat = 20) -> [Int] {
        guard count > 0 else { return [] }
        guard scrollable else { return Array(0..<count) }
        let current = clampedOffset(offset)
        let top = current - padding
        let bottom = current + railHeight + padding
        let first = Int(floor((top - contentTopInset - Self.layoutMarkerHeight / 2) / max(spacing, 1)))
        let last = Int(ceil((bottom - contentTopInset - Self.layoutMarkerHeight / 2) / max(spacing, 1)))
        let start = max(0, first)
        let end = min(count - 1, last)
        guard start <= end else { return [] }
        return Array(start...end)
    }
}

/// Trailing-edge touch region of the 44pt rail frame. Content behind the leading
/// 20pt remains interactive and the transcript still scrolls when a swipe starts there.
private struct RailTouchShape: Shape {
    let width: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(
            x: max(rect.minX, rect.maxX - width),
            y: rect.minY,
            width: min(width, rect.width),
            height: rect.height
        ))
    }
}

/// Interactive right-edge user-input navigator. The visible marks are short rounded
/// horizontal lines; only the trailing 24pt of the 44pt × railHeight frame is the
/// drag target (the leading 20pt stays transparent to the transcript) and the marker
/// strip clips into a sliding window when there are too many inputs to fit at the
/// minimum spacing.
private struct UserInputMinimapRail: View {
    let inputs: [UserInputMinimapItem]
    let layout: UserInputMinimapLayout
    let scrollOffset: CGFloat
    let activeIndex: Int?
    let currentIndex: Int?
    let lensY: CGFloat?
    let scale: CGFloat
    let onChanged: (CGFloat, CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat) -> Void
    let onStep: (Int) -> Void

    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        let indices = layout.visibleIndices(offset: scrollOffset)
        let edgeFade = layout.scrollable
            ? min(DSFade.railMaskLength, layout.railHeight * 0.3)
            : 0
        let topFade = (layout.scrollable && scrollOffset > 0.5) ? edgeFade : 0
        let bottomFade = (layout.scrollable && scrollOffset < layout.maxOffset - 0.5) ? edgeFade : 0
        ZStack(alignment: .topTrailing) {
            ForEach(indices, id: \.self) { index in
                let active = index == activeIndex
                let isCurrent = !active && index == currentIndex
                let centerY = layout.visibleCenterY(index: index, offset: scrollOffset)
                let proximity = railLensProximity(centerY: centerY, lensY: lensY)
                let lensScale = lensY == nil
                    ? 1.0
                    : UserInputMinimapLayout.lensMinScale
                        + (UserInputMinimapLayout.lensMaxScale - UserInputMinimapLayout.lensMinScale) * proximity
                let lensOpacity = lensY == nil
                    ? 1.0
                    : UserInputMinimapLayout.lensMinOpacity
                        + (1.0 - UserInputMinimapLayout.lensMinOpacity) * proximity
                let markerOpacity = (active || isCurrent)
                    ? max(lensOpacity, 0.8)
                    : lensOpacity
                let width = (active
                    ? UserInputMinimapLayout.activeMarkerWidth
                    : UserInputMinimapLayout.markerWidth) * lensScale
                let height = (active
                    ? UserInputMinimapLayout.activeMarkerHeight
                    : UserInputMinimapLayout.markerHeight) * lensScale
                let markerColor: Color = active
                    ? Color.piRailMarkerActive
                    : (isCurrent ? Color.piRailMarkerActive.opacity(0.6) : Color.piRailMarker)
                Capsule(style: .continuous)
                    .fill(markerColor.opacity(markerOpacity))
                    .frame(width: width, height: height)
                    .padding(.trailing, UserInputMinimapLayout.trailingInset)
                    .offset(y: centerY - height / 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: UserInputMinimapLayout.railWidth, height: layout.railHeight, alignment: .topTrailing)
        .clipped()
        .dsVerticalFadeMask(top: topFade, bottom: bottomFade)
        .contentShape(RailTouchShape(width: UserInputMinimapLayout.touchWidth))
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    onChanged(value.location.y, value.translation.height)
                }
                .onEnded { value in
                    onEnded(value.location.y, value.translation.height)
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(settings.t("transcript.inputRail.label")))
        .accessibilityValue(Text(accessibilityPositionValue))
        .accessibilityHint(Text(settings.t("transcript.inputRail.hint")))
        .accessibilityIdentifier("transcript.inputRail")
        .accessibilityAdjustableAction { direction in
            guard !inputs.isEmpty else { return }
            switch direction {
            case .increment:
                onStep(1)
            case .decrement:
                onStep(-1)
            @unknown default:
                break
            }
        }
    }

    private func railLensProximity(centerY: CGFloat, lensY: CGFloat?) -> CGFloat {
        guard let lensY else { return 0 }
        let distance = abs(centerY - lensY)
        guard distance < UserInputMinimapLayout.lensRadius else { return 0 }
        let t = 1 - distance / UserInputMinimapLayout.lensRadius
        return t * t * (3 - 2 * t)
    }

    private var accessibilityPositionValue: String {
        guard !inputs.isEmpty else { return "" }
        let anchor = activeIndex ?? currentIndex ?? layout.index(
            atLocalY: layout.railHeight / 2,
            offset: scrollOffset
        )
        let current = min(max(anchor + 1, 1), inputs.count)
        return "\(current)/\(inputs.count)"
    }
}

/// Floating preview of the currently touched user input.
private struct InputPreviewBubble: View {
    let input: UserInputMinimapItem
    let scale: CGFloat
    let width: CGFloat

    @EnvironmentObject private var settings: AppSettings

    private var previewText: String {
        let text = input.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
        return input.hasImage ? settings.t("transcript.inputRail.imageOnly") : ""
    }

    private var isLikelyTruncated: Bool {
        if input.truncated { return true }
        let lines = previewText.split(separator: "\n", omittingEmptySubsequences: false).count
        return lines > 10 || previewText.count > 420
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            HStack(spacing: DSSpacing.xs) {
                Text(settings.t("role.user"))
                    .font(piFont(11, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                if input.hasImage {
                    DSIconView(icon: .photo, size: .tiny)
                        .foregroundStyle(Color.piTextSecondary)
                }
                Spacer(minLength: 0)
            }
            Text(previewText)
                .font(piFont(13, scale: scale))
                .foregroundStyle(Color.piTextPrimary)
                .multilineTextAlignment(.leading)
                .lineLimit(10)
                .fixedSize(horizontal: false, vertical: true)
            if isLikelyTruncated {
                Text(settings.t("transcript.inputRail.previewTruncated"))
                    .font(piFont(10, weight: .medium, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
            }
        }
        .padding(DSSpacing.cardInset)
        .frame(width: width, alignment: .leading)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.field)
        .dsShadow(DSShadow.floating)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(settings.t("role.user")): \(previewText)"))
        .accessibilityIdentifier("transcript.inputPreview")
    }
}

private struct ActivityTapModifier: ViewModifier {
    let onTap: (() -> Void)?
    let hint: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if let onTap {
            Button(action: onTap) {
                content
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text(hint))
            .accessibilityIdentifier("activity.card")
        } else {
            content
        }
    }
}

/// Live “what is the agent doing now” card under the assistant message/header.
/// Phase label + pulse dots + elapsed on the fixed header row; below it a fixed
/// two-line viewport rolls streamed content bottom-up like the TUI (only the text
/// moves — the card itself keeps its size). Thinking content is never shown: the
/// viewport renders assistant text only, or the fixed placeholder when no text exists.
struct RunningActivityLine: View {
    let activity: String
    var kind: String = ""
    var startedAtMs: Int? = nil
    var liveText: String = ""
    var liveBody: String? = nil
    var liveToolText: String? = nil
    var onTap: (() -> Void)? = nil
    var isRunning: Bool = true
    var completedElapsedMs: Int? = nil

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
        if !isRunning { return settings.t("activity.detail.title") }
        switch resolvedKind {
        case "tool": return settings.t("activity.tool")
        case "thinking": return settings.t("activity.thinking")
        case "text": return settings.t("activity.text")
        default: return settings.t("activity.starting")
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

    /// Streamed content shown in the two-line viewport:
    /// - tool phase: streamed tool output tail, else tool name + args summary;
    /// - thinking/text/starting: assistant text tail only (never thinking), else the
    ///   fixed placeholder passed via `liveText`.
    private var rollingText: String {
        if !isRunning {
            let one = normalized
            return one.isEmpty ? settings.t("activity.detail.title") : one
        }
        if resolvedKind == "tool" {
            if let output = liveToolText?.trimmingCharacters(in: .whitespacesAndNewlines),
               !output.isEmpty {
                return output
            }
            if !toolName.isEmpty {
                return detailText.isEmpty ? toolName : "\(toolName) \(detailText)"
            }
            return normalized.isEmpty ? settings.t("activity.waiting") : normalized
        }
        if let body = liveBody?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
            return body
        }
        let one = liveText.trimmingCharacters(in: .whitespacesAndNewlines)
        return one.isEmpty ? settings.t("activity.waiting") : one
    }

    var body: some View {
        activityContent
            .modifier(ActivityTapModifier(
                onTap: onTap,
                hint: settings.t("activity.detail.hint")
            ))
    }

    private var activityContent: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            HStack(alignment: .center, spacing: DSSpacing.sm) {
                Text(phaseTitle)
                    .font(piFont(12, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineLimit(1)
                if isRunning {
                    WorkingPulseDots(scale: scale)
                }
                Spacer(minLength: 0)
                elapsedView
                if onTap != nil {
                    DSIconView(icon: .chevronRight, size: .tiny)
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
            if isRunning {
                ActivityRollingText(
                    text: rollingText,
                    monospaced: resolvedKind == "tool",
                    scale: scale,
                    identifier: "assistant.liveText"
                )
            } else {
                Text(rollingText)
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("assistant.liveText")
            }
        }
        .padding(.horizontal, DSSpacing.lg)
        .padding(.vertical, DSSpacing.sm)
        .frame(maxWidth: .infinity, minHeight: DSHitTarget.minimum, alignment: .leading)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.field)
    }

    @ViewBuilder
    private var elapsedView: some View {
        if isRunning, let start = startedAtMs, start > 0 {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let nowMs = Int(context.date.timeIntervalSince1970 * 1000)
                Text(TimeFormatting.elapsed(milliseconds: max(0, nowMs - start)))
                    .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                    .monospacedDigit()
                    .foregroundStyle(Color.piTextSecondary)
            }
        } else if !isRunning, let elapsed = completedElapsedMs, elapsed > 0 {
            Text(TimeFormatting.elapsed(milliseconds: elapsed))
                .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                .monospacedDigit()
                .foregroundStyle(Color.piTextSecondary)
        }
    }
}

/// Fixed two-line viewport inside the activity card. New content enters from the
/// bottom while the previous content exits upward (clipped, card stays put); Reduce
/// Motion swaps instantly. The newest tail is displayed (head truncation for long
/// lines), so streaming text/tool output always reads like a TUI's bottom line.
private struct ActivityRollingText: View {
    let text: String
    let monospaced: Bool
    let scale: CGFloat
    let identifier: String
    @Environment(\.piReduceMotion) private var reduceMotion

    private var fontSize: CGFloat {
        PiFontMetrics.fontSize(base: 12, scale: scale, design: monospaced ? .monospaced : .default)
    }

    private var viewportHeight: CGFloat {
        (fontSize * 1.36).rounded(.up) * 2
    }

    /// Keep at most the last two explicit lines; SwiftUI head-truncates an
    /// over-long line so the newest tail stays visible inside the same box.
    private var displayText: String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        if lines.count > 2 {
            return lines.suffix(2).joined(separator: "\n")
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Text(displayText)
                .font(piFont(12, design: monospaced ? .monospaced : .default, scale: scale))
                .foregroundStyle(Color.piTextPrimary)
                .lineLimit(2)
                .truncationMode(.head)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: viewportHeight, maxHeight: viewportHeight, alignment: .bottomLeading)
                .id(text)
                .transition(reduceMotion ? .identity : .asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .top).combined(with: .opacity)
                ))
        }
        .frame(maxWidth: .infinity, minHeight: viewportHeight, maxHeight: viewportHeight, alignment: .bottomLeading)
        .clipped()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: text)
        .accessibilityIdentifier(identifier)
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

/// Smooth bottom-up reveal for the live status line + activity card: starts slightly
/// lower and transparent, then springs into place; phase changes (thinking ↔ tool)
/// re-run the reveal; placeholder/text updates within a phase do not. Reduce Motion
/// renders immediately with no offset.
struct LiveStatusReveal<Content: View>: View {
    let stage: String
    @ViewBuilder let content: () -> Content
    @Environment(\.piReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        content()
            .opacity(reduceMotion || shown ? 1 : 0)
            .offset(y: reduceMotion || shown ? 0 : 14)
            .task(id: stage) {
                if reduceMotion {
                    shown = true
                    return
                }
                shown = false
                try? await Task.sleep(nanoseconds: 12_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    shown = true
                }
            }
    }
}

/// Fresh agent card shown while busy before this turn has produced an assistant message.
struct WorkingAgentRow: View {
    let activity: String
    var activityKind: String = ""
    var startedAtMs: Int? = nil
    var liveText: String = ""
    var liveBody: String? = nil
    var liveToolText: String? = nil
    var onOpenActivity: (() -> Void)? = nil
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    private var liveStage: String {
        let head = activity.split(whereSeparator: { $0.isWhitespace })
            .first.map(String.init) ?? ""
        return (activityKind.isEmpty ? "running" : activityKind) + "|" + head
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSChatRoleHeader(
                role: .agent,
                name: settings.t("role.assistant"),
                scale: scale,
                running: true,
                dotsIdentifier: "activity.dots"
            )
            LiveStatusReveal(stage: liveStage) {
                RunningActivityLine(
                    activity: activity,
                    kind: activityKind,
                    startedAtMs: startedAtMs,
                    liveText: liveText,
                    liveBody: liveBody,
                    liveToolText: liveToolText,
                    onTap: onOpenActivity
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.working")
    }
}
