import XCTest
@testable import PiKit

private func isValidRid(_ rid: String) -> Bool {
    E2EEChannel.isLowerHex(rid, length: 32)
}

/// 测试服务端：固定 X25519 静态密钥，按 docs/E2EE.md §4 实现 Noise NK 握手、
/// 加密信封解密与响应密文帧流（用 @testable 的 NoiseNK responder 侧实现）。
private final class E2EEMockServer: @unchecked Sendable {
    struct SessionKeys: Sendable {
        let c1: Data
        let c2: Data
    }

    struct RecordedEnvelope: Sendable {
        let sid: String
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
        let rid: String
        let ts: Int
    }

    struct InnerResponse {
        var status: Int = 200
        var headers: [String: String] = ["Content-Type": "application/json"]
        var body: Data = Data()
    }

    struct Snapshot {
        let handshakeCount: Int
        let rpcCount: Int
        let envelopes: [RecordedEnvelope]
        let handshakePayloads: [[String: Any]]
        let rpcRids: [String]
        let rpcRequestSids: [String]
    }

    static let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        + Data((0..<256).map { UInt8($0) })

    let privateKey: Data
    let publicKey: Data
    let prologue: Data

    private let lock = NSLock()
    private var sessions: [String: SessionKeys] = [:]
    private var handshakeCount = 0
    private var rpcCount = 0
    private var envelopes: [RecordedEnvelope] = []
    private var handshakePayloads: [[String: Any]] = []
    private var rpcRids: [String] = []
    private var rpcRequestSids: [String] = []

    // Configurable behavior (set before issuing requests)
    var infoEnabled = true
    var disabled = false
    var handshake404 = false
    var corruptHandshakeResponse = false
    var handshakeDelay: TimeInterval = 0
    var expireSessionsRemaining = 0
    var rpcOuterError: (status: Int, code: String)?
    var dataChunkSize = 256 * 1024
    var streamChunkSize: Int?
    var responseBodyMutator: ((Data) -> Data)?
    var customRawFrames: ((String, SessionKeys) throws -> Data)?
    var router: ((RecordedEnvelope) throws -> InnerResponse)?

    init() {
        let raw = Data((1...32).map { UInt8($0) })
        self.privateKey = raw
        self.publicKey = try! NoiseNK.derivePublicKey(fromPrivate: raw)
        self.prologue = Data("pi-eink-e2ee/v1".utf8)
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(
            handshakeCount: handshakeCount,
            rpcCount: rpcCount,
            envelopes: envelopes,
            handshakePayloads: handshakePayloads,
            rpcRids: rpcRids,
            rpcRequestSids: rpcRequestSids
        )
    }

    // MARK: - Dispatch

    func handle(request: URLRequest, body: Data) throws -> MockURLProtocol.Response {
        let method = (request.httpMethod ?? "GET").uppercased()
        let path = request.url?.path ?? ""
        if method == "GET" && path == "/api/v1/e2ee/info" {
            return try response(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: infoJSON()
            )
        }
        if method == "GET" && path == "/api/v1/health" {
            return try response(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(Fixtures.healthJSON.utf8)
            )
        }
        if method == "POST" && path == "/api/v1/e2ee/handshake" {
            return try handleHandshake(request: request, body: body)
        }
        if method == "POST" && path == "/api/v1/e2ee/rpc" {
            return try handleRPC(request: request, body: body)
        }
        return try response(
            status: 404,
            headers: ["Content-Type": "application/json"],
            body: Data(#"{"error":"not_found"}"#.utf8)
        )
    }

    // MARK: - Warnings

    private func handleHandshake(request: URLRequest, body: Data) throws -> MockURLProtocol.Response {
        lock.lock()
        handshakeCount += 1
        let count = handshakeCount
        lock.unlock()
        if handshakeDelay > 0 {
            Thread.sleep(forTimeInterval: handshakeDelay)
        }
        if disabled {
            return try errorResponse(status: 503, code: "e2ee_unavailable")
        }
        if handshake404 {
            return try errorResponse(status: 404, code: "not_found")
        }
        var noise: NoiseNK
        do {
            noise = try NoiseNK(remoteStatic: publicKey, prologue: prologue)
        } catch {
            return try errorResponse(status: 400, code: "e2ee_bad_handshake")
        }
        let payload: Data
        do {
            payload = try noise.readMessage1(body, localStatic: privateKey)
        } catch {
            return try errorResponse(status: 400, code: "e2ee_bad_handshake")
        }
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let version = object["v"] as? Int, version == 1,
              object["ts"] is Int,
              let rid = object["rid"] as? String, isValidRid(rid)
        else {
            return try errorResponse(status: 400, code: "e2ee_bad_handshake")
        }
        lock.lock()
        handshakePayloads.append(object)
        lock.unlock()
        let ack = Data(#"{"v":1,"ok":true}"#.utf8)
        var message2: Data
        do {
            message2 = try noise.writeMessage2(localStatic: privateKey, payload: ack)
        } catch {
            return try errorResponse(status: 400, code: "e2ee_bad_handshake")
        }
        if corruptHandshakeResponse, !message2.isEmpty {
            message2[message2.count - 1] ^= 0x01
        }
        let keys = noise.split()
        let sid = String(format: "%032x", count)
        lock.lock()
        sessions[sid] = SessionKeys(c1: keys.k1, c2: keys.k2)
        lock.unlock()
        return try response(
            status: 200,
            headers: [
                "Content-Type": "application/octet-stream",
                "X-Pi-E2EE-Session": sid,
            ],
            body: message2
        )
    }

    private func handleRPC(request: URLRequest, body: Data) throws -> MockURLProtocol.Response {
        let sid = request.value(forHTTPHeaderField: "X-Pi-E2EE-Session") ?? ""
        lock.lock()
        rpcCount += 1
        let outerError = rpcOuterError
        var expired = false
        if expireSessionsRemaining > 0 {
            expireSessionsRemaining -= 1
            expired = true
        }
        rpcRequestSids.append(sid)
        if expired {
            sessions.removeValue(forKey: sid)
        }
        let keys = sessions[sid]
        lock.unlock()

        if let outerError {
            return try errorResponse(status: outerError.status, code: outerError.code)
        }
        guard !expired, let keys else {
            return try errorResponse(status: 401, code: "e2ee_session_expired")
        }
        let plaintext: Data
        do {
            let nonce = Data(body.prefix(12))
            let ciphertext = Data(body.dropFirst(12))
            let aad = Data(("pi-eink-e2ee/v1 request:" + sid).utf8)
            plaintext = try NoiseNK.open(key: keys.c1, nonce: nonce, ciphertext: ciphertext, aad: aad)
        } catch {
            return try errorResponse(status: 400, code: "e2ee_bad_envelope")
        }
        guard let object = try? JSONSerialization.jsonObject(with: plaintext) as? [String: Any],
              let version = object["v"] as? Int, version == 1,
              let ts = object["ts"] as? Int,
              let rid = object["rid"] as? String, isValidRid(rid),
              let method = object["method"] as? String,
              ["GET", "POST", "DELETE"].contains(method),
              let path = object["path"] as? String,
              path.hasPrefix("/api/v1/"), !path.hasPrefix("/api/v1/e2ee"),
              let headersRaw = object["headers"] as? [String: Any],
              let bodyB64 = object["body"] as? String
        else {
            return try errorResponse(status: 400, code: "e2ee_bad_envelope")
        }
        var headers: [String: String] = [:]
        for (name, value) in headersRaw {
            guard let string = value as? String else {
                return try errorResponse(status: 400, code: "e2ee_bad_envelope")
            }
            headers[name] = string
        }
        let requestBody: Data
        if bodyB64.isEmpty {
            requestBody = Data()
        } else if let decoded = Data(base64Encoded: bodyB64) {
            requestBody = decoded
        } else {
            return try errorResponse(status: 400, code: "e2ee_bad_envelope")
        }

        let envelope = RecordedEnvelope(
            sid: sid,
            method: method,
            path: path,
            headers: headers,
            body: requestBody,
            rid: rid,
            ts: ts
        )
        lock.lock()
        if rpcRids.contains(rid) {
            lock.unlock()
            return try errorResponse(status: 400, code: "e2ee_replay")
        }
        rpcRids.append(rid)
        envelopes.append(envelope)
        lock.unlock()

        let inner: InnerResponse
        do {
            if let router {
                inner = try router(envelope)
            } else {
                inner = defaultRoute(envelope)
            }
        } catch {
            inner = InnerResponse(
                status: 500,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"error":"internal_error"}"#.utf8)
            )
        }
        let rawFrames: Data
        if let customRawFrames {
            rawFrames = try customRawFrames(sid, keys)
        } else {
            rawFrames = try buildFrames(sid: sid, keys: keys, response: inner)
        }
        let finalBody = responseBodyMutator?(rawFrames) ?? rawFrames
        return try response(
            status: 200,
            headers: [
                "Content-Type": "application/octet-stream",
                "Cache-Control": "no-store",
            ],
            body: finalBody
        )
    }

    // MARK: - Response / frames

    private func infoJSON() -> Data {
        let info = E2EEInfo(
            version: 1,
            enabled: infoEnabled,
            required: false,
            publicKey: infoEnabled ? publicKey.base64EncodedString() : "",
            fingerprint: infoEnabled ? makeFingerprint(publicKey: publicKey) : "",
            protocolName: "Noise_NK_25519_ChaChaPoly_SHA256",
            prologue: "pi-eink-e2ee/v1"
        )
        return (try? JSONEncoder().encode(info)) ?? Data()
    }

    private func errorResponse(status: Int, code: String) throws -> MockURLProtocol.Response {
        let data = try JSONSerialization.data(withJSONObject: ["error": code])
        return try response(status: status, headers: ["Content-Type": "application/json"], body: data)
    }

    private func response(status: Int, headers: [String: String], body: Data) throws -> MockURLProtocol.Response {
        let chunks: [Data]
        if let chunkSize = streamChunkSize, chunkSize > 0, !body.isEmpty {
            chunks = stride(from: 0, to: body.count, by: chunkSize).map { start in
                body.subdata(in: start..<min(start + chunkSize, body.count))
            }
        } else {
            chunks = [body]
        }
        return MockURLProtocol.Response(statusCode: status, headers: headers, chunks: chunks)
    }

    func makeFrame(key: Data, sid: String, index: Int, plaintext: Data) throws -> Data {
        let nonce = NoiseNK.randomBytes(12)
        let aad = Data(("pi-eink-e2ee/v1 response:" + sid + ":" + String(index)).utf8)
        let ciphertext = try NoiseNK.seal(key: key, nonce: nonce, plaintext: plaintext, aad: aad)
        let length = 12 + ciphertext.count
        var frame = Data([
            UInt8((length >> 24) & 0xFF),
            UInt8((length >> 16) & 0xFF),
            UInt8((length >> 8) & 0xFF),
            UInt8(length & 0xFF),
        ])
        frame.append(nonce)
        frame.append(ciphertext)
        return frame
    }

    func headJSON(status: Int, headers: [String: String]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "v": 1,
            "kind": "head",
            "status": status,
            "headers": headers,
        ])
    }

    func buildFrames(sid: String, keys: SessionKeys, response: InnerResponse) throws -> Data {
        var raw = Data()
        raw.append(try makeFrame(
            key: keys.c2,
            sid: sid,
            index: 0,
            plaintext: try headJSON(status: response.status, headers: response.headers)
        ))
        var index = 1
        let chunkSize = max(1, dataChunkSize)
        if !response.body.isEmpty {
            var offset = 0
            while offset < response.body.count {
                let end = min(offset + chunkSize, response.body.count)
                let chunk = response.body.subdata(in: offset..<end)
                let json = try JSONSerialization.data(withJSONObject: [
                    "v": 1,
                    "kind": "data",
                    "b64": chunk.base64EncodedString(),
                ])
                raw.append(try makeFrame(key: keys.c2, sid: sid, index: index, plaintext: json))
                index += 1
                offset = end
            }
        }
        let endJSON = try JSONSerialization.data(withJSONObject: ["v": 1, "kind": "end"])
        raw.append(try makeFrame(key: keys.c2, sid: sid, index: index, plaintext: endJSON))
        return raw
    }

    private func defaultRoute(_ envelope: RecordedEnvelope) -> InnerResponse {
        switch (envelope.method, envelope.path) {
        case ("POST", "/api/v1/pair"):
            return InnerResponse(body: Data(Fixtures.pairJSON.utf8))
        case ("GET", "/api/v1/me"):
            return InnerResponse(body: Data(Fixtures.meJSON.utf8))
        case ("GET", "/api/v1/devices"):
            return InnerResponse(body: Data(Fixtures.devicesJSON.utf8))
        default:
            break
        }
        if envelope.path.hasPrefix("/api/v1/sessions/sess-1/images/") {
            return InnerResponse(headers: ["Content-Type": "image/png"], body: Self.pngBytes)
        }
        if envelope.path.hasPrefix("/api/v1/sessions/sess-1/snapshot") {
            return InnerResponse(body: Data(Fixtures.snapshotJSON.utf8))
        }
        if envelope.path.hasPrefix("/api/v1/sessions/sess-1/events") {
            let sse = ": ping\n\n"
                + "event: snapshot\nid: 1\ndata: \(Fixtures.snapshotEventJSON)\n\n"
            return InnerResponse(
                headers: ["Content-Type": "text/event-stream; charset=utf-8"],
                body: Data(sse.utf8)
            )
        }
        return InnerResponse(status: 404, body: Data(#"{"error":"not_found"}"#.utf8))
    }
}

private final class EventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [SessionEvent] = []

    func append(_ event: SessionEvent) {
        lock.lock()
        defer { lock.unlock() }
        events.append(event)
    }

    func snapshot() -> [SessionEvent] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

final class E2EETests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    private func fastRetryPolicy() -> SSERetryPolicy {
        SSERetryPolicy(baseDelay: 0.01, maxDelay: 0.05, jitterFraction: 0)
    }

    private func startClient(
        server: E2EEMockServer,
        pinnedKey: Data? = nil,
        token: String? = "device-token",
        retryPolicy: SSERetryPolicy? = nil
    ) throws -> (APIClient, MemoryTokenStore) {
        MockURLProtocol.setBodyHandler { request, body in
            try server.handle(request: request, body: body)
        }
        let configuration = try E2EEConfiguration(pinnedPublicKey: pinnedKey ?? server.publicKey)
        let store = MemoryTokenStore(token: token)
        let client = APIClient(
            baseURL: TestEnv.baseURL,
            tokenStore: store,
            urlSession: TestEnv.makeSession(),
            retryPolicy: retryPolicy ?? fastRetryPolicy(),
            e2ee: configuration
        )
        return (client, store)
    }

    private static let headerWhitelist: Set<String> = [
        "Authorization", "Accept-Language", "X-Eink-Lang", "Last-Event-ID", "Content-Type", "Accept",
    ]

    // MARK: - RPC paths

    func testMePairImageSnapshotGoThroughEncryptedRPC() async throws {
        let server = E2EEMockServer()
        server.dataChunkSize = 16
        let (client, store) = try startClient(server: server, token: nil)

        let pair = try await client.pair(token: "master-token", name: "iPhone")
        XCTAssertEqual(pair.deviceToken, "dev-token-1")
        XCTAssertEqual(try store.loadToken(), "dev-token-1")

        let me = try await client.me()
        XCTAssertEqual(me.id, "dev-1")
        XCTAssertEqual(me.caps, "full")

        let image = try await client.imageData(sessionId: "sess-1", entryId: "m2", blockIndex: 3)
        XCTAssertEqual(image.mimeType, "image/png")
        XCTAssertEqual(image.data, E2EEMockServer.pngBytes)

        let snapshot = try await client.snapshot(sessionId: "sess-1", limit: 50)
        XCTAssertEqual(snapshot.cursor, "12")
        XCTAssertEqual(snapshot.session.id, "sess-1")

        let snap = server.snapshot()
        XCTAssertEqual(snap.handshakeCount, 1)
        XCTAssertEqual(snap.rpcCount, 4)
        XCTAssertEqual(snap.envelopes.count, 4)
        XCTAssertEqual(snap.envelopes.map(\.path), [
            "/api/v1/pair",
            "/api/v1/me",
            "/api/v1/sessions/sess-1/images/m2/3",
            "/api/v1/sessions/sess-1/snapshot?limit=50",
        ])
        XCTAssertEqual(snap.envelopes[0].method, "POST")
        XCTAssertNil(snap.envelopes[0].headers["Authorization"])
        let pairBody = try TestEnv.jsonObject(from: snap.envelopes[0].body)
        XCTAssertEqual(pairBody["token"] as? String, "master-token")
        XCTAssertEqual(pairBody["name"] as? String, "iPhone")
        XCTAssertNil(pairBody["readonly"])

        XCTAssertEqual(snap.envelopes[1].headers["Authorization"], "Bearer dev-token-1")
        XCTAssertEqual(snap.envelopes[2].headers["Accept"], "image/*, */*")
        XCTAssertEqual(snap.envelopes[2].headers["Authorization"], "Bearer dev-token-1")
        for envelope in snap.envelopes {
            XCTAssertTrue(
                Set(envelope.headers.keys).isSubset(of: Self.headerWhitelist),
                "unexpected envelope headers: \(envelope.headers.keys)"
            )
            XCTAssertTrue(isValidRid(envelope.rid))
            XCTAssertLessThanOrEqual(abs(Int(Date().timeIntervalSince1970) - envelope.ts), 300)
        }
        XCTAssertEqual(Set(snap.rpcRids).count, 4)
        XCTAssertEqual(snap.handshakePayloads.count, 1)
        XCTAssertEqual(snap.handshakePayloads.first?["v"] as? Int, 1)
        let handshakeRid = try XCTUnwrap(snap.handshakePayloads.first?["rid"] as? String)
        XCTAssertTrue(isValidRid(handshakeRid))

        // 外层请求绝不出现明文 Authorization / 内部 path / token
        let requests = MockURLProtocol.requests
        XCTAssertEqual(requests.count, 5)
        XCTAssertEqual(requests[0].url?.path, "/api/v1/e2ee/handshake")
        XCTAssertNil(requests[0].value(forHTTPHeaderField: "Authorization"))
        let bodies = MockURLProtocol.bodies
        XCTAssertEqual(bodies.count, 5)
        let forbidden: [String] = [
            "Bearer", "master-token", "dev-token-1", "/api/v1/me", "/api/v1/pair",
            "/api/v1/sessions", "/api/v1/e2ee/handshake",
        ]
        for request in requests {
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }
        for request in requests.dropFirst() {
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/e2ee/rpc")
            XCTAssertNotNil(request.value(forHTTPHeaderField: "X-Pi-E2EE-Session"))
            let absolute = request.url?.absoluteString ?? ""
            for token in forbidden {
                XCTAssertFalse(absolute.contains(token), "outer URL leaked \(token)")
            }
        }
        for body in bodies {
            let lossy = String(decoding: body, as: UTF8.self)
            for token in forbidden {
                XCTAssertFalse(lossy.contains(token), "outer body leaked \(token)")
            }
        }
    }

    func testInnerHTTPErrorPreservesDecryptedStatusAndBody() async throws {
        let server = E2EEMockServer()
        server.router = { envelope in
            guard envelope.path == "/api/v1/me" else {
                return E2EEMockServer.InnerResponse(status: 404, body: Data(#"{"error":"not_found"}"#.utf8))
            }
            return E2EEMockServer.InnerResponse(
                status: 403,
                headers: ["Content-Type": "application/json; charset=utf-8"],
                body: Data(#"{"error":"invalid_token","msg":"bad token"}"#.utf8)
            )
        }
        let (client, _) = try startClient(server: server)
        do {
            _ = try await client.me()
            XCTFail("expected inner 403 error")
        } catch let error as APIError {
            XCTAssertEqual(error.kind, .http)
            XCTAssertEqual(error.statusCode, 403)
            XCTAssertEqual(error.code, "invalid_token")
            XCTAssertEqual(error.message, "bad token")
        }
        let snap = server.snapshot()
        XCTAssertEqual(snap.handshakeCount, 1)
        XCTAssertEqual(snap.rpcCount, 1)
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
    }

    // MARK: - SSE

    func testSSEDecryptsMultipleFramesAndSendsLastEventIdInEncryptedHeaders() async throws {
        let server = E2EEMockServer()
        server.dataChunkSize = 9
        server.streamChunkSize = 7
        server.router = { envelope in
            guard envelope.path.hasPrefix("/api/v1/sessions/sess-1/events") else {
                return E2EEMockServer.InnerResponse(status: 404, body: Data(#"{"error":"not_found"}"#.utf8))
            }
            if envelope.headers["Last-Event-ID"] == nil {
                let sse = ": ping\n\n"
                    + "event: snapshot\nid: 1\ndata: \(Fixtures.snapshotEventJSON)\n\n"
                return E2EEMockServer.InnerResponse(
                    headers: ["Content-Type": "text/event-stream; charset=utf-8"],
                    body: Data(sse.utf8)
                )
            }
            let sse = "event: update\nid: 2\ndata: \(Fixtures.updateEventJSON)\n\n"
            return E2EEMockServer.InnerResponse(
                headers: ["Content-Type": "text/event-stream; charset=utf-8"],
                body: Data(sse.utf8)
            )
        }
        let (client, _) = try startClient(server: server)
        let collector = EventCollector()
        let expectation = expectation(description: "received snapshot and update")
        let task = Task {
            do {
                for try await event in client.events(sessionId: "sess-1") {
                    collector.append(event)
                    if collector.snapshot().count >= 2 {
                        expectation.fulfill()
                        break
                    }
                }
            } catch {
                XCTFail("stream failed: \(error)")
                expectation.fulfill()
            }
        }
        await fulfillment(of: [expectation], timeout: 5)
        task.cancel()

        let events = collector.snapshot()
        XCTAssertGreaterThanOrEqual(events.count, 2)
        guard events.count >= 2 else { return }
        XCTAssertEqual(events[0].kind, .snapshot)
        XCTAssertEqual(events[0].id, "1")
        XCTAssertEqual(events[0].snapshot.cursor, "1")
        XCTAssertEqual(events[1].kind, .update)
        XCTAssertEqual(events[1].id, "2")
        XCTAssertEqual(events[1].snapshot.cursor, "2")

        let snap = server.snapshot()
        XCTAssertEqual(snap.handshakeCount, 1)
        let eventEnvelopes = snap.envelopes.filter { $0.path.hasPrefix("/api/v1/sessions/sess-1/events") }
        XCTAssertGreaterThanOrEqual(eventEnvelopes.count, 2)
        XCTAssertEqual(eventEnvelopes[0].method, "GET")
        XCTAssertEqual(eventEnvelopes[0].path, "/api/v1/sessions/sess-1/events?limit=100")
        XCTAssertEqual(eventEnvelopes[0].headers["Accept"], "text/event-stream")
        XCTAssertEqual(eventEnvelopes[0].headers["Authorization"], "Bearer device-token")
        XCTAssertNil(eventEnvelopes[0].headers["Last-Event-ID"])
        XCTAssertEqual(eventEnvelopes[0].body, Data())
        XCTAssertEqual(eventEnvelopes[1].headers["Last-Event-ID"], "1")
        for envelope in eventEnvelopes {
            XCTAssertTrue(Set(envelope.headers.keys).isSubset(of: Self.headerWhitelist))
        }

        // 外层全部是加密 RPC，无明文 Authorization/path
        let requests = MockURLProtocol.requests
        XCTAssertEqual(requests.first?.url?.path, "/api/v1/e2ee/handshake")
        let rpcRequests = requests.filter { $0.url?.path == "/api/v1/e2ee/rpc" }
        XCTAssertGreaterThanOrEqual(rpcRequests.count, 2)
        for request in rpcRequests {
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertFalse((request.url?.absoluteString ?? "").contains("/sessions/"))
        }
    }

    func testSSESessionExpiredRehandshakesAndReconnectsOnce() async throws {
        let server = E2EEMockServer()
        server.expireSessionsRemaining = 1
        server.router = { _ in
            let sse = "event: snapshot\nid: 1\ndata: \(Fixtures.snapshotEventJSON)\n\n"
            return E2EEMockServer.InnerResponse(
                headers: ["Content-Type": "text/event-stream; charset=utf-8"],
                body: Data(sse.utf8)
            )
        }
        let (client, _) = try startClient(server: server)
        let collector = EventCollector()
        let expectation = expectation(description: "received event after re-handshake")
        let task = Task {
            do {
                for try await event in client.events(sessionId: "sess-1") {
                    collector.append(event)
                    expectation.fulfill()
                    break
                }
            } catch {
                XCTFail("stream failed: \(error)")
                expectation.fulfill()
            }
        }
        await fulfillment(of: [expectation], timeout: 5)
        task.cancel()

        XCTAssertEqual(collector.snapshot().first?.kind, .snapshot)
        let snap = server.snapshot()
        XCTAssertEqual(snap.handshakeCount, 2)
        XCTAssertEqual(snap.rpcCount, 2)
        XCTAssertEqual(snap.envelopes.count, 1)
        XCTAssertEqual(snap.envelopes.first?.path, "/api/v1/sessions/sess-1/events?limit=100")
        XCTAssertEqual(snap.rpcRequestSids.count, 2)
        XCTAssertNotEqual(snap.rpcRequestSids[0], snap.rpcRequestSids[1])
    }

    func testSSETamperedFrameFailsStreamWithBadFrame() async throws {
        let server = E2EEMockServer()
        server.router = { _ in
            let sse = "event: snapshot\nid: 1\ndata: \(Fixtures.snapshotEventJSON)\n\n"
            return E2EEMockServer.InnerResponse(
                headers: ["Content-Type": "text/event-stream; charset=utf-8"],
                body: Data(sse.utf8)
            )
        }
        server.responseBodyMutator = { data in
            var copy = data
            guard copy.count > 4 else { return copy }
            let headLength = (Int(copy[0]) << 24) | (Int(copy[1]) << 16) | (Int(copy[2]) << 8) | Int(copy[3])
            let dataFrameStart = 4 + headLength
            // 篡改第一个 data 帧的密文（跳过 4 字节长度 + 12 字节 nonce）
            let flipIndex = dataFrameStart + 4 + 12
            if flipIndex < copy.count {
                copy[flipIndex] ^= 0x01
            }
            return copy
        }
        let (client, _) = try startClient(server: server)
        var received: [SessionEvent] = []
        do {
            for try await event in client.events(sessionId: "sess-1") {
                received.append(event)
            }
            XCTFail("expected bad_frame error")
        } catch let error as E2EEError {
            XCTAssertEqual(error.code, "bad_frame")
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        XCTAssertTrue(received.isEmpty)
        let snap = server.snapshot()
        XCTAssertEqual(snap.handshakeCount, 1)
        XCTAssertEqual(snap.rpcCount, 1)
    }

    func testSSEInnerUnauthorizedFailsFastWithoutReconnect() async throws {
        let server = E2EEMockServer()
        server.router = { _ in
            E2EEMockServer.InnerResponse(
                status: 403,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"error":"invalid_token"}"#.utf8)
            )
        }
        let (client, _) = try startClient(server: server)
        do {
            for try await _ in client.events(sessionId: "sess-1") {
                XCTFail("should not emit events")
            }
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.kind, .http)
            XCTAssertEqual(error.statusCode, 403)
            XCTAssertEqual(error.code, "invalid_token")
        }
        let snap = server.snapshot()
        XCTAssertEqual(snap.handshakeCount, 1)
        XCTAssertEqual(snap.rpcCount, 1)
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
    }

    // MARK: - Frame integrity

    func testTamperedFrameFailsWithBadFrame() async throws {
        let server = E2EEMockServer()
        server.responseBodyMutator = { data in
            var copy = data
            if !copy.isEmpty {
                copy[copy.count - 1] ^= 0x01
            }
            return copy
        }
        let (client, _) = try startClient(server: server)
        do {
            _ = try await client.me()
            XCTFail("expected bad_frame error")
        } catch let error as E2EEError {
            XCTAssertEqual(error.code, "bad_frame")
        }
        let snap = server.snapshot()
        XCTAssertEqual(snap.handshakeCount, 1)
        XCTAssertEqual(snap.rpcCount, 1)
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
    }

    func testFrameIndexGapFailsWithBadFrame() async throws {
        let server = E2EEMockServer()
        server.customRawFrames = { sid, keys in
            var raw = Data()
            let head = try server.headJSON(status: 200, headers: ["Content-Type": "application/json"])
            raw.append(try server.makeFrame(key: keys.c2, sid: sid, index: 0, plaintext: head))
            let dataJSON = try JSONSerialization.data(withJSONObject: [
                "v": 1,
                "kind": "data",
                "b64": Data(Fixtures.meJSON.utf8).base64EncodedString(),
            ])
            // 跳过 index 1：客户端按 index 1 解密第二帧必须失败（序号不连续）
            raw.append(try server.makeFrame(key: keys.c2, sid: sid, index: 2, plaintext: dataJSON))
            let end = try JSONSerialization.data(withJSONObject: ["v": 1, "kind": "end"])
            raw.append(try server.makeFrame(key: keys.c2, sid: sid, index: 3, plaintext: end))
            return raw
        }
        let (client, _) = try startClient(server: server)
        do {
            _ = try await client.me()
            XCTFail("expected bad_frame error")
        } catch let error as E2EEError {
            XCTAssertEqual(error.code, "bad_frame")
        }
        XCTAssertEqual(server.snapshot().rpcCount, 1)
    }

    func testTruncatedAndMissingEndFramesFailWithBadFrame() async throws {
        // 截断末尾字节
        do {
            let server = E2EEMockServer()
            server.responseBodyMutator = { Data($0.dropLast(5)) }
            let (client, _) = try startClient(server: server)
            do {
                _ = try await client.me()
                XCTFail("expected bad_frame error on truncated stream")
            } catch let error as E2EEError {
                XCTAssertEqual(error.code, "bad_frame")
            }
            XCTAssertEqual(server.snapshot().rpcCount, 1)
            MockURLProtocol.reset()
        }

        // 缺少 end 帧（非流式响应必须 head + data + end）
        do {
            let server = E2EEMockServer()
            server.customRawFrames = { sid, keys in
                var raw = Data()
                let head = try server.headJSON(status: 200, headers: ["Content-Type": "application/json"])
                raw.append(try server.makeFrame(key: keys.c2, sid: sid, index: 0, plaintext: head))
                let dataJSON = try JSONSerialization.data(withJSONObject: [
                    "v": 1,
                    "kind": "data",
                    "b64": Data(Fixtures.meJSON.utf8).base64EncodedString(),
                ])
                raw.append(try server.makeFrame(key: keys.c2, sid: sid, index: 1, plaintext: dataJSON))
                return raw
            }
            let (client, _) = try startClient(server: server)
            do {
                _ = try await client.me()
                XCTFail("expected bad_frame error on missing end frame")
            } catch let error as E2EEError {
                XCTAssertEqual(error.code, "bad_frame")
            }
            XCTAssertEqual(server.snapshot().rpcCount, 1)
        }
    }

    // MARK: - Session expiry / outer errors

    func testSessionExpiredRehandshakesAndRetriesOnce() async throws {
        let server = E2EEMockServer()
        server.expireSessionsRemaining = 1
        let (client, _) = try startClient(server: server)

        let me = try await client.me()
        XCTAssertEqual(me.id, "dev-1")

        let snap = server.snapshot()
        XCTAssertEqual(snap.handshakeCount, 2)
        XCTAssertEqual(snap.rpcCount, 2)
        XCTAssertEqual(snap.envelopes.count, 1)
        XCTAssertEqual(snap.envelopes.first?.path, "/api/v1/me")
        XCTAssertEqual(snap.rpcRequestSids.count, 2)
        XCTAssertNotEqual(snap.rpcRequestSids[0], snap.rpcRequestSids[1])

        let paths = MockURLProtocol.requests.map { $0.url?.path ?? "" }
        XCTAssertEqual(paths, [
            "/api/v1/e2ee/handshake",
            "/api/v1/e2ee/rpc",
            "/api/v1/e2ee/handshake",
            "/api/v1/e2ee/rpc",
        ])
        let rpcRequests = MockURLProtocol.requests.filter { $0.url?.path == "/api/v1/e2ee/rpc" }
        XCTAssertEqual(rpcRequests.count, 2)
        XCTAssertEqual(rpcRequests[0].value(forHTTPHeaderField: "X-Pi-E2EE-Session"), snap.rpcRequestSids[0])
        XCTAssertEqual(rpcRequests[1].value(forHTTPHeaderField: "X-Pi-E2EE-Session"), snap.rpcRequestSids[1])
    }

    func testSessionExpiredRetriesOnlyOnce() async throws {
        let server = E2EEMockServer()
        server.expireSessionsRemaining = 5
        let (client, _) = try startClient(server: server)
        do {
            _ = try await client.me()
            XCTFail("expected session_expired error")
        } catch let error as E2EEError {
            XCTAssertEqual(error.code, "session_expired")
            XCTAssertEqual(error.statusCode, 401)
            XCTAssertEqual(error.serverCode, "e2ee_session_expired")
        }
        let snap = server.snapshot()
        XCTAssertEqual(snap.handshakeCount, 2)
        XCTAssertEqual(snap.rpcCount, 2)
    }

    func testOuterRPCErrorMapsToAPIErrorWithoutRetry() async throws {
        let cases: [(Int, String)] = [
            (400, "e2ee_bad_envelope"),
            (400, "e2ee_replay"),
            (426, "e2ee_required"),
            (503, "e2ee_unavailable"),
        ]
        for (status, code) in cases {
            MockURLProtocol.reset()
            let server = E2EEMockServer()
            server.rpcOuterError = (status, code)
            let (client, _) = try startClient(server: server)
            do {
                _ = try await client.me()
                XCTFail("expected error for \(code)")
            } catch let error as APIError {
                XCTAssertEqual(error.kind, .http, code)
                XCTAssertEqual(error.statusCode, status, code)
                XCTAssertEqual(error.code, code)
            } catch {
                XCTFail("unexpected error \(error) for \(code)")
            }
            let snap = server.snapshot()
            XCTAssertEqual(snap.handshakeCount, 1, code)
            XCTAssertEqual(snap.rpcCount, 1, code)
            XCTAssertEqual(MockURLProtocol.requests.count, 2, code)
        }
    }

    // MARK: - Pin / availability

    func testPinMismatchFailsHandshakeWithoutPlaintextFallback() async throws {
        let server = E2EEMockServer()
        let wrongPin = try NoiseNK.derivePublicKey(fromPrivate: Data((33...64).map { UInt8($0) }))
        XCTAssertNotEqual(wrongPin, server.publicKey)
        let (client, _) = try startClient(server: server, pinnedKey: wrongPin)
        do {
            _ = try await client.me()
            XCTFail("expected handshake failure")
        } catch let error as E2EEError {
            XCTAssertEqual(error.code, "handshake_failed")
            XCTAssertEqual(error.statusCode, 400)
            XCTAssertEqual(error.serverCode, "e2ee_bad_handshake")
        }
        let snap = server.snapshot()
        XCTAssertEqual(snap.handshakeCount, 1)
        XCTAssertEqual(snap.rpcCount, 0)
        XCTAssertTrue(snap.envelopes.isEmpty)
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
        XCTAssertEqual(MockURLProtocol.request(at: 0)?.url?.path, "/api/v1/e2ee/handshake")
        XCTAssertNil(MockURLProtocol.request(at: 0)?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(MockURLProtocol.requests.contains { $0.url?.path == "/api/v1/me" })
    }

    func testCorruptedHandshakeResponseBecomesPinMismatch() async throws {
        let server = E2EEMockServer()
        server.corruptHandshakeResponse = true
        let (client, _) = try startClient(server: server)
        do {
            _ = try await client.me()
            XCTFail("expected pin mismatch")
        } catch let error as E2EEError {
            XCTAssertEqual(error.code, "pin_mismatch")
        }
        let snap = server.snapshot()
        XCTAssertEqual(snap.handshakeCount, 1)
        XCTAssertEqual(snap.rpcCount, 0)
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
    }

    func testDisabledOrMissingE2EEEndpointReportsNotEnabled() async throws {
        for mode in ["disabled", "404"] {
            MockURLProtocol.reset()
            let server = E2EEMockServer()
            if mode == "disabled" {
                server.disabled = true
            } else {
                server.handshake404 = true
            }
            let (client, _) = try startClient(server: server)
            do {
                _ = try await client.me()
                XCTFail("expected not_enabled for \(mode)")
            } catch let error as E2EEError {
                XCTAssertEqual(error.code, "not_enabled", mode)
                XCTAssertEqual(error.statusCode, mode == "disabled" ? 503 : 404, mode)
            }
            let snap = server.snapshot()
            XCTAssertEqual(snap.handshakeCount, 1, mode)
            XCTAssertEqual(snap.rpcCount, 0, mode)
            XCTAssertEqual(MockURLProtocol.requests.count, 1, mode)
            XCTAssertEqual(MockURLProtocol.request(at: 0)?.url?.path, "/api/v1/e2ee/handshake", mode)
        }
    }

    // MARK: - Plaintext endpoints

    func testE2EEInfoAndHealthStayPlaintextInE2EEMode() async throws {
        let server = E2EEMockServer()
        let (client, _) = try startClient(server: server)

        let health = try await client.health()
        XCTAssertEqual(health, HealthResponse(ok: true, version: "1"))

        let info = try await client.e2eeInfo()
        XCTAssertEqual(info.version, 1)
        XCTAssertTrue(info.enabled)
        XCTAssertFalse(info.required)
        XCTAssertEqual(info.publicKey, server.publicKey.base64EncodedString())
        XCTAssertEqual(info.fingerprint, makeFingerprint(publicKey: server.publicKey))
        XCTAssertEqual(info.protocolName, "Noise_NK_25519_ChaChaPoly_SHA256")
        XCTAssertEqual(info.protocol, info.protocolName)
        XCTAssertEqual(info.prologue, "pi-eink-e2ee/v1")
        XCTAssertEqual(info.publicKeyData, server.publicKey)

        let snap = server.snapshot()
        XCTAssertEqual(snap.handshakeCount, 0)
        XCTAssertEqual(snap.rpcCount, 0)
        let requests = MockURLProtocol.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].httpMethod, "GET")
        XCTAssertEqual(requests[0].url?.path, "/api/v1/health")
        XCTAssertNil(requests[0].value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(requests[1].httpMethod, "GET")
        XCTAssertEqual(requests[1].url?.path, "/api/v1/e2ee/info")
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "Authorization"))
        for request in requests {
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Pi-E2EE-Session"))
        }

        // enabled=false 时仍可明文取 info，且不触发握手
        server.infoEnabled = false
        let disabledInfo = try await client.e2eeInfo()
        XCTAssertFalse(disabledInfo.enabled)
        XCTAssertEqual(disabledInfo.publicKey, "")
        XCTAssertEqual(disabledInfo.fingerprint, "")
        XCTAssertEqual(server.snapshot().handshakeCount, 0)
        XCTAssertEqual(MockURLProtocol.requests.last?.url?.path, "/api/v1/e2ee/info")
    }

    // MARK: - Concurrency

    func testConcurrentRequestsShareSingleHandshake() async throws {
        let server = E2EEMockServer()
        server.handshakeDelay = 0.05
        let (client, _) = try startClient(server: server)

        let results = try await withThrowingTaskGroup(of: MeResponse.self) { group in
            for _ in 0..<5 {
                group.addTask { try await client.me() }
            }
            var responses: [MeResponse] = []
            for try await response in group {
                responses.append(response)
            }
            return responses
        }
        XCTAssertEqual(results.count, 5)
        XCTAssertTrue(results.allSatisfy { $0.id == "dev-1" && $0.caps == "full" })

        let snap = server.snapshot()
        XCTAssertEqual(snap.handshakeCount, 1)
        XCTAssertEqual(snap.rpcCount, 5)
        XCTAssertEqual(snap.envelopes.count, 5)
        XCTAssertTrue(snap.envelopes.allSatisfy {
            $0.path == "/api/v1/me" && $0.headers["Authorization"] == "Bearer device-token"
        })
        XCTAssertEqual(Set(snap.rpcRids).count, 5)

        let handshakeRequests = MockURLProtocol.requests.filter { $0.url?.path == "/api/v1/e2ee/handshake" }
        XCTAssertEqual(handshakeRequests.count, 1)
        XCTAssertEqual(MockURLProtocol.requests.count, 6)
    }

    func testE2EEInfoWireFieldsCodable() throws {
        let publicKey = Data((0..<32).map { UInt8($0) })
        let json = """
        {"version":1,"enabled":true,"required":false,"publicKey":"\(publicKey.base64EncodedString())","fingerprint":"\(makeFingerprint(publicKey: publicKey))","protocol":"Noise_NK_25519_ChaChaPoly_SHA256","prologue":"pi-eink-e2ee/v1"}
        """
        let info = try JSONDecoder().decode(E2EEInfo.self, from: Data(json.utf8))
        XCTAssertEqual(info.version, 1)
        XCTAssertTrue(info.enabled)
        XCTAssertFalse(info.required)
        XCTAssertEqual(info.publicKey, publicKey.base64EncodedString())
        XCTAssertEqual(info.fingerprint, makeFingerprint(publicKey: publicKey))
        XCTAssertEqual(info.protocolName, "Noise_NK_25519_ChaChaPoly_SHA256")
        XCTAssertEqual(info.protocol, info.protocolName)
        XCTAssertEqual(info.prologue, "pi-eink-e2ee/v1")
        XCTAssertEqual(info.publicKeyData, publicKey)

        let encoded = try JSONEncoder().encode(info)
        let object = try TestEnv.jsonObject(from: encoded)
        XCTAssertEqual(object["protocol"] as? String, "Noise_NK_25519_ChaChaPoly_SHA256")
        XCTAssertEqual(object["publicKey"] as? String, publicKey.base64EncodedString())
        XCTAssertEqual(object["prologue"] as? String, "pi-eink-e2ee/v1")

        // 缺字段 fail-closed
        let missing = try JSONDecoder().decode(E2EEInfo.self, from: Data("{}".utf8))
        XCTAssertFalse(missing.enabled)
        XCTAssertFalse(missing.required)
        XCTAssertEqual(missing.publicKey, "")
        XCTAssertEqual(missing.protocolName, "Noise_NK_25519_ChaChaPoly_SHA256")
    }

    // MARK: - Pin store / configuration

    func testMemoryPinStoreAndConfigurationValidation() throws {
        let store = MemoryPinStore()
        XCTAssertNil(try store.loadPin())
        try store.savePin("pin-1")
        XCTAssertEqual(try store.loadPin(), "pin-1")
        try store.deletePin()
        XCTAssertNil(try store.loadPin())

        let seeded = MemoryPinStore(pin: "seeded")
        XCTAssertEqual(try seeded.loadPin(), "seeded")

        let keychain = KeychainPinStore()
        XCTAssertEqual(keychain.service, "pi-eink")
        XCTAssertEqual(keychain.account, "e2ee-pinned-key")

        XCTAssertThrowsError(try E2EEConfiguration(pinnedPublicKey: Data(count: 31)))
        XCTAssertThrowsError(try E2EEConfiguration(pinnedPublicKey: Data(count: 33)))
        let key = Data((1...32).map { UInt8($0) })
        let config = try E2EEConfiguration(pinnedPublicKey: key, label: "test server")
        XCTAssertEqual(config.pinString, key.base64EncodedString())
        XCTAssertEqual(config.fingerprint, makeFingerprint(publicKey: key))
        XCTAssertEqual(config.label, "test server")
        let restored = try E2EEConfiguration(pinString: config.pinString)
        XCTAssertEqual(restored.pinnedPublicKey, config.pinnedPublicKey)
        XCTAssertEqual(restored.prologue, config.prologue)
        XCTAssertNil(restored.label)
        XCTAssertThrowsError(try E2EEConfiguration(pinString: "not-base64"))
        XCTAssertThrowsError(try E2EEConfiguration(pinString: Data(count: 31).base64EncodedString()))
    }
}
