import SwiftUI
import PiKit

struct SessionView: View {
    let sessionId: String
    let initialTitle: String

    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appScale) private var scale
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    @StateObject private var vm: SessionViewModel
    @State private var showSettings = false
    @State private var showQueue = false
    @State private var bgLogTask: PiKit.BackgroundTask?
    #if DEBUG
    @StateObject private var linkProbe = ExternalLinkProbe.shared
    #endif

    init(
        sessionId: String,
        initialTitle: String,
        api: APIClient,
        cache: SessionCache,
        settings: AppSettings
    ) {
        self.sessionId = sessionId
        self.initialTitle = initialTitle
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
        TranscriptScrollView(vm: vm) { task in
            bgLogTask = task
        }
            .environmentObject(vm.imageLoader)
            .background(Color.piBackground.ignoresSafeArea())
            .navigationTitle(titleText)
            .toolbar { toolbarContent }
            .safeAreaInset(edge: .top, spacing: 0) { topBanner }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomPanel }
            .task {
                await vm.start()
            }
            .onDisappear { vm.stop() }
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
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environmentObject(app)
                    .environmentObject(settings)
                    .sheetSizing()
            }
            .sheet(item: $bgLogTask) { task in
                BgLogSheet(sessionId: vm.sessionId, logTask: task, api: vm.api)
                    .environmentObject(settings)
                    .sheetSizing(minWidth: 460, minHeight: 520)
            }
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

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 14) {
                Button {
                    showQueue = true
                } label: {
                    Image(systemName: "list.bullet.rectangle")
                        .overlay(alignment: .topTrailing) {
                            if queueBadgeCount > 0 {
                                Text("\(min(queueBadgeCount, 99))")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 3)
                                    .padding(.vertical, 1)
                                    .background(Color.orange)
                                    .clipShape(Capsule())
                                    .offset(x: 8, y: -6)
                            }
                        }
                }
                .accessibilityLabel(queueAccessibilityLabel)
                .accessibilityHint(settings.t("a11y.session.queue.hint"))
                .accessibilityIdentifier("session.queue")

                #if os(macOS)
                Button {
                    openWindow(id: MacWindowID.session, value: sessionId)
                } label: {
                    Image(systemName: "macwindow.badge.plus")
                }
                .accessibilityLabel(settings.mt("mac.menu.openInNewWindow"))
                .accessibilityIdentifier("session.openWindow")
                #endif

                if let shareURL {
                    ShareLink(item: shareURL) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel(settings.t("session.share"))
                    .accessibilityIdentifier("session.share")
                }

                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel(settings.t("session.settings"))
            }
        }
    }

    @ViewBuilder
    private var topBanner: some View {
        VStack(spacing: 0) {
            if app.isReadOnly {
                bannerRow(
                    icon: "lock.fill",
                    text: settings.t("session.readonly"),
                    color: .piWarning,
                    showsProgress: false,
                    retry: nil
                )
            }
            if vm.snapshot != nil, !vm.sessionInfo.live {
                resumeBanner
            }
            connectionBanner
        }
    }

    @ViewBuilder
    private var connectionBanner: some View {
        switch vm.connection {
        case .idle, .live:
            EmptyView()
        case .connecting:
            bannerRow(
                icon: "antenna.radiowaves.left.and.right",
                text: settings.t("conn.connecting"),
                color: .secondary,
                showsProgress: true,
                retry: nil
            )
        case .reconnecting(let attempt):
            bannerRow(
                icon: "arrow.triangle.2.circlepath",
                text: "\(settings.t("conn.reconnecting")) (\(attempt))",
                color: .piWarning,
                showsProgress: true,
                retry: nil
            )
        case .failed(let message):
            bannerRow(
                icon: "exclamationmark.triangle.fill",
                text: message,
                color: .piDanger,
                showsProgress: false,
                retry: { vm.reconnect() }
            )
        }
    }

    private var resumeBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "play.circle")
                .foregroundStyle(Color.accentColor)
            Text(settings.t("session.resume.hint"))
                .font(.caption)
                .foregroundStyle(Color.piTextSecondary)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button {
                PlatformHaptics.play(.medium, tag: "session.resume")
                Task { await vm.resumeSession() }
            } label: {
                HStack(spacing: 6) {
                    if vm.isResuming {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(vm.isResuming ? settings.t("session.resume.resuming") : settings.t("session.resume"))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .frame(minHeight: 44)
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .disabled(vm.isResuming)
            .accessibilityLabel(settings.t("session.resume"))
            .accessibilityHint(settings.t("session.resume.hint"))
            .accessibilityIdentifier("session.resume")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .frame(maxWidth: .infinity)
        .background(Color.accentColor.opacity(0.08))
        .accessibilityElement(children: .contain)
    }

    private func bannerRow(
        icon: String,
        text: String,
        color: Color,
        showsProgress: Bool,
        retry: (() -> Void)?
    ) -> some View {
        HStack(spacing: 8) {
            if showsProgress {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: icon)
                    .foregroundStyle(color)
            }
            Text(text)
                .font(.caption)
                .foregroundStyle(color)
                .lineLimit(2)
            Spacer(minLength: 0)
            if let retry {
                Button {
                    PlatformHaptics.play(.light, tag: "conn.reconnect")
                    retry()
                } label: {
                    Text(settings.t("conn.reconnect"))
                        .font(.caption.weight(.semibold))
                        .frame(minHeight: 44)
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.plain)
                .foregroundStyle(color)
                .accessibilityLabel(settings.t("conn.reconnect"))
                .accessibilityHint(settings.t("a11y.conn.reconnect.hint"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, showsProgress ? 6 : 0)
        .frame(minHeight: 44)
        .frame(maxWidth: .infinity)
        .background(color.opacity(0.10))
        .accessibilityElement(children: .contain)
    }

    private var bottomPanel: some View {
        VStack(spacing: 0) {
            Divider()
            VStack(spacing: 0) {
                RuntimeStatusBar(vm: vm)
                ControlBar(vm: vm)
                ComposerView(vm: vm)
            }
            .frame(maxWidth: PiLayout.bottomPanelMaxWidth(
                horizontalSizeClass: hSize,
                verticalSizeClass: vSize
            ))
            .frame(maxWidth: .infinity)
        }
        .background(.bar)
    }
}

struct ControlBar: View {
    @ObservedObject var vm: SessionViewModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var app: AppModel
    @Environment(\.appScale) private var scale

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                actionButton("stop", icon: "stop.circle.fill", title: settings.t("action.stop"), tint: .red)
                actionButton("continue", icon: "play.circle.fill", title: settings.t("action.continue"), tint: .green)
                actionButton("review", icon: "eye.circle", title: settings.t("action.review"), tint: .blue)
                actionButton("execute", icon: "bolt.circle", title: settings.t("action.execute"), tint: .orange)
                actionButton("status", icon: "info.circle", title: settings.t("action.status"), tint: .secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
        }
        .accessibilityElement(children: .contain)
    }

    private func actionButton(_ action: String, icon: String, title: String, tint: Color) -> some View {
        Button {
            PlatformHaptics.play(.light, tag: "action.\(action)")
            Task { await vm.performAction(action) }
        } label: {
            HStack(spacing: 4) {
                if vm.busyAction == action {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: icon)
                }
                Text(title)
                    .font(piFont(13, weight: .medium, scale: scale))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .tint(tint)
        .disabled(vm.busyAction != nil || !vm.sessionInfo.live || app.isReadOnly)
        .accessibilityLabel(title)
        .accessibilityHint(vm.sessionInfo.live ? settings.t("a11y.action.\(action).hint") : settings.t("action.offlineHint"))
        .accessibilityIdentifier("action.\(action)")
    }
}
