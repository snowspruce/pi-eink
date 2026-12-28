import Foundation
import SwiftUI
import PiKit

enum ConnectionState: Equatable {
    case idle
    case connecting
    case live
    case reconnecting(attempt: Int)
    case failed(String)

    var isLive: Bool {
        if case .live = self { return true }
        return false
    }
}

@MainActor
final class SessionViewModel: ObservableObject {
    static let pageSize = 100

    private static let queueActions: Set<String> = ["qadd", "qedit", "qdel", "qmove", "qclear", "qrun"]

    let sessionId: String
    let api: APIClient
    let cache: SessionCache
    let settings: AppSettings
    let imageLoader: ImageLoader

    /// Not published: views only care whether a snapshot has arrived (`hasSnapshot`),
    /// and every snapshot application already publishes the narrower `sessionInfo` /
    /// `runtime` / `cards` / `messages` values. Publishing the whole snapshot made
    /// every SSE update invalidate every observer twice.
    private var snapshot: SessionSnapshot?

    var hasSnapshot: Bool { snapshot != nil }
    @Published private(set) var sessionInfo = SessionInfo()
    @Published private(set) var runtime = RuntimeInfo()
    @Published private(set) var cards = Cards()
    @Published private(set) var messages: [Message] = []
    @Published private(set) var connection: ConnectionState = .idle
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingOlder = false
    @Published private(set) var hasMoreHistory = false
    /// True while auto-loading hidden (tool/thinking-only) older pages to reach
    /// visible transcript content.
    @Published private(set) var isBackfillingVisibility = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var busyAction: String?
    @Published private(set) var sending = false
    @Published private(set) var isResuming = false
    @Published private(set) var isReloading = false
    @Published private(set) var busySinceMs: Int?
    @Published private(set) var queue: [QueueItem] = []
    @Published var toast: ToastMessage?
    /// Compact index of every human input in the session (whole history outline).
    @Published private(set) var inputOutline: [SessionInputOutline] = []
    /// True while the transcript is showing a lazily loaded historical window
    /// instead of the live tail; exiting restores the merged live messages.
    @Published private(set) var isDetachedWindow = false
    @Published private(set) var hasNewerHistory = false
    @Published private(set) var isLoadingNewer = false
    @Published private(set) var hasNewLiveWhileDetached = false
    /// True when a detached window's last message is the live tail end; new SSE
    /// messages are appended into the visible window and live agent UI stays active.
    @Published private(set) var isDetachedAtLiveTail = false

    /// Reference flag read from `SessionView.onDisappear` closures: a fullScreenCover
    /// presentation can fire onDisappear with a stale captured `showExecutionDetail`
    /// value; stopping SSE there mutates state mid-transition and cancels the cover.
    var isExecutionDetailPresented = false

    /// Whether the transcript should show live agent/activity/cards for the
    /// currently visible messages (true when live, or a detached window at the tail).
    var showsLiveTailState: Bool { !isDetachedWindow || isDetachedAtLiveTail }

    private var olderMessages: [Message] = []
    private var tailMessages: [Message] = []
    private var detachedMessages: [Message] = []
    private var detachedNextBefore: String?
    private var detachedNextAfter: String?
    private var inputOutlineSupported = true
    private var outlineRefreshInFlight = false
    private var outlineRefreshPending = false
    private var outlineRequestSerial = 0
    private var windowRequestSerial = 0
    private var appliedSnapshotEpoch = ""
    private var appliedSnapshotSeq = 0
    private var loadedAllOlder = false
    private var streamTask: Task<Void, Never>?
    private var started = false
    private var lastEventId: String?
    private var reconnectAttempt = 0
    private var authFailed = false
    private var lastRefreshAt: Date?
    /// Disk persistence is throttled: while a session streams, SSE emits a full
    /// snapshot every poll; writing and JSON-encoding the whole page each time burns
    /// CPU/IO for a cache entry nobody reads until the next cold start.
    private static let persistMinInterval: TimeInterval = 2
    private var persistTask: Task<Void, Never>?
    private var persistPending = false
    private var lastPersistAt = Date.distantPast
    private var visibilityBackfillTask: Task<Void, Never>?
    private var visibilityBackfillSerial = 0
    private var visibilityBackfillExhausted = false
    private static let visibilityBackfillMaxPages = 6
    private var artifactCacheKey = ""
    private var artifactCache: [String: [TurnArtifact]] = [:]

    #if DEBUG
    /// Test-only card fixtures (`PI_E2E_WORKFLOWS_JSON` / `PI_E2E_SUBAGENTS_JSON` /
    /// `PI_E2E_BG_JSON` / `PI_E2E_NOTES_JSON`) so XCUITests can drive cards and note
    /// messages without seeding files in the host fixture.
    private static func debugJSON<T: Decodable>(_ key: String, as type: T.Type) -> T? {
        let raw = (ProcessInfo.processInfo.environment[key] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static let debugWorkflowFixture: [WorkflowCard]? =
        debugJSON("PI_E2E_WORKFLOWS_JSON", as: [WorkflowCard].self)
    private static let debugSubagentsFixture: [SubagentRun]? =
        debugJSON("PI_E2E_SUBAGENTS_JSON", as: [SubagentRun].self)
    private static let debugBgFixture: [PiKit.BackgroundTask]? =
        debugJSON("PI_E2E_BG_JSON", as: [PiKit.BackgroundTask].self)
    private static let debugNotesFixture: [Message]? =
        debugJSON("PI_E2E_NOTES_JSON", as: [Message].self)
    #endif

    init(sessionId: String, api: APIClient, cache: SessionCache, settings: AppSettings) {
        self.sessionId = sessionId
        self.api = api
        self.cache = cache
        self.settings = settings
        self.imageLoader = ImageLoader(api: api, sessionId: sessionId)
    }

    // MARK: - Lifecycle

    /// Cold-start path: render cached snapshot first, refresh via REST, then subscribe
    /// to the SSE stream (which pushes a fresh snapshot and incremental updates).
    func start() async {
        guard !started else { return }
        started = true
        visibilityBackfillExhausted = false
        if snapshot == nil {
            isLoading = true
            await loadCached()
            await refreshSnapshot(silent: false)
        } else {
            await refreshSnapshot(silent: true)
        }
        subscribe()
        Task { await refreshInputOutline() }
    }

    /// Cancels the active event stream. Called when the view disappears or the session
    /// is switched so no stale stream keeps updating the UI.
    func stop() {
        streamTask?.cancel()
        streamTask = nil
        visibilityBackfillSerial += 1
        visibilityBackfillTask?.cancel()
        visibilityBackfillTask = nil
        isBackfillingVisibility = false
        visibilityBackfillExhausted = false
        if persistPending {
            persistTask?.cancel()
            persistTask = nil
            persistPending = false
            if let snapshot { persist(snapshot) }
        }
        started = false
        if connection.isLive {
            connection = .idle
        }
    }

    func handleForeground() {
        guard started else { return }
        if authFailed { return }
        if !connection.isLive {
            reconnectAttempt = 0
            subscribe()
        }
        // Skip the refresh when `start()` just loaded the snapshot during the same
        // launch; real background returns are always older than the threshold.
        let last = lastRefreshAt ?? .distantPast
        if snapshot == nil || Date().timeIntervalSince(last) > 1.5 {
            Task { await refreshSnapshot(silent: snapshot != nil) }
        }
    }

    func reconnect() {
        guard started else { return }
        reconnectAttempt = 0
        authFailed = false
        errorMessage = nil
        connection = .connecting
        subscribe()
        Task { await refreshSnapshot(silent: snapshot != nil) }
    }

    func retry() async {
        errorMessage = nil
        await refreshSnapshot(silent: snapshot != nil)
        if streamTask == nil || !connection.isLive {
            reconnectAttempt = 0
            authFailed = false
            subscribe()
        }
    }

    // MARK: - Loading

    private func loadCached() async {
        do {
            guard let cached = try await cache.loadSession(for: sessionId) else { return }
            if let cursor = cached.cursor, !cursor.isEmpty {
                lastEventId = cursor
            }
            if let cachedSnapshot = cached.snapshot {
                applySnapshot(cachedSnapshot, persist: false)
                isLoading = false
            }
        } catch {
            // Best effort: the network refresh below is authoritative.
        }
    }

    func refreshSnapshot(silent: Bool = false) async {
        if !silent && snapshot == nil {
            isLoading = true
        }
        defer { isLoading = false }
        do {
            let fresh = try await api.snapshot(sessionId: sessionId, limit: Self.pageSize)
            if applySnapshot(fresh) {
                errorMessage = nil
                authFailed = false
                lastRefreshAt = Date()
            }
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            if let apiError = error as? APIError, apiError.isUnauthorized {
                let message = settings.t("conn.authFailed")
                errorMessage = message
                authFailed = true
                connection = .failed(message)
            } else if snapshot == nil && !silent {
                errorMessage = APIErrorMessage.describe(error, settings: settings)
            }
        }
    }

    func loadOlder() async {
        guard !isLoadingOlder, hasMoreHistory else { return }
        guard let before = (isDetachedWindow ? detachedMessages.first?.id : messages.first?.id),
              !before.isEmpty else {
            hasMoreHistory = false
            return
        }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        let detachedRequest = isDetachedWindow
        let serial = windowRequestSerial
        do {
            let page = try await api.messages(sessionId: sessionId, before: before, limit: Self.pageSize)
            guard serial == windowRequestSerial else { return }
            if detachedRequest {
                guard isDetachedWindow else { return }
                if page.messages.isEmpty {
                    detachedNextBefore = nil
                    hasMoreHistory = false
                    return
                }
                var seen = Set(detachedMessages.map(\.id))
                var prepended: [Message] = []
                for message in page.messages where seen.insert(message.id).inserted {
                    prepended.append(message)
                }
                detachedMessages = prepended + detachedMessages
                detachedNextBefore = page.nextBefore
                hasMoreHistory = page.nextBefore != nil
                messages = detachedMessages
                return
            }
            if page.messages.isEmpty {
                loadedAllOlder = true
                hasMoreHistory = false
                return
            }
            var seen = Set(olderMessages.map(\.id))
            seen.formUnion(messages.map(\.id))
            var prepended: [Message] = []
            for message in page.messages where seen.insert(message.id).inserted {
                prepended.append(message)
            }
            olderMessages = prepended + olderMessages
            if page.nextBefore == nil {
                loadedAllOlder = true
            }
            hasMoreHistory = page.nextBefore != nil
            rebuildMessages()
            scheduleVisibilityBackfillIfNeeded()

            let pageCopy = page
            let sid = sessionId
            let cacheActor = cache
            Task {
                try? await cacheActor.saveMessages(pageCopy, for: sid, before: before)
            }
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            showToast(APIErrorMessage.describe(error, settings: settings), style: .error)
        }
    }

    /// Append the next page while viewing a detached historical window.
    func loadNewer() async {
        guard isDetachedWindow, !isLoadingNewer, let after = detachedNextAfter, !after.isEmpty else {
            return
        }
        isLoadingNewer = true
        defer { isLoadingNewer = false }
        let serial = windowRequestSerial
        do {
            let page = try await api.messages(
                sessionId: sessionId, after: after, limit: Self.pageSize
            )
            guard serial == windowRequestSerial, isDetachedWindow else { return }
            if page.messages.isEmpty {
                detachedNextAfter = nil
                hasNewerHistory = false
                return
            }
            var seen = Set(detachedMessages.map(\.id))
            var appended: [Message] = []
            for message in page.messages where seen.insert(message.id).inserted {
                appended.append(message)
            }
            detachedMessages += appended
            detachedNextAfter = page.nextAfter
            hasNewerHistory = page.nextAfter != nil
            hasNewLiveWhileDetached = false
            if page.nextAfter == nil { isDetachedAtLiveTail = true }
            messages = detachedMessages
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            showToast(APIErrorMessage.describe(error, settings: settings), style: .error)
        }
    }

    /// Lazily load a bounded window around an input that is not in the currently
    /// rendered page. Replaces the visible transcript with that window (keeping the
    /// live tail in memory separately) so jumping across a huge session never loads
    /// all intervening messages at once.
    func loadWindow(around anchorId: String) async -> Bool {
        guard !anchorId.isEmpty else { return false }
        windowRequestSerial += 1
        let serial = windowRequestSerial
        do {
            let page = try await api.messages(
                sessionId: sessionId, anchor: anchorId, limit: Self.pageSize
            )
            guard serial == windowRequestSerial, !Task.isCancelled else { return false }
            guard !page.messages.isEmpty,
                  page.messages.contains(where: { $0.id == anchorId }) else {
                showToast(settings.t("transcript.windowLoadFailed"), style: .error)
                return false
            }
            detachedMessages = page.messages
            detachedNextBefore = page.nextBefore
            detachedNextAfter = page.nextAfter
            isDetachedWindow = true
            hasMoreHistory = page.nextBefore != nil
            hasNewerHistory = page.nextAfter != nil
            hasNewLiveWhileDetached = false
            isDetachedAtLiveTail = page.nextAfter == nil
            messages = detachedMessages
            return true
        } catch {
            if APIErrorMessage.isCancellation(error) { return false }
            showToast(APIErrorMessage.describe(error, settings: settings), style: .error)
            return false
        }
    }

    /// Invalidate any in-flight lazy window request (e.g. a newer rail jump or
    /// returning to the live tail) so a late response cannot overwrite the view.
    func cancelPendingWindowLoad() {
        windowRequestSerial += 1
    }

    /// Leave the detached historical window and restore the live tail transcript.
    func exitDetachedWindow() {
        guard isDetachedWindow else { return }
        windowRequestSerial += 1
        isDetachedWindow = false
        detachedMessages = []
        detachedNextBefore = nil
        detachedNextAfter = nil
        hasNewerHistory = false
        hasNewLiveWhileDetached = false
        isDetachedAtLiveTail = false
        rebuildMessages()
        updateHistoryFlag(tailCount: tailMessages.count)
        visibilityBackfillExhausted = false
        scheduleVisibilityBackfillIfNeeded()
    }

    private func outlineItem(for message: Message) -> SessionInputOutline? {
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
        return SessionInputOutline(
            id: message.id,
            preview: preview,
            hasImage: hasImage,
            truncated: truncated
        )
    }

    private func rebuildLocalInputOutline() {
        guard !inputOutlineSupported else { return }
        inputOutline = messages.compactMap { outlineItem(for: $0) }
    }

    private func syncOutlineAfterSnapshot(_ incoming: [Message]) {
        guard inputOutlineSupported else {
            rebuildLocalInputOutline()
            return
        }
        guard let lastUser = incoming.last(where: { $0.role == .user }) else { return }
        if inputOutline.last?.id != lastUser.id {
            Task { await refreshInputOutline() }
        }
    }

    func refreshInputOutline() async {
        guard inputOutlineSupported else {
            rebuildLocalInputOutline()
            return
        }
        if outlineRefreshInFlight {
            outlineRefreshPending = true
            return
        }
        outlineRefreshInFlight = true
        defer { outlineRefreshInFlight = false }
        repeat {
            outlineRefreshPending = false
            outlineRequestSerial += 1
            let serial = outlineRequestSerial
            do {
                let response = try await api.inputs(sessionId: sessionId)
                guard serial == outlineRequestSerial else { continue }
                inputOutline = response.inputs
            } catch {
                guard serial == outlineRequestSerial else { continue }
                if APIErrorMessage.isCancellation(error) { return }
                if let apiError = error as? APIError, apiError.statusCode == 404 {
                    // Older viewer without /inputs: fall back to loaded user inputs.
                    inputOutlineSupported = false
                    rebuildLocalInputOutline()
                    return
                }
            }
        } while outlineRefreshPending
    }

    func refreshQueue(showErrors: Bool = true) async {
        do {
            let fetched = try await api.queue(sessionId: sessionId)
            queue = fetched.items
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            if showErrors {
                showToast(APIErrorMessage.describe(error, settings: settings), style: .error)
            }
        }
    }

    // MARK: - Snapshot application

    /// Viewer epochs are `<ms>-<rand>`; compare the timestamp prefix so a slow
    /// response from an older viewer process cannot replace a newer epoch.
    private func epochMilliseconds(_ epoch: String) -> Int64? {
        guard let head = epoch.split(separator: "-", maxSplits: 1).first else { return nil }
        return Int64(head)
    }

    /// Best-effort start for older bridges without `/state.runStartedAt`: the last
    /// human message timestamp when it is plausibly the prompt for this live run.
    /// Very old / future timestamps are ignored so the card never shows years of time.
    private static func fallbackTurnStartMs(messages: [Message], nowMs: Int) -> Int? {
        guard let message = messages.last(where: {
            $0.role == .user && ($0.timestamp ?? 0) > 0
        }), let ts = message.timestamp, ts > 0 else {
            return nil
        }
        let maxAgeMs = 24 * 60 * 60 * 1000
        guard ts >= nowMs - maxAgeMs, ts <= nowMs + 60_000 else { return nil }
        return min(ts, nowMs)
    }

    @discardableResult
    private func applySnapshot(_ snap: SessionSnapshot, persist: Bool = true) -> Bool {
        let incomingEpoch = snap.runtime.epoch
        let incomingSeq = snap.runtime.seq
        var epochChanged = false
        if !incomingEpoch.isEmpty {
            if !appliedSnapshotEpoch.isEmpty, incomingEpoch != appliedSnapshotEpoch {
                let incomingMs = epochMilliseconds(incomingEpoch)
                let appliedMs = epochMilliseconds(appliedSnapshotEpoch)
                if let incomingMs, let appliedMs, incomingMs < appliedMs {
                    // Late response from an older viewer process.
                    return false
                }
                epochChanged = true
                appliedSnapshotEpoch = incomingEpoch
                appliedSnapshotSeq = 0
                olderMessages = []
                loadedAllOlder = false
                windowRequestSerial += 1
                outlineRequestSerial += 1
                isDetachedWindow = false
                detachedMessages = []
                detachedNextBefore = nil
                detachedNextAfter = nil
                hasNewerHistory = false
                hasNewLiveWhileDetached = false
                isDetachedAtLiveTail = false
                visibilityBackfillSerial += 1
                visibilityBackfillTask?.cancel()
                visibilityBackfillTask = nil
                isBackfillingVisibility = false
                visibilityBackfillExhausted = false
                inputOutlineSupported = true
                Task { await refreshInputOutline() }
                if !snap.cursor.isEmpty {
                    lastEventId = snap.cursor
                } else {
                    lastEventId = nil
                }
            } else if appliedSnapshotEpoch.isEmpty {
                appliedSnapshotEpoch = incomingEpoch
                appliedSnapshotSeq = 0
            }
            if incomingEpoch == appliedSnapshotEpoch, incomingSeq > 0, incomingSeq < appliedSnapshotSeq {
                // A slower REST/SSE response from the same viewer epoch is stale; do
                // not let it overwrite a newer snapshot (e.g. drop a newly appended msg).
                return false
            }
            if incomingSeq > appliedSnapshotSeq { appliedSnapshotSeq = incomingSeq }
        }
        let wasBusy = sessionInfo.busy
        snapshot = snap
        if sessionInfo != snap.session { sessionInfo = snap.session }
        if runtime != snap.runtime { runtime = snap.runtime }
        var appliedCards = snap.cards
        #if DEBUG
        if let fixture = Self.debugWorkflowFixture {
            appliedCards.workflows = fixture
        }
        if let fixture = Self.debugSubagentsFixture {
            appliedCards.subagents = fixture
        }
        if let fixture = Self.debugBgFixture {
            appliedCards.bg = fixture
        }
        #endif
        if cards != appliedCards { cards = appliedCards }
        if queue != snap.cards.queue { queue = snap.cards.queue }

        if snap.session.busy {
            let nowMs = AppFormatting.nowMilliseconds()
            if let started = snap.session.busySinceMs, started > 0, started <= nowMs + 60_000 {
                if busySinceMs != started {
                    busySinceMs = started
                }
            } else if busySinceMs == nil || !wasBusy {
                // Old bridges do not publish runStartedAt: fall back to the current
                // turn's last user timestamp if it is plausibly this run, else now.
                busySinceMs = Self.fallbackTurnStartMs(messages: snap.messages, nowMs: nowMs) ?? nowMs
            }
        } else {
            busySinceMs = nil
        }

        // The REST snapshot loads `pageSize` messages (100), while the SSE stream may
        // carry a smaller tail window; keep earlier loaded messages so an SSE refresh
        // never shrinks the visible transcript back to a shorter page.
        let incoming = snap.messages
        var tailChanged = false
        if tailMessages != incoming {
            if incoming.isEmpty {
                tailMessages = incoming
                olderMessages = []
                loadedAllOlder = false
            } else if let first = incoming.first,
                      let overlap = tailMessages.firstIndex(where: { $0.id == first.id }) {
                // Keep only the prefix strictly before the incoming tail; if the session was
                // rewritten/truncated (no overlap), trust the fresh snapshot instead of
                // resurrecting stale messages.
                tailMessages = Array(tailMessages[..<overlap]) + incoming
            } else {
                // No overlap: the session was rewritten/truncated or this is the
                // first tail after a viewer epoch change; stale older pages must
                // not be merged back into the fresh transcript.
                olderMessages = []
                loadedAllOlder = false
                tailMessages = incoming
            }
            tailChanged = true
        } else if epochChanged {
            tailChanged = true
        }
        #if DEBUG
        if let notes = Self.debugNotesFixture {
            let existing = Set(tailMessages.map(\.id))
            let fresh = notes.filter { !existing.contains($0.id) }
            if !fresh.isEmpty {
                tailMessages += fresh
                tailChanged = true
            }
        }
        #endif
        if !isDetachedWindow {
            if tailChanged || olderMessages.isEmpty {
                rebuildMessages()
            }
            updateHistoryFlag(tailCount: tailMessages.count)
        } else if tailChanged, let newLast = tailMessages.last,
                  !detachedMessages.contains(where: { $0.id == newLast.id }) {
            if isDetachedAtLiveTail {
                appendLiveTailSuffix()
                hasNewLiveWhileDetached = false
                hasNewerHistory = false
                detachedNextAfter = nil
            } else {
                hasNewLiveWhileDetached = true
                if detachedNextAfter == nil {
                    detachedNextAfter = detachedMessages.last?.id
                    hasNewerHistory = detachedNextAfter != nil
                }
            }
        }
        syncOutlineAfterSnapshot(incoming)
        if !isDetachedWindow {
            scheduleVisibilityBackfillIfNeeded()
        }

        if lastEventId == nil, !snap.cursor.isEmpty {
            lastEventId = snap.cursor
        }

        if persist {
            schedulePersist(snap)
        }
        return true
    }

    private func schedulePersist(_ snap: SessionSnapshot) {
        let sinceLast = Date().timeIntervalSince(lastPersistAt)
        if !persistPending, sinceLast >= Self.persistMinInterval {
            persist(snap)
            return
        }
        // Throttle (not debounce): while a session streams, updates arrive every poll,
        // so a trailing-only timer would never fire; keep the one scheduled write.
        guard !persistPending else { return }
        persistPending = true
        let wait = max(0.05, Self.persistMinInterval - sinceLast)
        persistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self, self.persistPending, let latest = self.snapshot else { return }
            self.persistPending = false
            self.persistTask = nil
            self.persist(latest)
        }
    }

    private func persist(_ snap: SessionSnapshot) {
        lastPersistAt = Date()
        let snapshotCopy = snap
        let sid = sessionId
        let cacheActor = cache
        Task {
            try? await cacheActor.saveSnapshot(snapshotCopy, for: sid)
            let cursor = snapshotCopy.cursor.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cursor.isEmpty {
                try? await cacheActor.saveCursor(cursor, for: sid)
            }
        }
    }

    /// Artifacts per turn, keyed by that turn's final visible assistant message id.
    /// Memoized by the loaded window shape/runtime sequence so geometry updates do not
    /// rescan every tool call/result on each scroll frame.
    func artifactsByAssistant() -> [String: [TurnArtifact]] {
        let last = messages.last
        let key = [
            runtime.epoch,
            String(runtime.seq),
            String(messages.count),
            messages.first?.id ?? "",
            last?.id ?? "",
            String(last?.plainText.utf8.count ?? 0),
            String(last?.blocks.count ?? 0),
        ].joined(separator: "|")
        if key == artifactCacheKey { return artifactCache }
        let value = TurnArtifactExtractor.artifactsByAssistant(from: messages)
        artifactCacheKey = key
        artifactCache = value
        return value
    }

    /// Append new live-tail messages after the detached window's current last message
    /// (only used when the detached window already reaches the live tail end).
    private func appendLiveTailSuffix() {
        guard let lastId = detachedMessages.last?.id else { return }
        let seen = Set(detachedMessages.map(\.id))
        let suffix: [Message]
        if let index = tailMessages.firstIndex(where: { $0.id == lastId }) {
            suffix = Array(tailMessages[(index + 1)...])
        } else if let final = tailMessages.last {
            // Tail window had no overlap (session rewritten): only accept the new tail
            // if it directly extends what we can identify; otherwise leave for reload.
            suffix = seen.contains(final.id) ? [] : [final]
        } else {
            suffix = []
        }
        var appended: [Message] = []
        var added = seen
        for message in suffix where added.insert(message.id).inserted {
            appended.append(message)
        }
        guard !appended.isEmpty else { return }
        detachedMessages += appended
        messages = detachedMessages
    }

    private func rebuildMessages() {
        guard !isDetachedWindow else { return }
        var seen = Set<String>()
        var merged: [Message] = []
        merged.reserveCapacity(olderMessages.count + tailMessages.count)
        for message in olderMessages where seen.insert(message.id).inserted {
            merged.append(message)
        }
        for message in tailMessages where seen.insert(message.id).inserted {
            merged.append(message)
        }
        if merged != messages {
            messages = merged
        }
        if !inputOutlineSupported {
            inputOutline = messages.compactMap { outlineItem(for: $0) }
        }
    }

    private func updateHistoryFlag(tailCount: Int) {
        if loadedAllOlder {
            hasMoreHistory = false
        } else if olderMessages.isEmpty {
            hasMoreHistory = tailCount >= Self.pageSize
        } else {
            hasMoreHistory = true
        }
    }

    /// A long single turn can fill the last page with hidden tool/assistant rows
    /// (thinking/toolCall/toolResult). Without backfilling, the app shows the "no
    /// messages yet" empty state while the session is actually busy and has history.
    private func scheduleVisibilityBackfillIfNeeded() {
        guard started, !isDetachedWindow, !isLoadingOlder,
              !isBackfillingVisibility, !visibilityBackfillExhausted,
              hasMoreHistory, !messages.isEmpty,
              !messages.contains(where: { $0.hasVisibleContent }) else { return }
        visibilityBackfillSerial += 1
        let serial = visibilityBackfillSerial
        isBackfillingVisibility = true
        visibilityBackfillTask = Task { [weak self] in
            guard let self else { return }
            await self.backfillVisibleHistory()
            guard self.visibilityBackfillSerial == serial else { return }
            self.isBackfillingVisibility = false
            self.visibilityBackfillTask = nil
        }
    }

    private func backfillVisibleHistory() async {
        for _ in 0..<Self.visibilityBackfillMaxPages {
            if Task.isCancelled { return }
            guard !isDetachedWindow, !isLoadingOlder, hasMoreHistory,
                  !messages.isEmpty,
                  !messages.contains(where: { $0.hasVisibleContent }) else { return }
            let countBefore = messages.count
            await loadOlder()
            if Task.isCancelled { return }
            if messages.contains(where: { $0.hasVisibleContent }) { return }
            if messages.count <= countBefore {
                visibilityBackfillExhausted = true
                return
            }
        }
        if !messages.contains(where: { $0.hasVisibleContent }) {
            visibilityBackfillExhausted = true
        }
    }

    // MARK: - SSE

    private func subscribe() {
        streamTask?.cancel()
        streamTask = nil
        if !connection.isLive, !authFailed {
            if case .reconnecting = connection {
                // Keep showing the reconnect banner while the next attempt starts.
            } else {
                connection = .connecting
            }
        }
        let api = self.api
        let sid = self.sessionId
        let initialLastId = lastEventId
        streamTask = Task { [weak self] in
            let stream = api.events(sessionId: sid, lastEventId: initialLastId, limit: Self.pageSize)
            do {
                for try await event in stream {
                    if Task.isCancelled { break }
                    guard let self else { break }
                    self.handle(event: event)
                }
                if Task.isCancelled { return }
                guard let self else { return }
                self.scheduleReconnect()
            } catch {
                if Task.isCancelled { return }
                if APIErrorMessage.isCancellation(error) { return }
                guard let self else { return }
                if let apiError = error as? APIError, apiError.isUnauthorized {
                    self.authFailed = true
                    self.connection = .failed(self.settings.t("conn.authFailed"))
                    return
                }
                self.scheduleReconnect()
            }
        }
    }

    private func handle(event: SessionEvent) {
        // Only advance the resume cursor after the snapshot is accepted; a stale
        // or old-epoch event must not make the next reconnect skip live updates.
        guard applySnapshot(event.snapshot) else { return }
        if let id = event.id, !id.isEmpty {
            lastEventId = id
        } else if !event.snapshot.cursor.isEmpty {
            lastEventId = event.snapshot.cursor
        }
        reconnectAttempt = 0
        authFailed = false
        if connection != .live {
            connection = .live
        }
    }

    private func scheduleReconnect() {
        guard started else { return }
        reconnectAttempt += 1
        let attempt = reconnectAttempt
        connection = .reconnecting(attempt: attempt)
        streamTask?.cancel()
        let delay = api.retryPolicy.delay(forAttempt: attempt)
        streamTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                return
            }
            if Task.isCancelled { return }
            guard let self else { return }
            self.subscribe()
        }
    }

    // MARK: - Sending

    func send(text: String, images: [OutgoingImage] = [], deliverAs: String? = nil) async -> Bool {
        guard !sending else { return false }
        sending = true
        defer { sending = false }
        do {
            let result = try await api.sendMessage(
                sessionId: sessionId,
                text: text,
                images: images,
                deliverAs: deliverAs
            )
            if result.ok {
                let msg = result.msg.trimmingCharacters(in: .whitespacesAndNewlines)
                let steer = (deliverAs ?? "").lowercased() == "steer"
                let willQueue = !steer && (sessionInfo.busy || sessionInfo.pending || sessionInfo.queued > 0)
                let fallback = steer ? settings.t("toast.steered")
                    : (willQueue ? settings.t("toast.queued") : settings.t("toast.sent"))
                showToast(msg.isEmpty ? fallback : msg, style: .success)
                await refreshSnapshot(silent: true)
                return true
            }
            showToast(result.msg.isEmpty ? settings.t("toast.sendFailed") : result.msg, style: .error)
            return false
        } catch {
            if APIErrorMessage.isCancellation(error) { return false }
            showToast(APIErrorMessage.describe(error, settings: settings), style: .error)
            return false
        }
    }

    // MARK: - Actions

    @discardableResult
    func switchModel(_ model: String) async -> Bool {
        let label = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, !sending else { return false }
        sending = true
        defer { sending = false }
        do {
            let result = try await api.sendMessage(
                sessionId: sessionId,
                text: "/model \(label)",
                images: []
            )
            if result.ok {
                let msg = result.msg.trimmingCharacters(in: .whitespacesAndNewlines)
                showToast(msg.isEmpty ? String(format: settings.t("session.model.switched"),
                                              AppFormatting.modelShortName(label)) : msg,
                          style: .success)
                await refreshSnapshot(silent: true)
                return true
            }
            showToast(result.msg.isEmpty ? settings.t("session.model.switchFailed") : result.msg,
                      style: .error)
            return false
        } catch {
            if APIErrorMessage.isCancellation(error) { return false }
            showToast(APIErrorMessage.describe(error, settings: settings), style: .error)
            return false
        }
    }

    @discardableResult
    func reloadSession() async -> Bool {
        guard !isReloading else { return false }
        guard sessionInfo.live, sessionInfo.canWrite else {
            showToast(settings.t("session.reload.unavailable"), style: .info)
            return false
        }
        guard !sessionInfo.busy, busyAction == nil else {
            showToast(settings.t("session.reload.busy"), style: .info)
            return false
        }
        isReloading = true
        defer { isReloading = false }
        do {
            let result = try await api.reloadSession(sessionId: sessionId)
            if result.ok {
                let msg = result.msg.trimmingCharacters(in: .whitespacesAndNewlines)
                showToast(msg.isEmpty ? settings.t("session.reload.started") : msg, style: .success)
                // The bridge reloads its extensions inside the same pi process and closes
                // its HTTP listener briefly; refresh/reconnect after it comes back.
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                await refreshSnapshot(silent: true)
                if started, !connection.isLive { reconnect() }
                return true
            }
            let msg = result.msg.trimmingCharacters(in: .whitespacesAndNewlines)
            showToast(msg.isEmpty ? settings.t("session.reload.failed") : msg, style: .error)
            return false
        } catch {
            if APIErrorMessage.isCancellation(error) { return false }
            showToast(APIErrorMessage.describe(error, settings: settings), style: .error)
            return false
        }
    }

    /// Rename the session via `POST /sessions/<id>/title` (empty clears the custom name).
    /// Returns nil on success, or an inline error message for the rename sheet; never
    /// relies on the session toast, which is hidden behind the presented sheet.
    func renameSession(_ raw: String) async -> String? {
        guard !sending else { return settings.t("session.rename.busy") }
        sending = true
        defer { sending = false }
        do {
            let result = try await api.setSessionTitle(sessionId: sessionId, title: raw)
            await refreshSnapshot(silent: true)
            let shown = result.title.trimmingCharacters(in: .whitespacesAndNewlines)
            showToast(
                shown.isEmpty
                    ? settings.t("session.rename.saved")
                    : String(format: settings.t("session.rename.savedTo"), shown as NSString),
                style: .success
            )
            return nil
        } catch {
            if APIErrorMessage.isCancellation(error) { return nil }
            if let apiError = error as? APIError {
                switch apiError.statusCode {
                case 501:
                    return settings.t("session.rename.unsupported")
                case 404:
                    return settings.t("session.rename.notFound")
                case 409:
                    return settings.t("session.rename.notLive")
                case 423:
                    return settings.t("session.rename.running")
                default:
                    break
                }
            }
            return APIErrorMessage.describe(error, settings: settings)
        }
    }

    func setThinking(_ level: String) async -> Bool {
        let value = level.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty, !sending else { return false }
        sending = true
        defer { sending = false }
        do {
            let result = try await api.sendMessage(
                sessionId: sessionId,
                text: "/thinking \(value)",
                images: []
            )
            let msg = result.msg.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.ok {
                if !msg.isEmpty { showToast(msg, style: .success) }
                await refreshSnapshot(silent: true)
                return true
            }
            showToast(msg.isEmpty ? settings.t("session.thinking.failed") : msg, style: .error)
            return false
        } catch {
            if APIErrorMessage.isCancellation(error) { return false }
            showToast(APIErrorMessage.describe(error, settings: settings), style: .error)
            return false
        }
    }

    func resumeSession() async {
        guard !isResuming else { return }
        isResuming = true
        defer { isResuming = false }
        do {
            let result = try await api.resumeSession(sessionId: sessionId)
            let resumedId = (result.sessionId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if result.ok || !resumedId.isEmpty {
                let message = result.msg.trimmingCharacters(in: .whitespacesAndNewlines)
                showToast(message.isEmpty ? settings.t("session.resume.success") : message, style: .success)
                await refreshSnapshot(silent: true)
                if started, !connection.isLive {
                    reconnect()
                }
            } else {
                let message = result.msg.trimmingCharacters(in: .whitespacesAndNewlines)
                showToast(message.isEmpty ? settings.t("session.resume.failed") : message, style: .error)
            }
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            showToast(APIErrorMessage.describe(error, settings: settings), style: .error)
        }
    }

    func performAction(_ action: String, payload: ActionPayload? = nil) async {
        _ = await runAction(action, payload: payload, busyKey: action)
    }

    func submitAsk(toolCallId: String, answers: [AskAnswer]) async {
        _ = await runAction(
            "answer",
            payload: .answer(toolCallId: toolCallId, cancel: false, answers: answers),
            busyKey: "answer:\(toolCallId)"
        )
    }

    /// Fork the conversation at a message entry: the original session stays untouched
    /// and a new session (with history through that entry) opens. Returns the new id.
    @discardableResult
    func fork(at entryId: String) async -> String? {
        guard busyAction == nil else { return nil }
        guard !sessionInfo.busy else {
            showToast(settings.t("session.fork.busy"), style: .info)
            return nil
        }
        busyAction = "fork:\(entryId)"
        defer { busyAction = nil }
        do {
            let result = try await api.fork(sessionId: sessionId, entryId: entryId)
            let newId = (result.sessionId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if result.ok, !newId.isEmpty {
                showToast(settings.t("session.fork.opened"), style: .success)
                return newId
            }
            let msg = result.msg.trimmingCharacters(in: .whitespacesAndNewlines)
            showToast(msg.isEmpty ? settings.t("session.fork.failed") : msg, style: .error)
            return nil
        } catch {
            if APIErrorMessage.isCancellation(error) { return nil }
            if let apiError = error as? APIError {
                switch apiError.statusCode {
                case 409, 423:
                    let message = apiError.message.trimmingCharacters(in: .whitespacesAndNewlines)
                    showToast(message.isEmpty ? settings.t("session.fork.busy") : message,
                              style: .info)
                    return nil
                case 404, 501:
                    showToast(settings.t("session.fork.unsupported"), style: .info)
                    return nil
                default:
                    break
                }
            }
            showToast(APIErrorMessage.describe(error, settings: settings), style: .error)
            return nil
        }
    }

    func cancelAsk(toolCallId: String) async {
        _ = await runAction(
            "answer",
            payload: .answer(toolCallId: toolCallId, cancel: true, answers: []),
            busyKey: "answer:\(toolCallId)"
        )
    }

    /// Reply to a bridge-brokered blocking ctx.ui dialog (confirm/select/input).
    func answerUiDialog(_ dialog: UiDialog, value: String? = nil, cancel: Bool = false) async {
        _ = await runAction(
            "uianswer",
            payload: .uiAnswer(id: dialog.id, value: value, cancel: cancel),
            busyKey: "uianswer:\(dialog.id)"
        )
    }

    func killBackground(id: String) async {
        _ = await runAction("bgkill", payload: .bgkill(id: id), busyKey: "bgkill:\(id)")
    }

    func deleteQueueItem(index: Int) async {
        _ = await runAction("qdel", payload: .index(index), busyKey: "qdel")
    }

    func moveQueueItem(index: Int, delta: Int) async {
        _ = await runAction("qmove", payload: .move(i: index, d: delta), busyKey: "qmove")
    }

    @discardableResult
    func addQueueItem(text: String) async -> Bool {
        await runAction("qadd", payload: .text(text), busyKey: "qadd")
    }

    @discardableResult
    func editQueueItem(index: Int, text: String) async -> Bool {
        guard busyAction == nil else { return false }
        busyAction = "qedit"
        defer { busyAction = nil }
        do {
            let result = try await api.action(
                sessionId: sessionId,
                action: "qedit",
                payload: ActionPayload(text: text, i: index)
            )
            let msg = result.msg.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.ok {
                showToast(msg.isEmpty ? settings.t("queue.edit.updated") : msg, style: .success)
                await refreshQueue(showErrors: false)
                await refreshSnapshot(silent: true)
                return true
            }
            showToast(msg.isEmpty ? settings.t("queue.edit.failed") : msg, style: .error)
            return false
        } catch {
            if APIErrorMessage.isCancellation(error) { return false }
            showToast(APIErrorMessage.describe(error, settings: settings), style: .error)
            return false
        }
    }

    func clearQueue() async {
        _ = await runAction("qclear", payload: nil, busyKey: "qclear")
    }

    func runQueue() async {
        _ = await runAction("qrun", payload: nil, busyKey: "qrun")
    }

    @discardableResult
    private func runAction(_ action: String, payload: ActionPayload?, busyKey: String) async -> Bool {
        guard busyAction == nil else { return false }
        busyAction = busyKey
        defer { busyAction = nil }
        do {
            let result = try await api.action(sessionId: sessionId, action: action, payload: payload)
            if result.ok {
                let msg = result.msg.trimmingCharacters(in: .whitespacesAndNewlines)
                showToast(msg.isEmpty ? settings.t("toast.done") : msg, style: .success)
            } else {
                showToast(result.msg.isEmpty ? settings.t("toast.actionFailed") : result.msg, style: .error)
            }
            if Self.queueActions.contains(action) {
                await refreshQueue(showErrors: false)
            }
            await refreshSnapshot(silent: true)
            return result.ok
        } catch {
            if APIErrorMessage.isCancellation(error) { return false }
            showToast(APIErrorMessage.describe(error, settings: settings), style: .error)
            return false
        }
    }

    // MARK: - Toast

    func showToast(_ text: String, style: ToastStyle) {
        toast = ToastMessage(text: text, style: style)
    }
}
