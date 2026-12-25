import Foundation
import SwiftUI
import PiKit
#if os(iOS)
import BackgroundTasks
#endif

/// Keychain-backed token store with a file fallback for environments where Keychain
/// access is unavailable (for example unsigned local macOS builds).
final class ResilientTokenStore: TokenStore, @unchecked Sendable {
    private let keychain: KeychainTokenStore
    private let fallback: FileTokenStore

    init(
        service: String = "pi-eink",
        account: String = "device-token",
        fallback: FileTokenStore = FileTokenStore(fileURL: FileTokenStore.defaultFileURL())
    ) {
        self.keychain = KeychainTokenStore(service: service, account: account)
        self.fallback = fallback
    }

    func loadToken() throws -> String? {
        if let token = try? keychain.loadToken(), !token.isEmpty {
            return token
        }
        return try fallback.loadToken()
    }

    func saveToken(_ token: String) throws {
        do {
            try keychain.saveToken(token)
            try? fallback.deleteToken()
        } catch {
            try fallback.saveToken(token)
        }
    }

    func deleteToken() throws {
        try? keychain.deleteToken()
        try fallback.deleteToken()
    }
}

enum PairError: Error {
    case invalidServer
    case emptyToken
    case emptyResponse
    case server(APIError)
    case storage(String)
}

@MainActor
final class AppModel: ObservableObject {
    static let defaultServerString = "https://eink.blueberry.cafe"

    private static let lastServerKey = "pi.lastServerURL"
    private static let lastSessionKey = "pi.lastSessionId"

    /// Weak reference used by the iOS background refresh handler.
    static weak var current: AppModel?

    @Published private(set) var isPaired: Bool
    @Published private(set) var serverURL: URL
    @Published private(set) var deviceName: String
    @Published private(set) var deviceId: String?
    @Published private(set) var caps: String?
    @Published private(set) var lastServerString: String
    @Published private(set) var sessionGeneration = 0
    @Published var pendingSessionId: String?
    @Published private(set) var lastSessionId: String?

    let settings: AppSettings
    let tokenStore: TokenStore
    let configStore: ServerConfigStore
    let cache: SessionCache
    private(set) var api: APIClient

    var isReadOnly: Bool { caps == "readonly" }
    var canWrite: Bool { caps != "readonly" }

    static var defaultDeviceName: String {
        #if os(iOS)
        return "iPhone"
        #else
        return "Mac"
        #endif
    }

    init(
        settings: AppSettings,
        tokenStore: TokenStore? = nil,
        configStore: ServerConfigStore? = nil,
        cache: SessionCache? = nil
    ) {
        self.settings = settings
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        let e2eBase = (env["PI_E2E_BASE_URL"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let e2eToken = (env["PI_E2E_TOKEN"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let e2eDeepLink = (env["PI_E2E_DEEPLINK"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !e2eBase.isEmpty, !e2eToken.isEmpty, let e2eURL = AppModel.normalizeServerURL(e2eBase) {
            // Fixture runs reuse constant session/image URLs while the served image can
            // change; drop URLSession's persistent HTTP cache so screenshots/tests see
            // the current fixture bytes instead of a prior run's response.
            URLCache.shared.removeAllCachedResponses()
            let resolvedTokenStore: TokenStore = tokenStore ?? MemoryTokenStore(token: e2eToken)
            let e2eCache = cache ?? SessionCache(
                directory: FileManager.default.temporaryDirectory
                    .appendingPathComponent("pi-e2e-cache-\(UUID().uuidString)", isDirectory: true)
            )
            self.tokenStore = resolvedTokenStore
            self.configStore = configStore ?? ServerConfigStore.defaultStore()
            self.cache = e2eCache
            self.serverURL = e2eURL
            self.lastServerString = e2eURL.absoluteString
            self.deviceName = AppModel.defaultDeviceName
            self.deviceId = "e2e"
            self.caps = "full"
            self.isPaired = env["PI_E2E_FORCE_PAIR"] != "1"
            self.pendingSessionId = nil
            if !e2eDeepLink.isEmpty, let deepLinkURL = URL(string: e2eDeepLink),
               case .session(let id)? = DeepLink.parse(deepLinkURL) {
                self.pendingSessionId = id
            }
            self.lastSessionId = nil
            self.api = APIClient(baseURL: e2eURL, tokenStore: resolvedTokenStore)
            AppModel.current = self
            return
        }
        #endif
        let resolvedTokenStore = tokenStore ?? ResilientTokenStore()
        let resolvedConfigStore = configStore ?? ServerConfigStore.defaultStore()
        let resolvedCache = cache ?? SessionCache()
        self.tokenStore = resolvedTokenStore
        self.configStore = resolvedConfigStore
        self.cache = resolvedCache

        let storedConfig = try? resolvedConfigStore.load()
        let persistedServerString = UserDefaults.standard.string(forKey: Self.lastServerKey) ?? ""
        let resolvedURL = storedConfig?.baseURL
            ?? AppModel.normalizeServerURL(persistedServerString)
            ?? URL(string: Self.defaultServerString)!
        let token = (try? resolvedTokenStore.loadToken()) ?? nil
        let paired = !(token ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        self.serverURL = resolvedURL
        self.lastServerString = persistedServerString.isEmpty ? resolvedURL.absoluteString : persistedServerString
        self.deviceName = storedConfig?.deviceName ?? AppModel.defaultDeviceName
        self.deviceId = storedConfig?.deviceId
        self.caps = nil
        self.isPaired = paired
        self.pendingSessionId = nil
        let storedLastSession = UserDefaults.standard.string(forKey: Self.lastSessionKey) ?? ""
        let trimmedLastSession = storedLastSession.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lastSessionId = trimmedLastSession.isEmpty ? nil : trimmedLastSession
        self.api = APIClient(baseURL: resolvedURL, tokenStore: resolvedTokenStore)
        AppModel.current = self
    }

    // MARK: - Deep links

    /// Routes `piapp://session/<id>` (and `piapp:///session/<id>`) into `pendingSessionId`;
    /// unknown or malformed URLs are ignored.
    func handleIncomingURL(_ url: URL) {
        guard case .session(let id)? = DeepLink.parse(url) else { return }
        pendingSessionId = id
    }

    // MARK: - Background refresh / last session

    /// Remembers the most recently opened/synced session for background refresh and
    /// cold-start fallback.
    func noteSessionOpened(_ sessionId: String) {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lastSessionId = trimmed
        UserDefaults.standard.set(trimmed, forKey: Self.lastSessionKey)
    }

    func scheduleBackgroundRefresh() {
        #if os(iOS)
        guard isPaired else { return }
        AppBackground.scheduleNext()
        #endif
    }

    /// Refreshes the last session snapshot into `SessionCache` for offline cold start.
    /// Always reschedules the next refresh before invoking `completion`.
    func performBackgroundRefresh(completion: @escaping (Bool) -> Void) {
        guard isPaired else {
            completion(false)
            return
        }
        let resolvedLast = lastSessionId
            ?? UserDefaults.standard.string(forKey: Self.lastSessionKey)
            ?? ""
        let sessionId = resolvedLast.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionId.isEmpty else {
            completion(false)
            return
        }
        let api = self.api
        let cache = self.cache
        Task { @MainActor in
            var success = false
            do {
                let snapshot = try await api.snapshot(sessionId: sessionId, limit: SessionViewModel.pageSize)
                try await cache.saveSnapshot(snapshot, for: sessionId)
                let cursor = snapshot.cursor.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cursor.isEmpty {
                    try await cache.saveCursor(cursor, for: sessionId)
                }
                noteSessionOpened(sessionId)
                success = true
            } catch {
                success = false
                #if DEBUG
                print("Background refresh failed for \(sessionId): \(error)")
                #endif
                if let apiError = error as? APIError, apiError.statusCode == 404 {
                    lastSessionId = nil
                    UserDefaults.standard.removeObject(forKey: Self.lastSessionKey)
                }
            }
            completion(success)
        }
    }

    /// Accepts `host`, `http://host:port`, `https://host/` or a URL already ending in
    /// `/api/v1` and returns the normalized base URL without trailing slash or API path.
    nonisolated static func normalizeServerURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            text = "https://" + text
        }
        guard var components = URLComponents(string: text) else { return nil }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        guard let host = components.host, !host.isEmpty else { return nil }
        components.query = nil
        components.fragment = nil
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        if path.hasSuffix("/api/v1") {
            path = String(path.dropLast("/api/v1".count))
        }
        components.path = path
        return components.url
    }

    func pair(serverInput: String, masterToken: String, deviceName rawName: String) async throws {
        guard let url = AppModel.normalizeServerURL(serverInput) else {
            throw PairError.invalidServer
        }
        let master = masterToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !master.isEmpty else { throw PairError.emptyToken }
        let trimmedName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? AppModel.defaultDeviceName : trimmedName

        let client = APIClient(baseURL: url, tokenStore: tokenStore)
        let response: PairResponse
        do {
            response = try await client.pair(token: master, name: finalName)
        } catch let error as APIError {
            throw PairError.server(error)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PairError.server(APIError(kind: .transport, message: error.localizedDescription))
        }
        guard !response.deviceToken.isEmpty else { throw PairError.emptyResponse }
        do {
            try configStore.save(ServerConfig(baseURL: url, deviceName: finalName, deviceId: response.deviceId))
        } catch {
            throw PairError.storage(error.localizedDescription)
        }
        UserDefaults.standard.set(serverInput.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.lastServerKey)
        lastServerString = serverInput.trimmingCharacters(in: .whitespacesAndNewlines)
        api = client
        serverURL = url
        deviceName = finalName
        deviceId = response.deviceId
        caps = response.caps.isEmpty ? "full" : response.caps
        isPaired = true
        sessionGeneration += 1
    }

    /// Fetch `/me` to learn whether this device token is full or read-only.
    func refreshMe() async {
        guard isPaired else { return }
        do {
            let me = try await api.me()
            if !me.caps.isEmpty {
                caps = me.caps
            }
        } catch {
            // Keep optimistic caps on network blips; write attempts still hit the
            // server-side readonly enforcement.
        }
    }

    func describePairError(_ error: Error) -> String {
        if let pairError = error as? PairError {
            switch pairError {
            case .invalidServer:
                return settings.t("pair.error.invalidServer")
            case .emptyToken:
                return settings.t("pair.error.emptyToken")
            case .emptyResponse:
                return settings.t("pair.error.emptyResponse")
            case .storage(let message):
                return "\(settings.t("pair.error.storage")): \(message)"
            case .server(let apiError):
                if apiError.statusCode == 429 || apiError.code == "too_many_attempts" {
                    return settings.t("pair.error.tooMany")
                }
                if apiError.statusCode == 403 || apiError.code == "invalid_token" {
                    return settings.t("pair.error.invalidToken")
                }
                if apiError.statusCode == 404 {
                    return settings.t("pair.error.notFound")
                }
                if apiError.kind == .transport {
                    return "\(settings.t("pair.error.network")): \(apiError.message)"
                }
                if apiError.kind == .decoding || apiError.kind == .invalidResponse {
                    return settings.t("pair.error.notFound")
                }
                return "HTTP \(apiError.statusCode ?? 0): \(apiError.message)"
            }
        }
        if error is CancellationError { return settings.t("error.cancelled") }
        return error.localizedDescription
    }

    func logout() {
        let previous = serverURL.absoluteString
        try? tokenStore.deleteToken()
        try? configStore.clear()
        UserDefaults.standard.set(previous, forKey: Self.lastServerKey)
        lastServerString = previous
        deviceId = nil
        caps = nil
        api = APIClient(baseURL: serverURL, tokenStore: tokenStore)
        isPaired = false
        sessionGeneration += 1
    }

    // MARK: - Running sessions (macOS MenuBarExtra)

    #if os(macOS)
    /// On-screen sessions registered by `SessionView` (deduped by session id) for the
    /// MenuBarExtra running list and its stop/continue actions.
    @Published private(set) var runningSessions: [MacRunningSession] = []
    private var runningEntries: [MacRunningSessionEntry] = []
    private var runningOwners: [String: MacRunningSessionOwner] = [:]

    func registerRunningSession(token: String, viewModel: SessionViewModel, session: MacRunningSession) {
        pruneStaleRunningSessions()
        runningOwners[token] = MacRunningSessionOwner(viewModel: viewModel, session: session)
        runningEntries = MacRunningSessions.upsert(runningEntries, token: token, session: session)
        runningSessions = MacRunningSessions.visible(runningEntries)
    }

    func unregisterRunningSession(token: String) {
        pruneStaleRunningSessions()
        runningOwners.removeValue(forKey: token)
        runningEntries = MacRunningSessions.remove(runningEntries, token: token)
        runningSessions = MacRunningSessions.visible(runningEntries)
    }

    /// View model of a registered running session (nil once the window is gone).
    func runningSessionViewModel(id: String) -> SessionViewModel? {
        runningOwners.values.first { $0.session.id == id }?.viewModel
    }

    /// Drops owners whose view model was already deallocated without unregistering.
    private func pruneStaleRunningSessions() {
        let stale = runningOwners.filter { $0.value.viewModel == nil }.map(\.key)
        guard !stale.isEmpty else { return }
        for token in stale {
            runningOwners.removeValue(forKey: token)
            runningEntries = MacRunningSessions.remove(runningEntries, token: token)
        }
        runningSessions = MacRunningSessions.visible(runningEntries)
    }
    #endif
}
