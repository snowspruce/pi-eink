import Foundation
import SwiftUI
import PiKit
#if os(iOS)
import BackgroundTasks
import UIKit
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

/// File-backed pin store mirroring `FileTokenStore` (0600, atomic write) for
/// environments where Keychain access is unavailable (unsigned local macOS builds).
final class FilePinStore: E2EEPinStore, @unchecked Sendable {
    let fileURL: URL
    private let lock = NSLock()

    init(fileURL: URL = FilePinStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    static func defaultFileURL() -> URL {
        FileTokenStore.defaultFileURL()
            .deletingLastPathComponent()
            .appendingPathComponent("e2ee-pin", isDirectory: false)
    }

    func loadPin() throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        guard let pin = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !pin.isEmpty
        else {
            return nil
        }
        return pin
    }

    func savePin(_ pin: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(pin.utf8).write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    func deletePin() throws {
        lock.lock()
        defer { lock.unlock() }
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }
}

/// Keychain-backed E2EE server public key pin with a file fallback; mirrors
/// `ResilientTokenStore`. The pin is not secret (it is the server's public key) but its
/// integrity is critical: a swapped pin makes the Noise NK handshake fail closed.
final class ResilientPinStore: E2EEPinStore, @unchecked Sendable {
    private let keychain: KeychainPinStore
    private let fallback: FilePinStore

    init(
        service: String = "pi-eink",
        account: String = "e2ee-pinned-key",
        fallback: FilePinStore = FilePinStore()
    ) {
        self.keychain = KeychainPinStore(service: service, account: account)
        self.fallback = fallback
    }

    private func isValidPin(_ pin: String) -> Bool {
        guard let raw = Data(base64Encoded: pin.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return false
        }
        return raw.count == 32
    }

    func loadPin() throws -> String? {
        if let pin = try? keychain.loadPin(), isValidPin(pin) {
            return pin
        }
        if let pin = try? fallback.loadPin(), isValidPin(pin) {
            return pin
        }
        return nil
    }

    func savePin(_ pin: String) throws {
        do {
            try keychain.savePin(pin)
            try? fallback.deletePin()
        } catch {
            try fallback.savePin(pin)
        }
    }

    func deletePin() throws {
        try? keychain.deletePin()
        try fallback.deletePin()
    }
}

enum PairError: Error {
    case invalidServer
    case emptyToken
    case emptyResponse
    case invalidPairingCode
    case e2eeUnavailable
    case e2ee(E2EEError)
    case server(APIError)
    case storage(String)
}

@MainActor
final class AppModel: ObservableObject {
    /// Fallback URL used only while unpaired (PairView leaves the field empty).
    static let unpairedServerURL = URL(string: "http://127.0.0.1:8000")!

    private static let lastServerKey = "pi.lastServerURL"
    private static let lastSessionKey = "pi.lastSessionId"

    /// Weak reference used by the iOS background refresh handler.
    static weak var current: AppModel?

    @Published private(set) var isPaired: Bool
    /// A device token exists but no valid E2EE pin (old install upgraded without
    /// re-pairing): pair again, never fall back to plaintext.
    @Published private(set) var needsRepairForE2EE: Bool
    @Published private(set) var serverURL: URL
    @Published private(set) var deviceName: String
    @Published private(set) var deviceId: String?
    @Published private(set) var caps: String?
    @Published private(set) var serverSupportsPush: Bool = false
    @Published private(set) var lastServerString: String
    @Published private(set) var sessionGeneration = 0
    @Published var pendingSessionId: String?
    /// Raw `piapp://pair#...` code from a deep link, consumed by PairView prefill.
    @Published var pendingPairingCode: String?
    @Published private(set) var lastSessionId: String?

    let settings: AppSettings
    let tokenStore: TokenStore
    let pinStore: E2EEPinStore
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
        pinStore: E2EEPinStore? = nil,
        configStore: ServerConfigStore? = nil,
        cache: SessionCache? = nil
    ) {
        self.settings = settings
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        let e2eBase = (env["PI_E2E_BASE_URL"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let e2eToken = (env["PI_E2E_TOKEN"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let e2eDeepLink = (env["PI_E2E_DEEPLINK"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let e2ePin = (env["PI_E2E_E2EE_PIN"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !e2eBase.isEmpty, !e2eToken.isEmpty, let e2eURL = AppModel.normalizeServerURL(e2eBase) {
            // Fixture runs reuse constant session/image URLs while the served image can
            // change; drop URLSession's persistent HTTP cache so screenshots/tests see
            // the current fixture bytes instead of a prior run's response.
            URLCache.shared.removeAllCachedResponses()
            let resolvedTokenStore: TokenStore = tokenStore ?? MemoryTokenStore(token: e2eToken)
            let e2eConfig = AppModel.e2eeConfiguration(fromPin: e2ePin)
            let e2eCache = cache ?? SessionCache(
                directory: FileManager.default.temporaryDirectory
                    .appendingPathComponent("pi-e2e-cache-\(UUID().uuidString)", isDirectory: true)
            )
            self.tokenStore = resolvedTokenStore
            self.pinStore = pinStore ?? MemoryPinStore(pin: e2eConfig?.pinString)
            self.configStore = configStore ?? ServerConfigStore.defaultStore()
            self.cache = e2eCache
            self.serverURL = e2eURL
            self.lastServerString = e2eURL.absoluteString
            self.deviceName = AppModel.defaultDeviceName
            self.deviceId = "e2e"
            self.caps = "full"
            self.needsRepairForE2EE = false
            self.pendingPairingCode = nil
            self.pendingSessionId = nil
            let forceUnpaired = env["PI_E2E_FORCE_PAIR"] == "1"
            // DEBUG fixture branch only: E2EE is used whenever PI_E2E_E2EE_PIN is set;
            // the plaintext client is kept solely so existing UI/gate fixtures keep
            // working without a pin. Production initializers never fall back to plaintext.
            if let e2eConfig {
                self.api = APIClient(baseURL: e2eURL, tokenStore: resolvedTokenStore, e2ee: e2eConfig)
                self.isPaired = !forceUnpaired
            } else if e2ePin.isEmpty {
                self.api = APIClient(baseURL: e2eURL, tokenStore: resolvedTokenStore)
                self.isPaired = !forceUnpaired
            } else {
                // Malformed PI_E2E_E2EE_PIN fails closed instead of silently using plaintext.
                self.api = AppModel.unpairedClient(baseURL: e2eURL)
                self.isPaired = false
            }
            if !e2eDeepLink.isEmpty, let deepLinkURL = URL(string: e2eDeepLink),
               let link = DeepLink.parse(deepLinkURL) {
                switch link {
                case .session(let id):
                    self.pendingSessionId = id
                case .pair:
                    self.pendingPairingCode = deepLinkURL.absoluteString
                @unknown default:
                    break
                }
            }
            self.lastSessionId = nil
            AppModel.current = self
            #if os(iOS)
            PushNotifications.registerCategories(settings: settings)
            #endif
            return
        }
        #endif
        let resolvedTokenStore = tokenStore ?? ResilientTokenStore()
        let resolvedPinStore = pinStore ?? ResilientPinStore()
        let resolvedConfigStore = configStore ?? ServerConfigStore.defaultStore()
        let resolvedCache = cache ?? SessionCache()
        self.tokenStore = resolvedTokenStore
        self.pinStore = resolvedPinStore
        self.configStore = resolvedConfigStore
        self.cache = resolvedCache

        let storedConfig = try? resolvedConfigStore.load()
        let persistedServerString = UserDefaults.standard.string(forKey: Self.lastServerKey) ?? ""
        let resolvedURL = storedConfig?.baseURL
            ?? AppModel.normalizeServerURL(persistedServerString)
            ?? Self.unpairedServerURL
        let token = (try? resolvedTokenStore.loadToken()) ?? nil
        let hasToken = !(token ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let pinRaw = (try? resolvedPinStore.loadPin()) ?? nil
        let e2eeConfig = AppModel.e2eeConfiguration(fromPin: pinRaw)

        self.serverURL = resolvedURL
        self.lastServerString = persistedServerString.isEmpty
            ? (storedConfig?.baseURL.absoluteString ?? "")
            : persistedServerString
        self.deviceName = storedConfig?.deviceName ?? AppModel.defaultDeviceName
        self.deviceId = storedConfig?.deviceId
        self.caps = nil
        // Paired requires both the device token and a valid 32-byte pinned server key.
        self.isPaired = hasToken && e2eeConfig != nil
        self.needsRepairForE2EE = hasToken && e2eeConfig == nil
        self.pendingPairingCode = nil
        self.pendingSessionId = nil
        let storedLastSession = UserDefaults.standard.string(forKey: Self.lastSessionKey) ?? ""
        let trimmedLastSession = storedLastSession.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lastSessionId = trimmedLastSession.isEmpty ? nil : trimmedLastSession
        // Paired devices always talk to the server through E2EE; unpaired/repair states
        // get a token-less plaintext client for unpaired UI only (health / e2ee info).
        if let e2eeConfig {
            self.api = APIClient(baseURL: resolvedURL, tokenStore: resolvedTokenStore, e2ee: e2eeConfig)
        } else {
            self.api = AppModel.unpairedClient(baseURL: resolvedURL)
        }
        AppModel.current = self
        #if os(iOS)
        PushNotifications.registerCategories(settings: settings)
        #endif
    }

    // MARK: - Deep links

    /// Routes `piapp://session/<id>` (and `piapp:///session/<id>`) into `pendingSessionId`
    /// and `piapp://pair#...` into `pendingPairingCode` for PairView prefill; unknown or
    /// malformed URLs are ignored.
    func handleIncomingURL(_ url: URL) {
        guard let link = DeepLink.parse(url) else { return }
        switch link {
        case .session(let id):
            pendingSessionId = id
        case .pair:
            pendingPairingCode = url.absoluteString
        @unknown default:
            break
        }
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
        // Cleartext HTTP is only allowed for loopback/LAN/.local hosts (matches the
        // NSAllowsLocalNetworking ATS exception); public servers must use HTTPS.
        guard ServerURLPolicy.isAllowed(scheme: scheme, host: host) else { return nil }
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

    /// Standard base64 of a 32-byte raw server public key; nil when missing/invalid.
    nonisolated static func e2eeConfiguration(fromPin raw: String?) -> E2EEConfiguration? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try? E2EEConfiguration(pinString: trimmed)
    }

    /// `normalizeServerURL` plus an explicit `ServerURLPolicy` re-check on the result.
    nonisolated static func validatedServerURL(_ raw: String) -> URL? {
        guard let url = normalizeServerURL(raw) else { return nil }
        guard let scheme = url.scheme?.lowercased(), let host = url.host,
              ServerURLPolicy.isAllowed(scheme: scheme, host: host) else {
            return nil
        }
        return url
    }

    /// Plaintext client for unpaired UI only: the empty token store guarantees no stored
    /// device token is ever attached to a business request before E2EE pairing completes.
    private static func unpairedClient(baseURL: URL) -> APIClient {
        APIClient(baseURL: baseURL, tokenStore: MemoryTokenStore(), e2ee: nil)
    }

    /// Fetches `/api/v1/e2ee/info` over plaintext (the only pre-pair endpoint allowed in
    /// clear) and validates `enabled`, the 32-byte public key and its fingerprint.
    func fetchServerE2EEInfo(serverInput: String) async throws -> E2EEInfo {
        guard let url = AppModel.validatedServerURL(serverInput) else {
            throw PairError.invalidServer
        }
        let client = APIClient(baseURL: url, tokenStore: MemoryTokenStore(), e2ee: nil)
        let info: E2EEInfo
        do {
            info = try await client.e2eeInfo()
        } catch let error as APIError {
            if error.statusCode == 404 || error.statusCode == 503 || error.code == "e2ee_unavailable" {
                throw PairError.e2eeUnavailable
            }
            throw PairError.server(error)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as E2EEError {
            throw PairError.e2ee(error)
        } catch {
            throw PairError.server(APIError(kind: .transport, message: error.localizedDescription))
        }
        guard info.enabled else { throw PairError.e2eeUnavailable }
        guard let keyData = info.publicKeyData else {
            throw PairError.e2ee(E2EEError(
                code: E2EEError.Code.invalidConfiguration,
                message: "server public key is not a 32-byte standard base64 key"
            ))
        }
        guard info.fingerprint == makeFingerprint(publicKey: keyData) else {
            throw PairError.e2ee(E2EEError(
                code: E2EEError.Code.pinMismatch,
                message: "server fingerprint does not match its public key"
            ))
        }
        return info
    }

    /// Pairs with a `piapp://pair#...` code: the code carries the out-of-band pinned
    /// server public key, so the `/pair` RPC is encrypted from the first byte.
    func pair(pairingCode raw: String, deviceName: String?) async throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let payload = PairingCode.parse(trimmed) else {
            throw PairError.invalidPairingCode
        }
        guard let url = AppModel.validatedServerURL(payload.server.absoluteString) else {
            throw PairError.invalidServer
        }
        let requested = (deviceName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = self.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = requested.isEmpty
            ? (existing.isEmpty ? AppModel.defaultDeviceName : existing)
            : requested
        try await completePairing(
            serverURL: url,
            masterToken: payload.token,
            deviceName: finalName,
            pinnedPublicKey: payload.publicKey,
            persistedServerString: url.absoluteString
        )
    }

    /// Manual pairing: accepts only the public key whose fingerprint the user already
    /// confirmed in PairView (`fetchServerE2EEInfo` → fingerprint comparison).
    func pair(
        serverInput: String,
        masterToken: String,
        deviceName: String,
        confirmedPublicKey: Data
    ) async throws {
        guard let url = AppModel.validatedServerURL(serverInput) else {
            throw PairError.invalidServer
        }
        try await completePairing(
            serverURL: url,
            masterToken: masterToken,
            deviceName: deviceName,
            pinnedPublicKey: confirmedPublicKey,
            persistedServerString: serverInput.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Shared pairing core: E2EE-only `/pair` RPC, then persist pin/config/state.
    /// `isPaired` flips true only after every step succeeds; a pin save failure removes
    /// the device token that `APIClient.pair` just stored.
    private func completePairing(
        serverURL url: URL,
        masterToken: String,
        deviceName rawName: String,
        pinnedPublicKey: Data,
        persistedServerString: String
    ) async throws {
        let master = masterToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !master.isEmpty else { throw PairError.emptyToken }
        let trimmedName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? AppModel.defaultDeviceName : trimmedName

        let e2ee: E2EEConfiguration
        do {
            e2ee = try E2EEConfiguration(pinnedPublicKey: pinnedPublicKey)
        } catch let error as E2EEError {
            throw PairError.e2ee(error)
        } catch {
            throw PairError.e2ee(E2EEError(
                code: E2EEError.Code.invalidConfiguration,
                message: error.localizedDescription
            ))
        }

        // Always encrypted: the pairing client pins the out-of-band/confirmed key.
        let client = APIClient(baseURL: url, tokenStore: tokenStore, e2ee: e2ee)
        let response: PairResponse
        do {
            response = try await client.pair(token: master, name: finalName)
        } catch let error as APIError {
            throw PairError.server(error)
        } catch let error as E2EEError {
            throw PairError.e2ee(error)
        } catch let error as TokenStoreError {
            throw PairError.storage(error.localizedDescription)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PairError.server(APIError(kind: .transport, message: error.localizedDescription))
        }
        guard !response.deviceToken.isEmpty else { throw PairError.emptyResponse }

        let pinString = e2ee.pinString
        do {
            try pinStore.savePin(pinString)
        } catch {
            // `client.pair` already stored the device token; undo it so an install never
            // keeps a device token without a pinned key.
            try? tokenStore.deleteToken()
            throw PairError.storage(error.localizedDescription)
        }
        do {
            try configStore.save(ServerConfig(baseURL: url, deviceName: finalName, deviceId: response.deviceId))
        } catch {
            try? pinStore.deletePin()
            try? tokenStore.deleteToken()
            throw PairError.storage(error.localizedDescription)
        }
        UserDefaults.standard.set(persistedServerString, forKey: Self.lastServerKey)
        lastServerString = persistedServerString
        api = client
        serverURL = url
        deviceName = finalName
        deviceId = response.deviceId
        caps = response.caps.isEmpty ? "full" : response.caps
        needsRepairForE2EE = false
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
            serverSupportsPush = me.pushEnabled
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
            case .invalidPairingCode:
                return settings.t("pair.error.invalidPairingCode")
            case .e2eeUnavailable:
                return settings.t("pair.error.e2eeUnavailable")
            case .e2ee(let e2eeError):
                return describeE2EEError(e2eeError)
            case .storage(let message):
                return "\(settings.t("pair.error.storage")): \(message)"
            case .server(let apiError):
                if apiError.code == "e2ee_required" || apiError.statusCode == 426 {
                    return settings.t("pair.error.e2eeRequired")
                }
                if apiError.code == "e2ee_unavailable" || apiError.statusCode == 503 {
                    return settings.t("pair.error.e2eeUnavailable")
                }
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
        if let e2eeError = error as? E2EEError {
            return describeE2EEError(e2eeError)
        }
        if error is CancellationError { return settings.t("error.cancelled") }
        return error.localizedDescription
    }

    private func describeE2EEError(_ error: E2EEError) -> String {
        if error.code == E2EEError.Code.pinMismatch {
            return settings.t("pair.error.e2eeMismatch")
        }
        if error.code == E2EEError.Code.notEnabled {
            return settings.t("pair.error.e2eeUnavailable")
        }
        // handshake_failed / transport / session/invalid-envelope errors: network or
        // handshake failure; never silently degrade to plaintext.
        return settings.t("pair.error.e2eeFailed")
    }

    func logout() {
        let previous = serverURL.absoluteString
        try? tokenStore.deleteToken()
        try? pinStore.deletePin()
        try? configStore.clear()
        UserDefaults.standard.set(previous, forKey: Self.lastServerKey)
        UserDefaults.standard.removeObject(forKey: WorkbenchViewModel.focusDefaultsKey)
        lastServerString = previous
        needsRepairForE2EE = false
        pendingPairingCode = nil
        deviceId = nil
        caps = nil
        serverSupportsPush = false
        api = AppModel.unpairedClient(baseURL: serverURL)
        isPaired = false
        sessionGeneration += 1
        #if os(iOS)
        pushStatus = .unknown
        #endif
    }

    // MARK: - Push notifications (iOS APNs)

    #if os(iOS)
    @Published private(set) var pushStatus: PushStatus = .unknown

    /// Requests authorization (only after pairing and never under `PI_E2E_BASE_URL`) and
    /// registers for remote notifications. Existing authorization is reused without a prompt.
    func syncPushRegistration(requestIfNeeded: Bool = true) {
        guard isPaired, !isReadOnly, serverSupportsPush, !PushNotifications.isUITest else { return }
        if PushNotifications.isOptedOut {
            pushStatus = .disabled
            return
        }
        let previous = pushStatus
        Task { @MainActor in
            let resolved = await PushNotifications.syncAuthorization(
                settings: settings,
                requestIfNeeded: requestIfNeeded
            )
            // Keep a completed/failed registration result until the next APNs callback.
            if resolved == .authorized, previous == .registered || previous == .failed { return }
            pushStatus = resolved
        }
    }

    /// Refreshes the displayed status from the system settings without prompting.
    func refreshPushStatus() async {
        // Same gate as `syncPushRegistration`: a read-only device cannot register
        // (POST /devices/push is a write), and a server without APNs configured cannot
        // deliver push; neither should display an "authorized" state that never registers.
        guard isPaired, !isReadOnly, serverSupportsPush else { return }
        PushNotifications.registerCategories(settings: settings)
        if PushNotifications.isOptedOut {
            pushStatus = .disabled
            return
        }
        let system = await PushNotifications.authorizationStatus()
        switch system {
        case .denied:
            pushStatus = .denied
        case .notDetermined:
            if pushStatus != .registered && pushStatus != .failed { pushStatus = .notDetermined }
        case .authorized, .provisional, .ephemeral:
            if pushStatus != .registered && pushStatus != .failed { pushStatus = .authorized }
        @unknown default:
            break
        }
    }

    /// Settings action: clear the in-app opt-out and re-request authorization/registration.
    func requestPushAuthorization() {
        guard serverSupportsPush else { return }
        PushNotifications.setOptedOut(false)
        if pushStatus == .disabled { pushStatus = .notDetermined }
        Task { @MainActor in
            let system = await PushNotifications.authorizationStatus()
            if system == .denied {
                await PushNotifications.openSystemSettings()
                pushStatus = .denied
                return
            }
            syncPushRegistration(requestIfNeeded: true)
        }
    }

    /// Settings action: unregister on the server (`DELETE /devices/push`) and locally.
    func disablePush() {
        PushNotifications.setOptedOut(true)
        UIApplication.shared.unregisterForRemoteNotifications()
        pushStatus = .disabled
        let api = self.api
        Task {
            do {
                _ = try await api.unregisterPushToken()
            } catch {
                #if DEBUG
                print("Push unregister failed: \(error.localizedDescription)")
                #endif
            }
        }
    }

    /// APNs device token received: upload as lowercase hex; failures never block the UI.
    func reportPushToken(_ token: String) async {
        guard isPaired, canWrite, serverSupportsPush, !token.isEmpty else { return }
        do {
            let device = try await api.registerPushToken(token: token, platform: "ios")
            pushStatus = device.pushEnabled == false ? .failed : .registered
        } catch {
            pushStatus = .failed
            #if DEBUG
            if let apiError = error as? APIError {
                print("Push token registration failed: \(apiError.kind.rawValue) status=\(apiError.statusCode ?? 0)")
            } else {
                print("Push token registration failed: \(error.localizedDescription)")
            }
            #endif
        }
    }

    func markPushRegistrationFailed() {
        pushStatus = .failed
    }

    /// Notification action: approve/deny the pending approval (skipped on read-only caps).
    func handlePushApproval(payload: PushPayload, approve: Bool) async {
        guard isPaired, canWrite, let sessionId = payload.sessionId else { return }
        guard payload.kind == .approval || payload.action?.type == "approval" else { return }
        do {
            _ = try await api.action(sessionId: sessionId, action: approve ? "approve" : "deny")
        } catch {
            #if DEBUG
            print("Push action failed: \(error.localizedDescription)")
            #endif
        }
    }

    /// Opening the notification routes through the existing `pendingSessionId` deep-link path.
    /// A notification without a valid session id (e.g. a background-task notice) only
    /// brings the app to the foreground; there is no session to navigate to.
    func handlePushOpen(payload: PushPayload) {
        guard let sessionId = payload.sessionId else { return }
        pendingSessionId = sessionId
    }

    /// Background/silent push: refresh the cached session then report the fetch result.
    func handleRemoteNotification(
        payload: PushPayload?,
        completion: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        guard isPaired else {
            completion(.noData)
            return
        }
        performBackgroundRefresh { success in
            completion(success ? .newData : .noData)
        }
    }
    #endif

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
