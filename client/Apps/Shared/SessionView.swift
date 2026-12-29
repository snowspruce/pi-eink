import SwiftUI
import PiKit

struct SessionView: View {
    let sessionId: String
    let initialTitle: String
    private let onOpenSession: ((String, String) -> Void)?

    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    @StateObject private var vm: SessionViewModel
    @State private var showSettings = false
    @State private var showFiles = false
    @State private var showRename = false
    @State private var artifactDocument: ArtifactDocument?
    @State private var showQueue = false
    @State private var showExecutionDetail = false
    @AppStorage(WorkbenchViewModel.focusDefaultsKey) private var pinnedFocusId = ""
    #if os(macOS)
    /// Owner token for the MenuBarExtra running-session registry (one per window, so a
    /// duplicate window closing never removes a session another window still shows).
    @State private var runningToken = UUID().uuidString
    #endif
    @State private var bgLogTask: PiKit.BackgroundTask?
    @State private var subagentDetail: SubagentDetailTarget?
    #if DEBUG
    @StateObject private var linkProbe = ExternalLinkProbe.shared
    #endif

    init(
        sessionId: String,
        initialTitle: String,
        api: APIClient,
        cache: SessionCache,
        settings: AppSettings,
        onOpenSession: ((String, String) -> Void)? = nil
    ) {
        self.sessionId = sessionId
        self.initialTitle = initialTitle
        self.onOpenSession = onOpenSession
        _vm = StateObject(
            wrappedValue: SessionViewModel(
                sessionId: sessionId,
                api: api,
                cache: cache,
                settings: settings
            )
        )
    }

    var body: some View {
        TranscriptScrollView(
            vm: vm,
            onOpenBgLog: { task in
                bgLogTask = task
            },
            onOpenSubagent: { run in
                subagentDetail = SubagentDetailTarget(run: run)
            },
            onOpenActivity: {
                vm.isExecutionDetailPresented = true
                showExecutionDetail = true
            },
            onOpenFilesSwipe: {
                showFiles = true
            },
            onOpenDocument: { path in
                openDocumentArtifact(path)
            },
            onFork: { message in
                Task { await openFork(at: message) }
            }
        )
            .environmentObject(vm.imageLoader)
            .background(Color.piBackground.ignoresSafeArea())
            #if os(iOS)
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            .edgeSwipeBack()
            .safeAreaInset(edge: .top, spacing: .zero) {
                VStack(spacing: .zero) {
                    compactHeader
                    topBanner
                }
                .background(Color.piBackground.ignoresSafeArea(edges: .top))
                .overlay(alignment: .bottom) {
                    DSVerticalFade(
                        orientation: .topOpaque,
                        height: DSFade.chromeHeight - DSFade.chromeOverlap
                    )
                    .offset(y: DSFade.chromeHeight - DSFade.chromeOverlap)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            #else
            .safeAreaInset(edge: .top, spacing: .zero) {
                VStack(spacing: .zero) {
                    macSessionHeader
                    topBanner
                }
                .background(Color.piBackground)
                .overlay(alignment: .bottom) {
                    DSVerticalFade(
                        orientation: .topOpaque,
                        height: DSFade.chromeHeight - DSFade.chromeOverlap
                    )
                    .offset(y: DSFade.chromeHeight - DSFade.chromeOverlap)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
                #endif
            .safeAreaInset(edge: .bottom, spacing: .zero) { bottomPanel }
            .task {
                await vm.start()
                #if DEBUG
                switch ProcessInfo.processInfo.environment["PI_E2E_OPEN_SHEET"] {
                case "execution":
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    vm.isExecutionDetailPresented = true
                    showExecutionDetail = true
                case "subagent":
                    // Device/simulator probe hook: wait for the first subagent card
                    // with a run id, then open its live detail sheet automatically.
                    for _ in 0..<25 {
                        if let run = vm.cards.subagents.first(where: {
                            !($0.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        }) {
                            subagentDetail = SubagentDetailTarget(run: run)
                            break
                        }
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                default:
                    break
                }
                #endif
            }
            #if os(macOS)
            .onAppear { registerRunningSession() }
            .onChange(of: macRunningSession) { _, _ in
                registerRunningSession()
            }
            #endif
            .onDisappear {
                // Presenting the execution detail as a fullScreenCover can fire
                // onDisappear on the presenter; keep the SSE stream alive while an
                // overlay is up so the detail page truly updates live.
                #if os(macOS)
                if !showExecutionDetail {
                    app.unregisterRunningSession(token: runningToken)
                }
                #endif
                if !showExecutionDetail && !vm.isExecutionDetailPresented
                    && !showQueue && !showSettings && bgLogTask == nil
                    && subagentDetail == nil {
                    vm.stop()
                }
            }
            .onAppear {
                #if DEBUG
                switch ProcessInfo.processInfo.environment["PI_E2E_OPEN_SHEET"] {
                case "queue": showQueue = true
                case "settings": showSettings = true
                case "files":
                    Task {
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        showFiles = true
                    }
                default: break
                }
                #endif
            }
            .onChange(of: vm.sessionInfo.id) { _, newId in
                if !newId.isEmpty {
                    app.noteSessionOpened(newId)
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    vm.handleForeground()
                }
            }
            .sheet(isPresented: $showQueue) {
                QueueSheet(vm: vm)
                    .environmentObject(settings)
                    .environmentObject(app)
                    .sheetSizing(minWidth: 460, minHeight: 520)
            }
            #if os(iOS)
            .navigationDestination(isPresented: $showFiles) {
                FileBrowserView(
                    api: vm.api,
                    projectPath: sessionProjectPath,
                    title: settings.t("session.files")
                )
                .environmentObject(settings)
            }
            #else
            .sheet(isPresented: $showFiles) {
                FileBrowserView(
                    api: vm.api,
                    projectPath: sessionProjectPath,
                    title: settings.t("session.files")
                )
                .environmentObject(app)
                .environmentObject(settings)
                .sheetSizing(minWidth: 460, minHeight: 560)
            }
            #endif
            .sheet(isPresented: $showRename) {
                SessionRenameSheet(initialTitle: vm.sessionInfo.title) { title in
                    await vm.renameSession(title)
                }
                .environmentObject(settings)
                .sheetSizing(minWidth: 420, minHeight: 220)
            }
            .sheet(item: $artifactDocument) { document in
                FileContentView(
                    api: vm.api,
                    projectPath: sessionProjectPath,
                    entry: document.entry
                )
                .environmentObject(settings)
                .sheetSizing(minWidth: 460, minHeight: 560)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(
                    sessionMaintenance: SessionMaintenance(
                        canReload: vm.sessionInfo.live && vm.sessionInfo.canWrite,
                        isBusy: vm.sessionInfo.busy || vm.busyAction != nil,
                        isReloading: vm.isReloading,
                        onReload: {
                            showSettings = false
                            Task { await vm.reloadSession() }
                        },
                        trusted: vm.sessionInfo.trusted,
                        resources: vm.sessionInfo.resources
                    )
                )
                .environmentObject(app)
                .environmentObject(settings)
                .sheetSizing()
            }
            .sheet(item: $bgLogTask) { task in
                BgLogSheet(sessionId: vm.sessionId, logTask: task, api: vm.api)
                    .environmentObject(settings)
                    .sheetSizing(minWidth: 460, minHeight: 520)
            }
            .sheet(item: $subagentDetail) { target in
                SubagentDetailView(sessionId: vm.sessionId, initialRun: target.run, api: vm.api)
                    .environmentObject(settings)
                    .sheetSizing(minWidth: 520, minHeight: 560)
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $showExecutionDetail, onDismiss: {
                vm.isExecutionDetailPresented = false
            }) {
                ExecutionDetailView(vm: vm)
                    .environmentObject(settings)
                    .environmentObject(vm.imageLoader)
            }
            #else
            .sheet(isPresented: $showExecutionDetail, onDismiss: {
                vm.isExecutionDetailPresented = false
            }) {
                ExecutionDetailView(vm: vm)
                    .environmentObject(settings)
                    .environmentObject(vm.imageLoader)
                    .sheetSizing(minWidth: 520, minHeight: 520)
            }
            #endif
            .toastOverlay($vm.toast)
            .overlay(alignment: .topLeading) { debugLinkProbeOverlay }
            .macSessionFocusedCommands(macSessionActions)
    }

    /// macOS: session-scoped menu commands (∂. stop / continue / queue / copy link /
    /// open in new window). Routed via focused scene values so the Session menu only
    /// drives the key window's session.
    private var macSessionActions: MacSessionCommandActions {
        #if os(macOS)
        let live = vm.sessionInfo.live
        let busy = vm.busyAction != nil
        return MacSessionCommandActions(
            sessionId: sessionId,
            canStop: live && !app.isReadOnly && !busy,
            canContinue: live && !app.isReadOnly && !busy,
            stop: { Task { await vm.performAction("stop") } },
            continueSession: { Task { await vm.performAction("continue") } },
            toggleQueue: { showQueue = true },
            copyLink: {
                if let url = shareURL {
                    PlatformPasteboard.copy(url.absoluteString)
                }
            },
            openInNewWindow: { openWindow(id: MacWindowID.session, value: sessionId) },
            refresh: { Task { await vm.refreshSnapshot(silent: true) } }
        )
        #else
        return MacSessionCommandActions()
        #endif
    }

    #if os(macOS)
    private var macRunningSession: MacRunningSession {
        MacRunningSession(
            id: sessionId,
            title: vm.sessionInfo.title,
            busy: vm.sessionInfo.busy,
            live: vm.sessionInfo.live
        )
    }

    private func registerRunningSession() {
        app.registerRunningSession(token: runningToken, viewModel: vm, session: macRunningSession)
    }
    #endif

    @ViewBuilder
    private var debugLinkProbeOverlay: some View {
        #if DEBUG
        if ExternalLinkProbe.enabled {
            Text(linkProbe.lastURL.isEmpty ? " " : linkProbe.lastURL)
                .font(.system(size: 1))
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityLabel(linkProbe.lastURL)
                .accessibilityIdentifier("debug.openedURL")
        }
        #endif
    }

    /// Fork at an assistant reply: original session stays untouched, the new fork opens
    /// in a new page (iOS push / macOS window).
    private func openFork(at message: Message) async {
        guard let newId = await vm.fork(at: message.id) else { return }
        #if os(macOS)
        openWindow(id: MacWindowID.session, value: newId)
        #else
        if let onOpenSession {
            onOpenSession(newId, "")
        } else {
            app.pendingSessionId = newId
        }
        #endif
    }

    private var titleText: String {
        let liveTitle = vm.sessionInfo.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !liveTitle.isEmpty { return liveTitle }
        let initial = initialTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !initial.isEmpty { return initial }
        return settings.t("session.titleFallback")
    }

    private var queueBadgeCount: Int {
        max(vm.queue.count, max(vm.sessionInfo.queued, vm.cards.queue.count))
    }

    private var queueAccessibilityLabel: String {
        let base = settings.t("session.queue")
        guard queueBadgeCount > 0 else { return base }
        return "\(base), \(queueBadgeCount)"
    }

    /// Public viewer link for this session: `<serverURL>/?s=<sessionId>`.
    private var shareURL: URL? {
        var base = app.serverURL.absoluteString
        while base.hasSuffix("/") {
            base.removeLast()
        }
        guard var components = URLComponents(string: base + "/") else { return nil }
        components.queryItems = [URLQueryItem(name: "s", value: sessionId)]
        return components.url
    }

    #if os(iOS)
    private var compactHeader: some View {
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
            .accessibilityIdentifier("session.back")
            Text(titleText)
                .font(piFont(17, weight: .semibold, scale: scale))
                .foregroundStyle(Color.piTextPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
            HStack(spacing: .zero) {
                queueToolbarButton
                shareToolbarButton
                focusToolbarButton
                if showsDebugSettingsHook { settingsToolbarButton }
                if vm.sessionInfo.canWrite { renameToolbarButton }
                filesToolbarButton
            }
        }
        .padding(.horizontal, DSSpacing.sm)
        .frame(minHeight: DSHitTarget.minimum)
    }
    #endif

    #if os(macOS)
    private var macSessionHeader: some View {
        HStack(spacing: DSSpacing.sm) {
            Text(titleText)
                .font(piFont(15, weight: .semibold, scale: scale))
                .foregroundStyle(Color.piTextPrimary)
                .lineLimit(1)
                .accessibilityIdentifier("session.title")
            macSessionStatusBadge
            Spacer(minLength: DSSpacing.md)
            HStack(spacing: .zero) {
                queueToolbarButton
                DSIconButton(
                    icon: .macWindowNew,
                    label: settings.mt("mac.menu.openInNewWindow"),
                    identifier: "session.openWindow"
                ) {
                    openWindow(id: MacWindowID.session, value: sessionId)
                }
                shareToolbarButton
                focusToolbarButton
                if showsDebugSettingsHook { settingsToolbarButton }
                if vm.sessionInfo.canWrite { renameToolbarButton }
                filesToolbarButton
            }
        }
        .padding(.horizontal, DSSpacing.gutter)
        .frame(minHeight: DSHitTarget.minimum)
    }

    @ViewBuilder
    private var macSessionStatusBadge: some View {
        if vm.sessionInfo.live {
            if vm.cards.approval != nil {
                LiveBadge(text: settings.t("session.waiting.approval"), color: .piWarning)
            } else if !vm.cards.ask.isEmpty {
                LiveBadge(text: settings.t("session.waiting.ask"), color: .piWarning)
            } else if let waiting = vm.sessionInfo.waitingForUser, waiting.active {
                LiveBadge(text: settings.t("session.waiting.ui"), color: .piWarning)
            } else if vm.sessionInfo.busy {
                LiveBadge(text: settings.t("project.session.running"),
                          color: .piAccent, animated: true)
            } else {
                LiveBadge(text: settings.t("project.session.live"), color: .piSuccess)
            }
        }
    }
    #endif

    private var queueToolbarButton: some View {
        Button {
            showQueue = true
        } label: {
            DSIconView(icon: .queue, size: .control)
                .frame(width: 22, height: 22)
                .overlay(alignment: .topTrailing) {
                    if queueBadgeCount > 0 {
                        CountBadge(count: queueBadgeCount)
                            .offset(x: 7, y: -7)
                    }
                }
                .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(queueAccessibilityLabel)
        .accessibilityHint(settings.t("a11y.session.queue.hint"))
        .help(settings.t("session.queue"))
        .accessibilityIdentifier("session.queue")
    }

    @ViewBuilder
    private var shareToolbarButton: some View {
        if let shareURL {
            Menu {
                Button {
                    copyPageText()
                } label: {
                    Text(settings.t("session.copyText"))
                }
                ShareLink(item: shareURL) {
                    Text(settings.t("session.share"))
                }
            } label: {
                DSIconView(icon: .share, size: .control)
                    .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(settings.t("session.share"))
            .help(settings.t("session.share"))
            .accessibilityIdentifier("session.share")
        }
    }

    private func copyPageText() {
        let text = vm.messages
            .filter(\.hasVisibleContent)
            .map(\.copyableText)
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        guard !text.isEmpty else { return }
        PlatformPasteboard.copy(text)
        PlatformHaptics.play(.light, tag: "copy")
        vm.toast = ToastMessage(text: settings.t("session.copiedText"), style: .success)
    }

    /// E2E only: the production session header no longer carries a settings button
    /// (settings live on Home); tests that drive session maintenance / text size opt in
    /// with `PI_E2E_SETTINGS_HOOK=1`.
    private var showsDebugSettingsHook: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["PI_E2E_SETTINGS_HOOK"] == "1"
        #else
        return false
        #endif
    }

    private var settingsToolbarButton: some View {
        DSIconButton(
            icon: .settings,
            label: settings.t("session.settings"),
            identifier: "session.settings"
        ) {
            showSettings = true
        }
    }

    private var sessionProjectPath: String {
        let project = vm.sessionInfo.project.trimmingCharacters(in: .whitespacesAndNewlines)
        if !project.isEmpty { return project }
        return vm.sessionInfo.cwd.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Open a document artifact from the final assistant reply in the same file preview
    /// used by the project file browser. Relative paths resolve against the session
    /// project; absolute paths must stay inside that project (server enforces containment).
    private func openDocumentArtifact(_ rawPath: String) {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let rootPath = URL(fileURLWithPath: sessionProjectPath).standardizedFileURL.path
        guard !rootPath.isEmpty else { return }
        let relative: String
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            let absolute = URL(fileURLWithPath: expanded).standardizedFileURL.path
            guard absolute.hasPrefix(rootPath + "/") else {
                vm.toast = ToastMessage(text: settings.t("artifact.open.outside"), style: .error)
                return
            }
            relative = String(absolute.dropFirst(rootPath.count + 1))
        } else {
            relative = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
        }
        guard !relative.isEmpty else { return }
        let name = (relative as NSString).lastPathComponent
        artifactDocument = ArtifactDocument(
            id: relative,
            entry: FileEntry(name: name.isEmpty ? relative : name, path: relative)
        )
    }

    private var focusToolbarButton: some View {
        DSIconButton(
            icon: isPinnedFocus ? .pinFill : .pin,
            label: settings.t(isPinnedFocus ? "session.focus.unpin" : "session.focus.pin"),
            identifier: "session.focus",
            tint: isPinnedFocus ? .piAccent : .piTextPrimary,
            isSelected: isPinnedFocus
        ) {
            toggleFocusPin()
        }
    }

    private var isPinnedFocus: Bool {
        pinnedFocusId == vm.sessionId
    }

    private func toggleFocusPin() {
        if isPinnedFocus {
            pinnedFocusId = ""
            UserDefaults.standard.removeObject(forKey: WorkbenchViewModel.focusDefaultsKey)
            vm.toast = ToastMessage(text: settings.t("session.focus.unpinned"), style: .info)
        } else {
            pinnedFocusId = vm.sessionId
            vm.toast = ToastMessage(text: settings.t("session.focus.pinned"), style: .success)
        }
    }

    private var renameToolbarButton: some View {
        DSIconButton(
            icon: .pencil,
            label: settings.t("session.rename"),
            identifier: "session.rename"
        ) {
            showRename = true
        }
    }

    private var filesToolbarButton: some View {
        DSIconButton(
            icon: .docText,
            label: settings.t("session.files"),
            identifier: "session.files"
        ) {
            showFiles = true
        }
    }

    @ViewBuilder
    private var topBanner: some View {
        VStack(spacing: .zero) {
            if shouldShowWaitingForUser, let waiting = vm.sessionInfo.waitingForUser {
                DSBanner(
                    icon: .questionBubbleFill,
                    text: waitingForUserText(waiting),
                    color: .piWarning,
                    identifier: "session.waiting",
                    accessibilityLabel: waitingForUserText(waiting)
                )
            }
            if app.isReadOnly {
                DSBanner(
                    icon: .lock,
                    text: settings.t("session.readonly"),
                    color: .piWarning
                )
            }
            if vm.hasSnapshot, !vm.sessionInfo.live {
                resumeBanner
            }
            if vm.sessionInfo.live, vm.sessionInfo.trusted == false {
                DSBanner(
                    icon: .lock,
                    text: settings.t("session.untrusted"),
                    color: .piWarning,
                    identifier: "session.untrusted",
                    accessibilityLabel: settings.t("session.untrusted")
                )
            }
            if let branching = vm.sessionInfo.branching, branching.count > 1 {
                let text = String(format: settings.t("session.branchBanner"), branching.count)
                DSBanner(
                    icon: .flowchart,
                    text: text,
                    color: .piInfo,
                    identifier: "session.branchBanner",
                    accessibilityLabel: text
                )
            }
            connectionBanner
        }
    }

    /// An actionable ask/approval card can be answered right here; do not also claim
    /// the dialog is waiting for desktop input (ask-user-question uses ctx.ui.custom,
    /// which triggers ui_prompt_start too).
    private var shouldShowWaitingForUser: Bool {
        guard let waiting = vm.sessionInfo.waitingForUser, waiting.active else { return false }
        return vm.cards.ask.isEmpty && vm.cards.approval == nil && vm.sessionInfo.uiDialog == nil
    }

    private func waitingForUserText(_ waiting: WaitingForUser) -> String {
        let kind: String
        switch waiting.kind.lowercased() {
        case "select": kind = settings.t("waiting.kind.select")
        case "confirm": kind = settings.t("waiting.kind.confirm")
        case "input": kind = settings.t("waiting.kind.input")
        case "editor": kind = settings.t("waiting.kind.editor")
        default: kind = settings.t("waiting.kind.custom")
        }
        let title = waiting.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty {
            return String(format: settings.t("session.waiting.untitled"), kind)
        }
        return String(format: settings.t("session.waiting.text"), kind, title)
    }

    @ViewBuilder
    private var connectionBanner: some View {
        switch vm.connection {
        case .idle, .live:
            EmptyView()
        case .connecting:
            DSBanner(
                icon: .antenna,
                text: settings.t("conn.connecting"),
                color: .piTextSecondary,
                showsProgress: true
            )
        case .reconnecting(let attempt):
            DSBanner(
                icon: .arrowTriangleSwap,
                text: "\(settings.t("conn.reconnecting")) (\(attempt))",
                color: .piWarning,
                showsProgress: true
            )
        case .failed(let message):
            DSBanner(
                icon: .warningFill,
                text: message,
                color: .piDanger,
                retryTitle: settings.t("conn.reconnect"),
                retryIdentifier: "conn.reconnect",
                retryHint: settings.t("a11y.conn.reconnect.hint"),
                onRetry: { vm.reconnect() }
            )
        }
    }

    private var resumeBanner: some View {
        HStack(spacing: DSSpacing.md) {
            DSIconView(icon: .play, size: .regular)
                .foregroundStyle(Color.piAccent)
            Text(settings.t("session.resume.hint"))
                .font(piFont(12, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button {
                PlatformHaptics.play(.medium, tag: "session.resume")
                Task { await vm.resumeSession() }
            } label: {
                HStack(spacing: DSSpacing.sm) {
                    if vm.isResuming {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(vm.isResuming ? settings.t("session.resume.resuming") : settings.t("session.resume"))
                }
            }
            .buttonStyle(DSSecondaryButtonStyle(scale: scale, size: .compact))
            .disabled(vm.isResuming)
            .accessibilityLabel(settings.t("session.resume"))
            .accessibilityHint(settings.t("session.resume.hint"))
            .accessibilityIdentifier("session.resume")
        }
        .padding(.horizontal, DSSpacing.lg)
        .frame(minHeight: 44)
        .frame(maxWidth: .infinity)
        .background(Color.piAccent.opacity(0.08))
        .accessibilityElement(children: .contain)
    }



    private var bottomPanel: some View {
        VStack(spacing: .zero) {
            VStack(spacing: .zero) {
                SessionBottomBar(vm: vm)
                ComposerView(vm: vm)
            }
            .frame(maxWidth: PiLayout.bottomPanelMaxWidth(
                horizontalSizeClass: hSize,
                verticalSizeClass: vSize
            ))
            .frame(maxWidth: .infinity)
        }
        .background(Color.piBackground.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            DSVerticalFade(
                orientation: .bottomOpaque,
                height: DSFade.chromeHeight - DSFade.chromeOverlap
            )
            .offset(y: -(DSFade.chromeHeight - DSFade.chromeOverlap))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Compact bottom bar: quiet borderless text actions plus a single-line status strip.
/// Keeps top navigation for queue/share/settings; the unified composer is the visual
/// focus below. Uses ViewThatFits so narrow widths / larger Dynamic Type stack cleanly.
struct SessionBottomBar: View {
    @ObservedObject var vm: SessionViewModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var app: AppModel
    @Environment(\.appScale) private var scale
    @State private var showModelPicker = false

    var body: some View {
        HStack(spacing: DSSpacing.md) {
            actionGroup
            Spacer(minLength: 0)
            statusSummary
        }
        .padding(.horizontal, DSSpacing.gutter)
        .frame(minHeight: DSHitTarget.minimum)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("session.bottomBar")
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.environment["PI_E2E_OPEN_SHEET"] == "model" {
                showModelPicker = true
            }
            #endif
        }
        .sheet(isPresented: $showModelPicker) {
            ModelPickerSheet(vm: vm)
                .environmentObject(settings)
                .environmentObject(app)
                .sheetSizing(minWidth: 360, minHeight: 420)
        }
    }

    private var actionGroup: some View {
        HStack(spacing: DSSpacing.xxs) {
            textAction("continue", title: settings.t("action.continue"))
            textAction("review", title: settings.t("action.review"))
            textAction("execute", title: settings.t("action.execute"))
        }
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
    }

    private func textAction(_ action: String, title: String) -> some View {
        let disabled = vm.busyAction != nil || !vm.sessionInfo.live || app.isReadOnly
        return DSActionButton(
            action: action,
            title: title,
            scale: scale,
            isBusy: vm.busyAction == action,
            disabled: disabled,
            hint: vm.sessionInfo.live ? settings.t("a11y.action.\(action).hint") : settings.t("action.offlineHint"),
            perform: {
                PlatformHaptics.play(.light, tag: "action.\(action)")
                Task { await vm.performAction(action) }
            }
        )
    }

    private var modelShortName: String {
        AppFormatting.modelShortName(vm.sessionInfo.model)
    }

    private var canSwitchModel: Bool {
        vm.sessionInfo.live && !app.isReadOnly && !modelShortName.isEmpty
    }

    private var contextText: String? {
        if let context = vm.sessionInfo.context, context.window > 0 || context.tokens > 0 {
            // Compact context readout: bare percent instead of tokens/window/percent so
            // the single line never truncates into a dangling "·…" on a phone.
            return UsageFormatting.percent(context.percent)
        }
        let usage = vm.sessionInfo.usage
        if usage.input > 0 || usage.output > 0 {
            return UsageFormatting.usage(usage)
        }
        return nil
    }

    private var contextWarning: Bool {
        if let context = vm.sessionInfo.context, context.window > 0 || context.tokens > 0 {
            return context.percent >= 85
        }
        return false
    }

    private var statusPhase: String {
        let phase = vm.sessionInfo.effectiveRunPhase
        return ["compacting", "retrying", "settling"].contains(phase) ? phase : ""
    }

    private var hasStatusDetail: Bool {
        vm.sessionInfo.queued > 0
            || vm.sessionInfo.pending
            || !statusPhase.isEmpty
            || (vm.sessionInfo.busy && vm.busySinceMs != nil)
            || !modelShortName.isEmpty
            || contextText != nil
    }

    private var statusSummary: some View {
        Group {
            if !vm.sessionInfo.live {
                Text(settings.t("runtime.offline"))
                    .foregroundStyle(Color.piTextSecondary)
            } else {
                HStack(spacing: 5) {
                    if vm.sessionInfo.queued > 0 {
                        Text(String(format: settings.t("runtime.queued"), vm.sessionInfo.queued))
                            .foregroundStyle(Color.piWarning)
                    }
                    if vm.sessionInfo.pending {
                        Text(settings.t("runtime.pending"))
                            .foregroundStyle(Color.piInfo)
                    }
                    if !statusPhase.isEmpty {
                        Text(settings.t("session.runPhase.\(statusPhase)"))
                            .foregroundStyle(statusPhase == "compacting" ? Color.piInfo : Color.piTextSecondary)
                            .accessibilityIdentifier("session.runPhase.\(statusPhase)")
                    }
                    if vm.sessionInfo.busy, let start = vm.busySinceMs {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let nowMs = Int(context.date.timeIntervalSince1970 * 1000)
                            Text(TimeFormatting.elapsed(milliseconds: max(0, nowMs - start)))
                                .monospacedDigit()
                                .foregroundStyle(Color.piTextSecondary)
                        }
                    }
                    if !modelShortName.isEmpty {
                        modelControl
                    }
                    if let contextText {
                        Text(contextText)
                            .monospacedDigit()
                            .foregroundStyle(contextWarning ? Color.piWarning : Color.piTextSecondary)
                            .accessibilityIdentifier("runtime.context")
                    }
                    if !hasStatusDetail {
                        Text(settings.t("runtime.idle"))
                            .foregroundStyle(Color.piTextSecondary)
                    }
                }
            }
        }
        .font(piFont(11, scale: scale))
        .lineLimit(1)
        .truncationMode(.tail)
        .minimumScaleFactor(0.8)
        .layoutPriority(0)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("runtime.status")
    }

    @ViewBuilder
    private var modelControl: some View {
        if canSwitchModel {
            Button {
                PlatformHaptics.play(.light, tag: "session.model")
                showModelPicker = true
            } label: {
                HStack(spacing: DSSpacing.xxs) {
                    Text(modelShortName)
                        .lineLimit(1)
                    DSIconView(icon: .chevronDown, size: .micro, weight: .semibold)
                }
                .foregroundStyle(Color.piTextSecondary)
                .padding(.horizontal, 3)
                .frame(minHeight: DSHitTarget.minimum)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(format: settings.t("session.model.label"), modelShortName))
            .accessibilityHint(settings.t("session.model.hint"))
            .accessibilityIdentifier("session.model")
        } else {
            Text(modelShortName)
                .foregroundStyle(Color.piTextSecondary)
        }
    }
}

private struct ArtifactDocument: Identifiable {
    let id: String
    let entry: FileEntry
}


private struct SubagentDetailTarget: Identifiable {
    let run: PiKit.SubagentRun
    var id: String {
        let rid = (run.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !rid.isEmpty { return rid }
        return "\(run.agent)-\(run.startTime ?? 0)"
    }
}
