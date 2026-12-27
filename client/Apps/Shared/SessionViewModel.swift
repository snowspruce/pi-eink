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
    @Published private(set) var errorMessage: String?
    @Published private(set) var busyAction: String?
    @Published private(set) var sending = false
    @Published private(set) var isResuming = false
    @Published private(set) var isReloading = false
    @Published private(set) var busySinceMs: Int?
    @Published private(set) var queue: [QueueItem] = []
    @Published var toast: ToastMessage?

    private var olderMessages: [Message] = []
    private var tailMessages: [Message] = []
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
    private var artifactCacheKey = ""
    private var artifactCache: [TurnArtifact] = []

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
        if snapshot == nil {
            isLoading = true
            await loadCached()
            await refreshSnapshot(silent: false)
        } else {
            await refreshSnapshot(silent: true)
        }
        subscribe()
    }

    /// Cancels the active event stream. Called when the view disappears or the session
    /// is switched so no stale stream keeps updating the UI.
    func stop() {
        streamTask?.cancel()
        streamTask = nil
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
        guard let before = messages.first?.id, !before.isEmpty else {
            hasMoreHistory = false
            return
        }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            let page = try await api.messages(sessionId: sessionId, before: before, limit: Self.pageSize)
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
            if busySinceMs == nil || !wasBusy {
                busySinceMs = AppFormatting.nowMilliseconds()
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
        if tailChanged || olderMessages.isEmpty {
            rebuildMessages()
        }
        updateHistoryFlag(tailCount: tailMessages.count)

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

    /// Artifacts for the last visible assistant reply, memoized by the tail shape
    /// so ScrollView geometry updates do not rescan every tool call/result.
    func artifacts(forFinalAssistantId id: String?) -> [TurnArtifact] {
        guard let id else { return [] }
        let last = messages.last
        let key = "\(id)|\(messages.count)|\(last?.id ?? "")|\(last?.plainText.utf8.count ?? 0)|\(last?.blocks.count ?? 0)"
        if key == artifactCacheKey { return artifactCache }
        let value = TurnArtifactExtractor.artifacts(from: messages, finalAssistantId: id)
        artifactCacheKey = key
        artifactCache = value
        return value
    }

    private func rebuildMessages() {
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

    func send(text: String, imageBase64: String?, mime: String?) async -> Bool {
        guard !sending else { return false }
        sending = true
        defer { sending = false }
        do {
            let result = try await api.sendMessage(
                sessionId: sessionId,
                text: text,
                imageBase64: imageBase64,
                mime: mime
            )
            if result.ok {
                let msg = result.msg.trimmingCharacters(in: .whitespacesAndNewlines)
                let willQueue = sessionInfo.busy || sessionInfo.pending || sessionInfo.queued > 0
                let fallback = willQueue ? settings.t("toast.queued") : settings.t("toast.sent")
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
                imageBase64: nil,
                mime: nil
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

    func setThinking(_ level: String) async -> Bool {
        let value = level.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty, !sending else { return false }
        sending = true
        defer { sending = false }
        do {
            let result = try await api.sendMessage(
                sessionId: sessionId,
                text: "/thinking \(value)",
                imageBase64: nil,
                mime: nil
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

    func cancelAsk(toolCallId: String) async {
        _ = await runAction(
            "answer",
            payload: .answer(toolCallId: toolCallId, cancel: true, answers: []),
            busyKey: "answer:\(toolCallId)"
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
