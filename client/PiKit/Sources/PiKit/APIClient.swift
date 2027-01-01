import Foundation

public struct APIError: Error, Sendable, Equatable, LocalizedError, CustomStringConvertible {
    public enum Kind: String, Sendable, Equatable {
        case http
        case transport
        case decoding
        case encoding
        case invalidURL
        case invalidResponse
    }

    public let kind: Kind
    public let statusCode: Int?
    public let message: String
    /// The server's `error` field or error code when present (e.g. `invalid_token`).
    public let code: String?
    public let body: String?

    public init(
        kind: Kind = .http,
        statusCode: Int? = nil,
        message: String,
        code: String? = nil,
        body: String? = nil
    ) {
        self.kind = kind
        self.statusCode = statusCode
        self.message = message
        self.code = code
        self.body = body
    }

    public var errorDescription: String? { message }

    public var description: String {
        if let statusCode {
            return "HTTP \(statusCode): \(message)"
        }
        return "\(kind.rawValue): \(message)"
    }

    public var isUnauthorized: Bool {
        statusCode == 401 || statusCode == 403
    }
}

/// Native API v1 client for the pi-eink `/api/v1` contract.
public final class APIClient: @unchecked Sendable {
    public let baseURL: URL
    public let tokenStore: TokenStore
    public let urlSession: URLSession
    public let retryPolicy: SSERetryPolicy
    /// E2EE 配置；非 nil 时除 `health()` / `e2eeInfo()` 外所有业务请求强制经
    /// `POST /api/v1/e2ee/rpc` 加密信封（绝不回退明文）。
    ///
    /// `init(baseURL:tokenStore:urlSession:retryPolicy:)` 保留明文行为仅供既有测试/旧行为；
    /// App 生产路径必须使用带 `e2ee:` 的初始化器（阶段 2b 接入）。
    public let e2ee: E2EEConfiguration?
    private let e2eeChannel: E2EEChannel?

    /// 明文客户端（不启用 E2EE）：保留旧行为供既有测试/旧行为使用。
    /// App 生产路径必须使用带 `e2ee:` 的初始化器（阶段 2b 接入），不得回退明文。
    public convenience init(
        baseURL: URL,
        tokenStore: TokenStore,
        urlSession: URLSession = .shared,
        retryPolicy: SSERetryPolicy = .default
    ) {
        self.init(
            baseURL: baseURL,
            tokenStore: tokenStore,
            urlSession: urlSession,
            retryPolicy: retryPolicy,
            e2ee: nil
        )
    }

    /// 传非 nil `e2ee` 即强制 E2EE；`nil` 等价于明文旧行为。
    public init(
        baseURL: URL,
        tokenStore: TokenStore,
        urlSession: URLSession = .shared,
        retryPolicy: SSERetryPolicy = .default,
        e2ee: E2EEConfiguration?
    ) {
        self.baseURL = baseURL
        self.tokenStore = tokenStore
        self.urlSession = urlSession
        self.retryPolicy = retryPolicy
        self.e2ee = e2ee
        self.e2eeChannel = e2ee.map {
            E2EEChannel(baseURL: baseURL, configuration: $0, urlSession: urlSession)
        }
    }

    public convenience init(
        config: ServerConfig,
        tokenStore: TokenStore,
        urlSession: URLSession = .shared,
        retryPolicy: SSERetryPolicy = .default
    ) {
        self.init(
            baseURL: config.baseURL,
            tokenStore: tokenStore,
            urlSession: urlSession,
            retryPolicy: retryPolicy
        )
    }

    public convenience init(
        config: ServerConfig,
        tokenStore: TokenStore,
        urlSession: URLSession = .shared,
        retryPolicy: SSERetryPolicy = .default,
        e2ee: E2EEConfiguration?
    ) {
        self.init(
            baseURL: config.baseURL,
            tokenStore: tokenStore,
            urlSession: urlSession,
            retryPolicy: retryPolicy,
            e2ee: e2ee
        )
    }

    // MARK: - Auth / health

    /// 始终明文 `GET /api/v1/health`（即使客户端启用了 E2EE）。
    public func health() async throws -> HealthResponse {
        let request = try makeRequest(method: "GET", path: "health", requiresAuth: false)
        return try await performPlain(request, as: HealthResponse.self)
    }

    /// 始终明文 `GET /api/v1/e2ee/info`：用于配对前获取/核对服务端公钥与指纹。
    public func e2eeInfo() async throws -> E2EEInfo {
        let request = try makeRequest(method: "GET", path: "e2ee/info", requiresAuth: false)
        return try await performPlain(request, as: E2EEInfo.self)
    }

    public func versionInfo() async throws -> VersionInfo {
        let request = try makeRequest(method: "GET", path: "version")
        return try await perform(request, as: VersionInfo.self)
    }

    public func reloadIdleSessions() async throws -> ReloadSessionsResponse {
        let request = try makeRequest(
            method: "POST",
            path: "maintenance/reload-sessions",
            body: Data("{}".utf8),
            contentType: "application/json"
        )
        return try await perform(request, as: ReloadSessionsResponse.self)
    }

    public func pair(token: String, name: String, readonly: Bool = false) async throws -> PairResponse {
        let body = try encodeBody(
            PairRequest(token: token, name: name, readonly: readonly ? true : nil)
        )
        let request = try makeRequest(
            method: "POST",
            path: "pair",
            body: body,
            contentType: "application/json",
            requiresAuth: false
        )
        let response = try await perform(request, as: PairResponse.self)
        if !response.deviceToken.isEmpty {
            try tokenStore.saveToken(response.deviceToken)
        }
        return response
    }

    public func me() async throws -> MeResponse {
        let request = try makeRequest(method: "GET", path: "me")
        return try await perform(request, as: MeResponse.self)
    }

    // MARK: - Devices

    public func devices() async throws -> [DeviceInfo] {
        let request = try makeRequest(method: "GET", path: "devices")
        let response = try await perform(request, as: DevicesResponse.self)
        return response.devices
    }

    public func revokeDevice(id: String) async throws -> ActionResult {
        let request = try makeDeviceRequest(method: "DELETE", id: id)
        return try await performActionResult(request)
    }

    public func setDeviceCaps(id: String, caps: String) async throws -> DeviceInfo {
        let body = try encodeBody(SetDeviceCapsRequest(caps: caps))
        let request = try makeDeviceRequest(
            method: "POST",
            id: id,
            suffix: "caps",
            body: body,
            contentType: "application/json"
        )
        let response = try await perform(request, as: DeviceCapsResponse.self)
        guard let device = response.device else {
            throw APIError(kind: .decoding, message: "Device caps response is missing device")
        }
        return device
    }

    /// Registers this paired device's APNs token (`POST /devices/push`). The server never
    /// echoes the token back.
    public func registerPushToken(token: String, platform: String = "ios") async throws -> DeviceInfo {
        let body = try encodeBody(PushRegisterRequest(token: token, platform: platform))
        let request = try makeRequest(
            method: "POST",
            path: "devices/push",
            body: body,
            contentType: "application/json"
        )
        let response = try await perform(request, as: DeviceCapsResponse.self)
        guard let device = response.device else {
            throw APIError(kind: .decoding, message: "Push registration response is missing device")
        }
        return device
    }

    /// Unregisters this paired device's APNs token (`DELETE /devices/push`; idempotent).
    public func unregisterPushToken() async throws -> DeviceInfo {
        let request = try makeRequest(method: "DELETE", path: "devices/push")
        let response = try await perform(request, as: DeviceCapsResponse.self)
        guard let device = response.device else {
            throw APIError(kind: .decoding, message: "Push registration response is missing device")
        }
        return device
    }

    // MARK: - Projects / sessions

    public func projects() async throws -> [Project] {
        try await projectsPage().projects
    }

    public func projectsPage(query: String? = nil, limit: Int = 40, offset: Int = 0) async throws -> ProjectsResponse {
        var queryItems = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        let trimmed = (query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            queryItems.append(URLQueryItem(name: "q", value: trimmed))
        }
        let request = try makeRequest(method: "GET", path: "projects", query: queryItems)
        return try await perform(request, as: ProjectsResponse.self)
    }

    public func setProjectRoots(_ roots: [String]) async throws -> [String] {
        let body = try encodeBody(ProjectRootsRequest(roots: roots))
        let request = try makeRequest(
            method: "POST",
            path: "projects/roots",
            body: body,
            contentType: "application/json"
        )
        let response = try await perform(request, as: ProjectRootsResponse.self)
        guard response.ok else {
            let message = response.error ?? "failed to update project roots"
            throw APIError(kind: .http, message: message, code: response.error)
        }
        return response.roots
    }

    /// Home workbench: attention items, current focus and recent sessions. Pass a
    /// `focus` session id to pin the focus card (server falls back to auto if stale).
    public func workbench(focus: String? = nil) async throws -> WorkbenchResponse {
        let trimmed = (focus ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let query = trimmed.isEmpty ? [] : [URLQueryItem(name: "focus", value: trimmed)]
        let request = try makeRequest(method: "GET", path: "workbench", query: query)
        return try await perform(request, as: WorkbenchResponse.self)
    }

    public func portfolio() async throws -> PortfolioResponse {
        let request = try makeRequest(method: "GET", path: "portfolio")
        return try await perform(request, as: PortfolioResponse.self)
    }

    /// Save the editable `next`/`blocker` fields of one work-ledger line; the server
    /// stamps `reviewedAt` and recomputes derived state on the next portfolio read.
    public func updatePortfolioLine(lineId: String, next: String,
                                    blocker: String) async throws -> PortfolioLineUpdateResponse {
        struct Body: Encodable { let next: String; let blocker: String }
        let path = "portfolio/lines/" + Self.escapePathComponent(lineId)
        let request = try makeRequest(
            method: "POST",
            path: path,
            body: try encodeBody(Body(next: next, blocker: blocker)),
            contentType: "application/json"
        )
        return try await perform(request, as: PortfolioLineUpdateResponse.self)
    }

    /// Record the operator-supplied value of a `manual` goal. The server stores it,
    /// re-derives `trackStatus`/`freshness` and returns the updated goal view.
    public func updateGoalCurrent(lineId: String, goalId: String, current: Double,
                                  detail: String?) async throws -> PortfolioGoalUpdateResponse {
        struct Body: Encodable { let current: Double; let detail: String? }
        let path = "portfolio/lines/" + Self.escapePathComponent(lineId)
            + "/goals/" + Self.escapePathComponent(goalId) + "/current"
        let request = try makeRequest(
            method: "POST",
            path: path,
            body: try encodeBody(Body(current: current, detail: detail)),
            contentType: "application/json"
        )
        return try await perform(request, as: PortfolioGoalUpdateResponse.self)
    }

    public func supervisorBrief() async throws -> SupervisorBrief {
        let request = try makeRequest(method: "GET", path: "supervisor/brief")
        return try await perform(request, as: SupervisorBrief.self)
    }

    public func markSupervisorRead() async throws -> SupervisorReadResponse {
        let request = try makeRequest(method: "POST", path: "supervisor/read",
                                      body: Data("{}".utf8), contentType: "application/json")
        return try await perform(request, as: SupervisorReadResponse.self)
    }

    public func runSupervisor() async throws -> SupervisorRunResponse {
        let request = try makeRequest(method: "POST", path: "supervisor/run",
                                      body: Data("{}".utf8), contentType: "application/json")
        return try await perform(request, as: SupervisorRunResponse.self)
    }

    // MARK: - agent-autoloop cards

    /// 旧 server（无此端点）返回 404，调用方按 `APIError.statusCode` 判定后隐藏区块。
    public func autoloopOverview() async throws -> AutoloopOverview {
        let request = try makeRequest(method: "GET", path: "autoloop")
        return try await perform(request, as: AutoloopOverview.self)
    }

    /// 恰好传 `choice`（0-based 下标）或 `text` 之一，与 viewer 校验一致。
    public func autoloopAnswer(cardId: Int, choice: Int? = nil, text: String? = nil)
        async throws -> AutoloopActionResponse {
        struct Body: Encodable {
            let choice: Int?
            let text: String?
        }
        let request = try makeRequest(
            method: "POST",
            path: "autoloop/cards/\(cardId)/answer",
            body: try encodeBody(Body(choice: choice, text: text)),
            contentType: "application/json"
        )
        return try await perform(request, as: AutoloopActionResponse.self)
    }

    /// App UI v1 不调用；保留契约完整性（notice 的「已处理」走 answer choice:0）。
    public func autoloopResolve(cardId: Int, reason: String) async throws
        -> AutoloopActionResponse {
        struct Body: Encodable {
            let reason: String
        }
        let request = try makeRequest(
            method: "POST",
            path: "autoloop/cards/\(cardId)/resolve",
            body: try encodeBody(Body(reason: reason)),
            contentType: "application/json"
        )
        return try await perform(request, as: AutoloopActionResponse.self)
    }

    public func sessions(project: String) async throws -> [SessionSummary] {
        let request = try makeRequest(
            method: "GET",
            path: "sessions",
            query: [URLQueryItem(name: "project", value: project)]
        )
        let response = try await perform(request, as: SessionsResponse.self)
        return response.sessions
    }

    /// Lists a directory inside a project working directory (`GET /files`).
    public func files(project: String, path: String = "") async throws -> FileListing {
        var query = [URLQueryItem(name: "project", value: project)]
        if !path.isEmpty { query.append(URLQueryItem(name: "path", value: path)) }
        let request = try makeRequest(method: "GET", path: "files", query: query)
        return try await perform(request, as: FileListing.self)
    }

    /// Reads a project file (`GET /file`): text content, or image/binary metadata.
    public func file(project: String, path: String) async throws -> FileContent {
        let request = try makeRequest(
            method: "GET",
            path: "file",
            query: [
                URLQueryItem(name: "project", value: project),
                URLQueryItem(name: "path", value: path),
            ]
        )
        return try await perform(request, as: FileContent.self)
    }

    /// Raw bytes for an image project file (`GET /file?raw=1`).
    public func fileRaw(project: String, path: String) async throws -> ImageData {
        let request = try makeRequest(
            method: "GET",
            path: "file",
            query: [
                URLQueryItem(name: "project", value: project),
                URLQueryItem(name: "path", value: path),
                URLQueryItem(name: "raw", value: "1"),
            ],
            accept: "image/*, */*"
        )
        let (data, response) = try await execute(request)
        guard let http = response as? HTTPURLResponse else {
            throw APIError(kind: .invalidResponse, message: "Response is not HTTP")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.error(status: http.statusCode, data: data)
        }
        let mime = Self.normalizedMimeType(http.value(forHTTPHeaderField: "Content-Type"))
            ?? "application/octet-stream"
        return ImageData(data: data, mimeType: mime)
    }

    public func snapshot(sessionId: String, limit: Int = 50) async throws -> SessionSnapshot {
        let request = try makeSessionRequest(
            method: "GET",
            sessionId: sessionId,
            suffix: ["snapshot"],
            query: [URLQueryItem(name: "limit", value: String(limit))]
        )
        return try await perform(request, as: SessionSnapshot.self)
    }

    public func messages(
        sessionId: String,
        before: String? = nil,
        anchor: String? = nil,
        after: String? = nil,
        limit: Int = 50
    ) async throws -> MessagePage {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let before, !before.isEmpty {
            query.append(URLQueryItem(name: "before", value: before))
        }
        if let anchor, !anchor.isEmpty {
            query.append(URLQueryItem(name: "anchor", value: anchor))
        }
        if let after, !after.isEmpty {
            query.append(URLQueryItem(name: "after", value: after))
        }
        let request = try makeSessionRequest(
            method: "GET",
            sessionId: sessionId,
            suffix: ["messages"],
            query: query
        )
        return try await perform(request, as: MessagePage.self)
    }

    /// Live detail for one async subagent run (summary + clipped child transcript).
    public func subagentDetail(sessionId: String, runId: String, limit: Int = 60) async throws -> SubagentDetail {
        let request = try makeSessionRequest(
            method: "GET",
            sessionId: sessionId,
            suffix: ["subagents", runId],
            query: [URLQueryItem(name: "limit", value: String(limit))]
        )
        return try await perform(request, as: SubagentDetail.self)
    }

    /// Lightweight index of every human input in the session (no message bodies/images).
    public func inputs(sessionId: String) async throws -> SessionInputsResponse {
        let request = try makeSessionRequest(
            method: "GET",
            sessionId: sessionId,
            suffix: ["inputs"]
        )
        return try await perform(request, as: SessionInputsResponse.self)
    }

    public func sendMessage(
        sessionId: String,
        text: String,
        imageBase64: String? = nil,
        mime: String? = nil,
        images: [OutgoingImage] = [],
        deliverAs: String? = nil
    ) async throws -> ActionResult {
        let outgoing: [OutgoingImage]
        if !images.isEmpty {
            outgoing = images
        } else if let imageBase64, !imageBase64.isEmpty {
            outgoing = [OutgoingImage(data: imageBase64, mime: (mime ?? "image/jpeg"))]
        } else {
            outgoing = []
        }
        let body = try encodeBody(SendMessageRequest(text: text, images: outgoing, deliverAs: deliverAs))
        let request = try makeSessionRequest(
            method: "POST",
            sessionId: sessionId,
            suffix: ["messages"],
            body: body,
            contentType: "application/json"
        )
        return try await performActionResult(request)
    }

    /// Set the session's custom title (pi `session_info` name); pass "" to clear it and
    /// fall back to the default title. Requires the session to be live (bridge running).
    public func setSessionTitle(sessionId: String, title: String) async throws -> SessionTitleResult {
        struct Body: Encodable { let title: String }
        let body = try encodeBody(Body(title: title))
        let request = try makeSessionRequest(
            method: "POST",
            sessionId: sessionId,
            suffix: ["title"],
            body: body,
            contentType: "application/json"
        )
        return try await perform(request, as: SessionTitleResult.self)
    }

    public func reloadSession(sessionId: String) async throws -> ActionResult {
        try await action(sessionId: sessionId, action: "reload", payload: nil)
    }

    public func action(sessionId: String, action: String, payload: ActionPayload? = nil) async throws -> ActionResult {
        var body: Data?
        if let payload {
            body = try encodeBody(payload)
        }
        let request = try makeSessionRequest(
            method: "POST",
            sessionId: sessionId,
            suffix: ["actions", action],
            body: body,
            contentType: body == nil ? nil : "application/json"
        )
        return try await performActionResult(request)
    }

    /// Fork a session at a transcript entry (`actions/fork`). `entryId` is a message id
    /// from the snapshot; `position` "at" keeps history through that entry, "before"
    /// forks before a user message. The original session file is kept; the response
    /// carries the new session id in `sessionId`.
    public func fork(sessionId: String, entryId: String, position: String = "at") async throws -> ActionResult {
        struct ForkBody: Encodable {
            let entryId: String
            let position: String
        }
        let body = try encodeBody(ForkBody(entryId: entryId, position: position))
        let request = try makeSessionRequest(
            method: "POST",
            sessionId: sessionId,
            suffix: ["actions", "fork"],
            body: body,
            contentType: "application/json"
        )
        return try await performActionResult(request)
    }

    public func queue(sessionId: String) async throws -> Queue {
        let request = try makeSessionRequest(method: "GET", sessionId: sessionId, suffix: ["queue"])
        return try await perform(request, as: Queue.self)
    }

    public func bgLog(sessionId: String, id: String, max: Int = 8000) async throws -> BgLog {
        let request = try makeSessionRequest(
            method: "GET",
            sessionId: sessionId,
            suffix: ["bglog"],
            query: [
                URLQueryItem(name: "id", value: id),
                URLQueryItem(name: "max", value: String(max)),
            ]
        )
        return try await perform(request, as: BgLog.self)
    }

    public func suggest(sessionId: String, q: String) async throws -> [Suggestion] {
        try await suggestPage(sessionId: sessionId, q: q).items
    }

    public func suggestPage(
        sessionId: String,
        q: String,
        offset: Int? = nil,
        limit: Int? = nil
    ) async throws -> SuggestionPage {
        var query = [URLQueryItem(name: "q", value: q)]
        if let offset { query.append(URLQueryItem(name: "offset", value: String(max(0, offset)))) }
        if let limit { query.append(URLQueryItem(name: "limit", value: String(min(50, max(1, limit))))) }
        let request = try makeSessionRequest(
            method: "GET",
            sessionId: sessionId,
            suffix: ["suggest"],
            query: query
        )
        let response = try await perform(request, as: SuggestionsResponse.self)
        return SuggestionPage(
            items: response.items,
            total: response.total,
            offset: response.offset ?? offset ?? 0,
            limit: response.limit ?? limit ?? response.items.count,
            hasMore: response.hasMore ?? false
        )
    }

    public func history(sessionId: String) async throws -> History {
        let request = try makeSessionRequest(method: "GET", sessionId: sessionId, suffix: ["history"])
        return try await perform(request, as: History.self)
    }

    public func imageData(sessionId: String, entryId: String, blockIndex: Int) async throws -> ImageData {
        let request = try makeSessionRequest(
            method: "GET",
            sessionId: sessionId,
            suffix: ["images", entryId, String(blockIndex)],
            accept: "image/*, */*"
        )
        let (data, response) = try await execute(request)
        guard let http = response as? HTTPURLResponse else {
            throw APIError(kind: .invalidResponse, message: "Response is not HTTP")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.error(status: http.statusCode, data: data)
        }
        let mime = Self.normalizedMimeType(http.value(forHTTPHeaderField: "Content-Type"))
            ?? "application/octet-stream"
        return ImageData(data: data, mimeType: mime)
    }

    public func enterProject(path: String, forceNew: Bool = false) async throws -> ActionResult {
        let body = try encodeBody(EnterProjectRequest(path: path, forceNew: forceNew ? true : nil))
        let request = try makeRequest(
            method: "POST",
            path: "projects/enter",
            body: body,
            contentType: "application/json"
        )
        return try await performActionResult(request)
    }

    public func resumeSession(sessionId: String) async throws -> ActionResult {
        let request = try makeSessionRequest(method: "POST", sessionId: sessionId, suffix: ["resume"])
        return try await performActionResult(request)
    }

    // MARK: - SSE

    public func events(sessionId: String, lastEventId: String? = nil, limit: Int = 100) -> AsyncThrowingStream<SessionEvent, Error> {
        let apiBase = Self.normalizeBaseURL(baseURL)
        let urlSession = self.urlSession
        let tokenStore = self.tokenStore
        let retryPolicy = self.retryPolicy
        let e2eeChannel = self.e2eeChannel
        return AsyncThrowingStream<SessionEvent, Error> { continuation in
            let task = Task {
                await Self.runEventStream(
                    apiBase: apiBase,
                    urlSession: urlSession,
                    tokenStore: tokenStore,
                    retryPolicy: retryPolicy,
                    e2eeChannel: e2eeChannel,
                    sessionId: sessionId,
                    initialLastEventId: lastEventId,
                    limit: limit,
                    continuation: continuation
                )
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    // MARK: - Request plumbing

    private func makeRequest(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        contentType: String? = nil,
        requiresAuth: Bool = true,
        accept: String = "application/json"
    ) throws -> URLRequest {
        let url = try makeURL(path: path, query: query)
        return try buildRequest(
            method: method,
            url: url,
            body: body,
            contentType: contentType,
            requiresAuth: requiresAuth,
            accept: accept
        )
    }

    /// Builds `/devices/{escaped id}[/{suffix}]` so arbitrary device ids cannot add path segments.
    private func makeDeviceRequest(
        method: String,
        id: String,
        suffix: String? = nil,
        body: Data? = nil,
        contentType: String? = nil
    ) throws -> URLRequest {
        var components = ["devices", id]
        if let suffix { components.append(suffix) }
        let base = Self.normalizeBaseURL(baseURL).absoluteString
        let encoded = components.map(Self.escapePathComponent).joined(separator: "/")
        let raw = base + "/" + encoded
        guard let url = URL(string: raw) else {
            throw APIError(kind: .invalidURL, message: "Invalid URL: \(raw)")
        }
        return try buildRequest(
            method: method,
            url: url,
            body: body,
            contentType: contentType,
            requiresAuth: true,
            accept: "application/json"
        )
    }

    /// Builds `/sessions/{escaped id}/...` so arbitrary session ids cannot inject
    /// extra path segments or query characters.
    private func makeSessionRequest(
        method: String,
        sessionId: String,
        suffix: [String] = [],
        query: [URLQueryItem] = [],
        body: Data? = nil,
        contentType: String? = nil,
        accept: String = "application/json"
    ) throws -> URLRequest {
        let base = Self.normalizeBaseURL(baseURL).absoluteString
        let parts = ["sessions", sessionId] + suffix
        let encoded = parts.map(Self.escapePathComponent).joined(separator: "/")
        guard var components = URLComponents(string: base + "/" + encoded) else {
            throw APIError(kind: .invalidURL, message: "Invalid URL for session")
        }
        if !query.isEmpty {
            components.queryItems = query
        }
        guard let url = components.url else {
            throw APIError(kind: .invalidURL, message: "Invalid URL for session")
        }
        return try buildRequest(
            method: method,
            url: url,
            body: body,
            contentType: contentType,
            requiresAuth: true,
            accept: accept
        )
    }

    private func buildRequest(
        method: String,
        url: URL,
        body: Data?,
        contentType: String?,
        requiresAuth: Bool,
        accept: String
    ) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            if let contentType {
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
        }
        if requiresAuth, let token = try tokenStore.loadToken(), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private static func escapePathComponent(_ component: String) -> String {
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        return component.addingPercentEncoding(withAllowedCharacters: allowed) ?? component
    }

    private func makeURL(path: String, query: [URLQueryItem]) throws -> URL {
        var url = Self.normalizeBaseURL(baseURL)
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            url.appendPathComponent(String(component))
        }
        if !query.isEmpty {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw APIError(kind: .invalidURL, message: "Invalid URL: \(url.absoluteString)")
            }
            components.queryItems = query
            guard let built = components.url else {
                throw APIError(kind: .invalidURL, message: "Invalid URL: \(url.absoluteString)")
            }
            url = built
        }
        return url
    }

    /// 内部共享：`E2EEChannel` 也需把 base URL 归一到 `/api/v1`。
    static func normalizeBaseURL(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        if !path.hasSuffix("/api/v1") {
            path += "/api/v1"
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.url ?? url
    }

    // MARK: - E2EE transport

    /// 内部信封请求的明文字段（来自原始 URLRequest；不包含外层 E2EE 头）。
    private struct E2EEInnerRequest: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private static let e2eeHeaderWhitelist = [
        "Authorization",
        "Accept-Language",
        "X-Eink-Lang",
        "Last-Event-ID",
        "Content-Type",
        "Accept",
    ]

    /// 将业务 URLRequest 拆为信封字段：path+query、白名单 headers、原始 body。
    private static func e2eeRequestParts(from request: URLRequest, baseURL: URL) throws -> E2EEInnerRequest {
        guard let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else {
            throw APIError(kind: .invalidURL, message: "Invalid request URL")
        }
        var path = components.percentEncodedPath
        if path.isEmpty { path = "/" }
        if let query = components.percentEncodedQuery, !query.isEmpty {
            path += "?" + query
        }
        guard path.hasPrefix("/api/v1/") else {
            throw E2EEError(
                code: E2EEError.Code.invalidEnvelope,
                message: "Request path is outside /api/v1/"
            )
        }
        var headers: [String: String] = [:]
        for name in e2eeHeaderWhitelist {
            if let value = request.value(forHTTPHeaderField: name), !value.isEmpty {
                guard !value.contains("\r"), !value.contains("\n") else {
                    throw E2EEError(
                        code: E2EEError.Code.invalidEnvelope,
                        message: "Invalid header value"
                    )
                }
                headers[name] = value
            }
        }
        return E2EEInnerRequest(
            method: (request.httpMethod ?? "GET").uppercased(),
            path: path,
            headers: headers,
            body: request.httpBody ?? Data()
        )
    }

    /// 加密 RPC 执行：外层仅能看到 `/api/v1/e2ee/rpc` 与密文；内层状态码/响应体在密文帧内。
    /// 仅当外层 401 且 `error == e2ee_session_expired` 时清除会话、重新握手并重试一次。
    private func executeE2EE(
        _ request: URLRequest,
        channel: E2EEChannel
    ) async throws -> (Data, URLResponse) {
        let parts = try Self.e2eeRequestParts(from: request, baseURL: baseURL)
        var retried = false
        while true {
            let context = try await channel.makeRPCRequest(
                method: parts.method,
                path: parts.path,
                headers: parts.headers,
                body: parts.body
            )
            let result: (Data, URLResponse)
            do {
                result = try await urlSession.data(for: context.request)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as E2EEError {
                throw error
            } catch {
                throw APIError(kind: .transport, message: error.localizedDescription)
            }
            let data = result.0
            guard let http = result.1 as? HTTPURLResponse else {
                throw APIError(kind: .invalidResponse, message: "Response is not HTTP")
            }
            if http.statusCode == 401 {
                if E2EEChannel.errorCode(in: data) == "e2ee_session_expired" {
                    await channel.invalidateSession(sid: context.sid)
                    if !retried {
                        retried = true
                        continue
                    }
                    throw E2EEError(
                        code: E2EEError.Code.sessionExpired,
                        message: "e2ee_session_expired",
                        statusCode: 401,
                        serverCode: "e2ee_session_expired"
                    )
                }
                throw Self.error(status: 401, data: data)
            }
            guard (200..<300).contains(http.statusCode) else {
                // 其它外层错误（e2ee_bad_envelope/e2ee_replay/e2ee_required/e2ee_unavailable 等）
                // 保留 HTTP status 与服务端错误码，不自动重试。
                throw Self.error(status: http.statusCode, data: data)
            }
            let decoded = try await channel.decodeResponse(
                sid: context.sid,
                key: context.receiveKey,
                data: data
            )
            let innerURL = request.url ?? context.request.url ?? baseURL
            guard let inner = HTTPURLResponse(
                url: innerURL,
                statusCode: decoded.status,
                httpVersion: "HTTP/1.1",
                headerFields: decoded.headers
            ) else {
                throw APIError(kind: .invalidResponse, message: "Invalid encrypted response")
            }
            return (decoded.body, inner)
        }
    }

    private func encodeBody<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try JSONEncoder().encode(value)
        } catch {
            throw APIError(kind: .encoding, message: "Failed to encode \(T.self): \(error)")
        }
    }

    /// 业务执行入口：E2EE 模式下所有请求经加密 RPC 通道，绝不回退明文。
    private func execute(_ request: URLRequest) async throws -> (Data, URLResponse) {
        if let e2eeChannel {
            return try await executeE2EE(request, channel: e2eeChannel)
        }
        return try await executePlain(request)
    }

    /// 明文传输（旧行为；`health()` / `e2eeInfo()` 也走这里）。
    private func executePlain(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await urlSession.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError(kind: .transport, message: error.localizedDescription)
        }
    }

    private func perform<T: Decodable>(_ request: URLRequest, as type: T.Type) async throws -> T {
        let (data, response) = try await execute(request)
        return try decodeHTTPResponse(type, data: data, response: response)
    }

    private func performPlain<T: Decodable>(_ request: URLRequest, as type: T.Type) async throws -> T {
        let (data, response) = try await executePlain(request)
        return try decodeHTTPResponse(type, data: data, response: response)
    }

    private func decodeHTTPResponse<T: Decodable>(
        _ type: T.Type,
        data: Data,
        response: URLResponse
    ) throws -> T {
        guard let http = response as? HTTPURLResponse else {
            throw APIError(kind: .invalidResponse, message: "Response is not HTTP")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.error(status: http.statusCode, data: data)
        }
        return try decode(type, from: data, status: http.statusCode)
    }

    private func performActionResult(_ request: URLRequest) async throws -> ActionResult {
        let (data, response) = try await execute(request)
        guard let http = response as? HTTPURLResponse else {
            throw APIError(kind: .invalidResponse, message: "Response is not HTTP")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.error(status: http.statusCode, data: data)
        }
        if data.isEmpty {
            return ActionResult(ok: true, msg: "")
        }
        return try decode(ActionResult.self, from: data, status: http.statusCode)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data, status: Int) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw APIError(
                kind: .decoding,
                statusCode: status,
                message: "Failed to decode \(T.self): \(error)"
            )
        }
    }

    private static func normalizedMimeType(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let first = raw.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let trimmed = first.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func error(status: Int, data: Data?) -> APIError {
        var message: String?
        var code: String?
        if let data, !data.isEmpty {
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let raw = object["msg"] as? String, !raw.isEmpty {
                    message = raw
                }
                if let raw = object["error"] as? String, !raw.isEmpty {
                    code = raw
                    if message == nil { message = raw }
                }
                if message == nil, let raw = object["message"] as? String, !raw.isEmpty {
                    message = raw
                }
                if code == nil, let raw = object["code"] as? String, !raw.isEmpty {
                    code = raw
                }
            }
            if message == nil {
                let raw = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let raw, !raw.isEmpty {
                    message = String(raw.prefix(300))
                }
            }
        }
        let finalMessage = message ?? HTTPURLResponse.localizedString(forStatusCode: status)
        let bodyText = data.flatMap { String(data: $0, encoding: .utf8) }.map { String($0.prefix(512)) }
        return APIError(kind: .http, statusCode: status, message: finalMessage, code: code, body: bodyText)
    }

    // MARK: - SSE stream runner

    private static func runEventStream(
        apiBase: URL,
        urlSession: URLSession,
        tokenStore: TokenStore,
        retryPolicy: SSERetryPolicy,
        e2eeChannel: E2EEChannel?,
        sessionId: String,
        initialLastEventId: String?,
        limit: Int,
        continuation: AsyncThrowingStream<SessionEvent, Error>.Continuation
    ) async {
        var lastId = initialLastEventId
        var attempt = 0
        while !Task.isCancelled {
            var receivedAny = false
            do {
                let token = try tokenStore.loadToken()
                let request = try makeEventRequest(
                    apiBase: apiBase,
                    token: token,
                    sessionId: sessionId,
                    lastEventId: lastId,
                    limit: limit
                )
                if let e2eeChannel {
                    try await streamEncryptedEvents(
                        eventRequest: request,
                        apiBase: apiBase,
                        urlSession: urlSession,
                        channel: e2eeChannel,
                        lastId: &lastId,
                        receivedAny: &receivedAny,
                        continuation: continuation
                    )
                } else {
                    let (bytes, response) = try await urlSession.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw APIError(kind: .invalidResponse, message: "Response is not HTTP")
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        let data = try await collectErrorBody(from: bytes)
                        throw Self.error(status: http.statusCode, data: data)
                    }
                    try await consumePlainEventBytes(
                        bytes: bytes,
                        lastId: &lastId,
                        receivedAny: &receivedAny,
                        continuation: continuation
                    )
                }
                if Task.isCancelled { break }
            } catch is CancellationError {
                break
            } catch let error as TokenStoreError {
                continuation.finish(throwing: error)
                return
            } catch let error as E2EEError {
                if Task.isCancelled { break }
                if error.code == E2EEError.Code.transport {
                    // 传输失败按既有 SSE 退避语义重连
                } else {
                    continuation.finish(throwing: error)
                    return
                }
            } catch let error as APIError {
                if Task.isCancelled { break }
                switch error.kind {
                case .decoding, .encoding, .invalidURL, .invalidResponse:
                    continuation.finish(throwing: error)
                    return
                case .http:
                    if let status = error.statusCode,
                       (400..<500).contains(status),
                       status != 408,
                       status != 429 {
                        continuation.finish(throwing: error)
                        return
                    }
                case .transport:
                    break
                }
            } catch {
                if Task.isCancelled { break }
            }

            if Task.isCancelled { break }
            if receivedAny {
                attempt = 0
            }
            let delay = retryPolicy.delay(forAttempt: attempt)
            attempt += 1
            if delay > 0 {
                do {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                } catch {
                    break
                }
            }
        }
        continuation.finish()
    }

    private static func consumePlainEventBytes(
        bytes: URLSession.AsyncBytes,
        lastId: inout String?,
        receivedAny: inout Bool,
        continuation: AsyncThrowingStream<SessionEvent, Error>.Continuation
    ) async throws {
        var processor = SSEStreamProcessor(lastEventId: lastId)
        // URLSession.AsyncBytes.lines drops empty lines, but SSE dispatches on the
        // blank line, so frame lines from raw bytes instead.
        for try await byte in bytes {
            if Task.isCancelled { break }
            let event = try processor.consume(byte: byte)
            lastId = processor.lastEventId
            if let event {
                receivedAny = true
                continuation.yield(event)
            }
        }
    }

    /// E2EE 模式 SSE：外层 POST 加密信封，解密帧流得到原始 SSE 字节喂给 SSEParser。
    /// `e2ee_session_expired` 重新握手后重连一次。
    private static func streamEncryptedEvents(
        eventRequest: URLRequest,
        apiBase: URL,
        urlSession: URLSession,
        channel: E2EEChannel,
        lastId: inout String?,
        receivedAny: inout Bool,
        continuation: AsyncThrowingStream<SessionEvent, Error>.Continuation
    ) async throws {
        let parts = try e2eeRequestParts(from: eventRequest, baseURL: apiBase)
        var retried = false
        while true {
            let context = try await channel.makeRPCRequest(
                method: parts.method,
                path: parts.path,
                headers: parts.headers,
                body: parts.body,
                timeout: 120
            )
            let result: (URLSession.AsyncBytes, URLResponse)
            do {
                result = try await urlSession.bytes(for: context.request)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as E2EEError {
                throw error
            } catch {
                throw APIError(kind: .transport, message: error.localizedDescription)
            }
            let bytes = result.0
            guard let http = result.1 as? HTTPURLResponse else {
                throw APIError(kind: .invalidResponse, message: "Response is not HTTP")
            }
            if http.statusCode == 401 {
                let data = try await collectErrorBody(from: bytes)
                if E2EEChannel.errorCode(in: data) == "e2ee_session_expired" {
                    await channel.invalidateSession(sid: context.sid)
                    if !retried {
                        retried = true
                        continue
                    }
                    throw E2EEError(
                        code: E2EEError.Code.sessionExpired,
                        message: "e2ee_session_expired",
                        statusCode: 401,
                        serverCode: "e2ee_session_expired"
                    )
                }
                throw Self.error(status: 401, data: data)
            }
            guard (200..<300).contains(http.statusCode) else {
                let data = try await collectErrorBody(from: bytes)
                throw Self.error(status: http.statusCode, data: data)
            }
            try await consumeEncryptedEventBytes(
                bytes: bytes,
                context: context,
                channel: channel,
                lastId: &lastId,
                receivedAny: &receivedAny,
                continuation: continuation
            )
            return
        }
    }

    private static func consumeEncryptedEventBytes(
        bytes: URLSession.AsyncBytes,
        context: E2EEChannel.RPCRequestContext,
        channel: E2EEChannel,
        lastId: inout String?,
        receivedAny: inout Bool,
        continuation: AsyncThrowingStream<SessionEvent, Error>.Continuation
    ) async throws {
        var decoder = channel.makeFrameDecoder(sid: context.sid, key: context.receiveKey)
        var processor = SSEStreamProcessor(lastEventId: lastId)
        var headStatus: Int?
        var errorBody = Data()
        for try await byte in bytes {
            if Task.isCancelled { break }
            guard let frame = try decoder.consume(byte: byte) else { continue }
            switch frame.kind {
            case .head:
                headStatus = frame.status ?? 200
            case .data:
                if let status = headStatus, (200..<300).contains(status) {
                    for plainByte in frame.data {
                        let event = try processor.consume(byte: plainByte)
                        lastId = processor.lastEventId
                        if let event {
                            receivedAny = true
                            continuation.yield(event)
                        }
                    }
                } else if errorBody.count < 65_536 {
                    let remaining = 65_536 - errorBody.count
                    errorBody.append(contentsOf: frame.data.prefix(remaining))
                }
            case .end:
                break
            }
            if decoder.isEnded { break }
        }
        if Task.isCancelled { return }
        try decoder.finish(requireEnd: false)
        if let status = headStatus, !(200..<300).contains(status) {
            throw Self.error(status: status, data: errorBody)
        }
    }

    private static func makeEventRequest(
        apiBase: URL,
        token: String?,
        sessionId: String,
        lastEventId: String?,
        limit: Int
    ) throws -> URLRequest {
        var url = apiBase
        for component in ["sessions", Self.escapePathComponent(sessionId), "events"] {
            url.appendPathComponent(component)
        }
        if var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = [URLQueryItem(name: "limit", value: String(max(1, min(200, limit))))]
            if let withQuery = components.url { url = withQuery }
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 120
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let lastEventId, !lastEventId.isEmpty {
            request.setValue(lastEventId, forHTTPHeaderField: "Last-Event-ID")
        }
        return request
    }

    private static func collectErrorBody(from bytes: URLSession.AsyncBytes) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count >= 65_536 {
                break
            }
        }
        return data
    }

    fileprivate static func decodeEvent(_ raw: SSERawEvent) throws -> SessionEvent? {
        let name = raw.event.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let kind: SessionEvent.Kind
        switch name {
        case "snapshot":
            kind = .snapshot
        case "update":
            kind = .update
        default:
            return nil
        }
        let trimmedData = raw.data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedData.isEmpty else { return nil }
        do {
            let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: Data(raw.data.utf8))
            return SessionEvent(kind: kind, event: raw.event, id: raw.id, data: raw.data, snapshot: snapshot)
        } catch {
            throw APIError(kind: .decoding, message: "Failed to decode SSE \(raw.event): \(error)")
        }
    }
}

/// SSE 原始字节 → 行 framing → `SSEParser`：明文与 E2EE 解密后的字节流共用。
private struct SSEStreamProcessor {
    private var parser: SSEParser
    private var lineBytes: [UInt8] = []
    private var pendingCR = false
    private(set) var lastEventId: String?

    init(lastEventId: String?) {
        self.lastEventId = lastEventId
        self.parser = SSEParser(lastEventId: lastEventId)
    }

    mutating func consume(byte: UInt8) throws -> SessionEvent? {
        if pendingCR {
            pendingCR = false
            if byte == 0x0A { return nil }
        }
        switch byte {
        case 0x0D: // \r
            let event = try flushLine()
            pendingCR = true
            return event
        case 0x0A: // \n
            return try flushLine()
        default:
            lineBytes.append(byte)
            return nil
        }
    }

    private mutating func flushLine() throws -> SessionEvent? {
        let line = String(decoding: lineBytes, as: UTF8.self)
        lineBytes.removeAll(keepingCapacity: true)
        guard let raw = parser.consume(line: line) else { return nil }
        if let parserId = parser.lastEventId, !parserId.isEmpty {
            lastEventId = parserId
        }
        guard let event = try APIClient.decodeEvent(raw) else { return nil }
        if let id = event.id, !id.isEmpty {
            lastEventId = id
        }
        return event
    }
}

// MARK: - Private request/response envelopes

private struct PairRequest: Encodable {
    let token: String
    let name: String
    let readonly: Bool?

    private enum CodingKeys: String, CodingKey {
        case token, name, readonly
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(token, forKey: .token)
        try container.encode(name, forKey: .name)
        // Omit the key entirely for full-capability pairs so the body stays unchanged.
        try container.encodeIfPresent(readonly, forKey: .readonly)
    }
}

private struct SetDeviceCapsRequest: Encodable {
    let caps: String
}

private struct PushRegisterRequest: Encodable {
    let token: String
    let platform: String
}

private struct SendMessageRequest: Encodable {
    let text: String
    let images: [OutgoingImage]
    let deliverAs: String?

    private enum CodingKeys: String, CodingKey {
        case text, image, mime, images, deliverAs
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        if images.count == 1, let first = images.first {
            // Single-image payloads keep the legacy image/mime fields so older
            // viewers and bridges continue to work unchanged.
            try container.encode(first.data, forKey: .image)
            try container.encode(first.mime, forKey: .mime)
        } else if images.count > 1 {
            try container.encode(images, forKey: .images)
            // Keep the first image in the legacy fields for old viewers (graceful
            // partial degradation); new viewers prefer the full images array.
            if let first = images.first {
                try container.encode(first.data, forKey: .image)
                try container.encode(first.mime, forKey: .mime)
            }
        }
        // Only send the field when the caller picked an explicit delivery mode so
        // existing servers see the exact legacy payload.
        let deliver = (deliverAs ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !deliver.isEmpty {
            try container.encode(deliver, forKey: .deliverAs)
        }
    }
}

private struct EnterProjectRequest: Encodable {
    let path: String
    let forceNew: Bool?
}

private struct ProjectRootsRequest: Encodable {
    let roots: [String]
}

private struct ProjectRootsResponse: Decodable {
    let ok: Bool
    let roots: [String]
    let error: String?

    private enum CodingKeys: String, CodingKey {
        case ok, roots, error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = container.bool(.ok, default: true)
        self.roots = container.stringArray(.roots)
        self.error = container.optionalString(.error)
    }
}

private struct SessionsResponse: Decodable {
    let sessions: [SessionSummary]

    private enum CodingKeys: String, CodingKey {
        case sessions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sessions = container.lossyArray(SessionSummary.self, forKey: .sessions)
    }
}

private struct SuggestionsResponse: Decodable {
    let items: [Suggestion]
    let total: Int?
    let offset: Int?
    let limit: Int?
    let hasMore: Bool?

    private enum CodingKeys: String, CodingKey {
        case items, total, offset, limit, hasMore
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.items = container.lossyArray(Suggestion.self, forKey: .items)
        self.total = container.optionalInt(.total)
        self.offset = container.optionalInt(.offset)
        self.limit = container.optionalInt(.limit)
        self.hasMore = container.optionalBool(.hasMore)
    }
}
