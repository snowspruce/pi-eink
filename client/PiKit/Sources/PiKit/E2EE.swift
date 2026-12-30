import Foundation

// MARK: - Public model

/// `GET /api/v1/e2ee/info` 载荷（契约 `docs/E2EE.md` §4.1）。
public struct E2EEInfo: Codable, Sendable, Equatable {
    public var version: Int
    public var enabled: Bool
    public var required: Bool
    public var publicKey: String
    public var fingerprint: String
    public var protocolName: String
    public var prologue: String

    /// wire 字段名为 `protocol`。
    public var `protocol`: String { protocolName }

    private enum CodingKeys: String, CodingKey {
        case version, enabled, required, publicKey, fingerprint, prologue
        case protocolName = "protocol"
    }

    public init(
        version: Int = 1,
        enabled: Bool = false,
        required: Bool = false,
        publicKey: String = "",
        fingerprint: String = "",
        protocolName: String = "Noise_NK_25519_ChaChaPoly_SHA256",
        prologue: String = "pi-eink-e2ee/v1"
    ) {
        self.version = version
        self.enabled = enabled
        self.required = required
        self.publicKey = publicKey
        self.fingerprint = fingerprint
        self.protocolName = protocolName
        self.prologue = prologue
    }

    /// 容错解码：缺字段 fail-closed（`enabled` 默认 false）。
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = container.optionalInt(.version) ?? 1
        self.enabled = container.bool(.enabled, default: false)
        self.required = container.bool(.required, default: false)
        self.publicKey = container.string(.publicKey)
        self.fingerprint = container.string(.fingerprint)
        let rawProtocol = container.string(.protocolName)
        self.protocolName = rawProtocol.isEmpty ? "Noise_NK_25519_ChaChaPoly_SHA256" : rawProtocol
        let rawPrologue = container.string(.prologue)
        self.prologue = rawPrologue.isEmpty ? "pi-eink-e2ee/v1" : rawPrologue
    }

    /// 标准 base64 公钥解码（32 字节 raw）；非法或缺失返回 nil。
    public var publicKeyData: Data? {
        guard let data = Data(base64Encoded: publicKey), data.count == 32 else { return nil }
        return data
    }
}

/// 客户端 E2EE 配置：固定（pin）的服务端公钥 + prologue。
///
/// `label` 仅用于展示/排查，不参与任何 wire 字段。
public struct E2EEConfiguration: Sendable, Equatable {
    public static let defaultPrologue = Data("pi-eink-e2ee/v1".utf8)

    public let pinnedPublicKey: Data
    public let prologue: Data
    public let label: String?

    public init(
        pinnedPublicKey: Data,
        prologue: Data = E2EEConfiguration.defaultPrologue,
        label: String? = nil
    ) throws {
        guard pinnedPublicKey.count == 32 else {
            throw E2EEError(
                code: E2EEError.Code.invalidConfiguration,
                message: "pinned public key must be 32 bytes"
            )
        }
        self.pinnedPublicKey = pinnedPublicKey
        self.prologue = prologue
        self.label = label
    }

    /// 从 pin store 字符串（标准 base64 的 32 字节 raw 公钥）恢复配置。
    public init(
        pinString: String,
        prologue: Data = E2EEConfiguration.defaultPrologue,
        label: String? = nil
    ) throws {
        let trimmed = pinString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = Data(base64Encoded: trimmed), raw.count == 32 else {
            throw E2EEError(
                code: E2EEError.Code.invalidConfiguration,
                message: "pinned public key string is invalid"
            )
        }
        try self.init(pinnedPublicKey: raw, prologue: prologue, label: label)
    }

    /// pin store 持久化字符串（标准 base64）。
    public var pinString: String {
        pinnedPublicKey.base64EncodedString()
    }

    public var fingerprint: String {
        E2EEFingerprint.compute(publicKey: pinnedPublicKey)
    }
}

/// E2EE 客户端错误（错误码供 UI/日志使用，绝不包含明文/密钥/token）。
public struct E2EEError: Error, Sendable, Equatable, LocalizedError, CustomStringConvertible {
    /// 错误码常量（与 `code` 字符串比较）。
    public enum Code {
        public static let pinMismatch = "pin_mismatch"
        public static let handshakeFailed = "handshake_failed"
        public static let sessionExpired = "session_expired"
        public static let badFrame = "bad_frame"
        public static let notEnabled = "not_enabled"
        public static let transport = "transport"
        public static let invalidConfiguration = "invalid_configuration"
        public static let invalidEnvelope = "invalid_envelope"
    }

    public let code: String
    public let statusCode: Int?
    public let serverCode: String?
    public let message: String

    public init(code: String, message: String, statusCode: Int? = nil, serverCode: String? = nil) {
        self.code = code
        self.statusCode = statusCode
        self.serverCode = serverCode
        self.message = message
    }

    public var errorDescription: String? { message }

    public var description: String {
        if let statusCode {
            return "E2EE \(code) (HTTP \(statusCode)): \(message)"
        }
        return "E2EE \(code): \(message)"
    }
}

// MARK: - Wire frames (internal)

/// 解密后的一帧（head/data/end）。
struct E2EEFrame: Sendable, Equatable {
    enum Kind: String, Sendable {
        case head
        case data
        case end
    }

    let kind: Kind
    let status: Int?
    let headers: [String: String]
    let data: Data
}

/// 增量帧流解析器：`u32be(len) || nonce(12) || ciphertext`，index 从 0 严格连续。
struct E2EEFrameStreamDecoder: Sendable {
    private let sid: String
    private let key: Data
    private var index = 0
    private var sawHead = false
    private var ended = false
    private var pendingLength: Int?
    private var buffer: [UInt8] = []

    init(sid: String, key: Data) {
        self.sid = sid
        self.key = key
    }

    var isEnded: Bool { ended }
    var hasHead: Bool { sawHead }

    /// 非流式：一次性喂入全部字节，返回本次可解出的完整帧。
    mutating func append(_ data: Data) throws -> [E2EEFrame] {
        if data.isEmpty { return [] }
        if ended {
            throw E2EEChannel.badFrame("trailing bytes after end frame")
        }
        buffer.append(contentsOf: data)
        var frames: [E2EEFrame] = []
        while true {
            if pendingLength == nil {
                guard buffer.count >= 4 else { break }
                let length = E2EEFrameStreamDecoder.readLength(buffer)
                guard length >= 12 + 16, length <= E2EEChannel.maxFrameLength else {
                    throw E2EEChannel.badFrame("invalid frame length")
                }
                pendingLength = length
            }
            guard let length = pendingLength else { break }
            let total = 4 + length
            guard buffer.count >= total else { break }
            let frameBytes = Data(buffer[4..<total])
            buffer.removeFirst(total)
            pendingLength = nil
            let frame = try accept(
                E2EEChannel.openFrame(frameBytes, sid: sid, key: key, index: index)
            )
            frames.append(frame)
            if ended {
                if !buffer.isEmpty || pendingLength != nil {
                    throw E2EEChannel.badFrame("trailing bytes after end frame")
                }
                break
            }
        }
        return frames
    }

    /// 流式：逐字节喂入；只在解出完整帧时返回。
    mutating func consume(byte: UInt8) throws -> E2EEFrame? {
        if ended {
            throw E2EEChannel.badFrame("trailing bytes after end frame")
        }
        buffer.append(byte)
        if pendingLength == nil {
            guard buffer.count >= 4 else { return nil }
            let length = E2EEFrameStreamDecoder.readLength(buffer)
            guard length >= 12 + 16, length <= E2EEChannel.maxFrameLength else {
                throw E2EEChannel.badFrame("invalid frame length")
            }
            pendingLength = length
        }
        guard let length = pendingLength, buffer.count >= 4 + length else { return nil }
        let frameBytes = Data(buffer[4..<(4 + length)])
        buffer.removeAll(keepingCapacity: true)
        pendingLength = nil
        return try accept(
            E2EEChannel.openFrame(frameBytes, sid: sid, key: key, index: index)
        )
    }

    /// 结束校验：未消费完的残余字节/缺失 head 一律视为篡改或截断。
    mutating func finish(requireEnd: Bool) throws {
        guard buffer.isEmpty, pendingLength == nil else {
            throw E2EEChannel.badFrame("truncated frame stream")
        }
        guard sawHead else {
            throw E2EEChannel.badFrame("missing head frame")
        }
        if requireEnd && !ended {
            throw E2EEChannel.badFrame("missing end frame")
        }
    }

    private mutating func accept(_ frame: E2EEFrame) throws -> E2EEFrame {
        switch frame.kind {
        case .head:
            guard !sawHead else { throw E2EEChannel.badFrame("duplicate head frame") }
            sawHead = true
        case .data:
            guard sawHead, !ended else { throw E2EEChannel.badFrame("data frame out of order") }
        case .end:
            guard sawHead, !ended else { throw E2EEChannel.badFrame("end frame out of order") }
            ended = true
        }
        index += 1
        return frame
    }

    private static func readLength(_ buffer: [UInt8]) -> Int {
        (Int(buffer[0]) << 24) | (Int(buffer[1]) << 16) | (Int(buffer[2]) << 8) | Int(buffer[3])
    }
}

// MARK: - Channel

/// E2EE 通道：持有 pinned 公钥与当前会话（sid、k1/k2），串行化握手并负责
/// 请求信封加密 / 响应帧流解密。
///
/// 并发语义：`session()` 单飞（single-flight），多个并发调用共享同一次握手；
/// 只有 `e2ee_session_expired` 会触发重新握手并重试一次（由 APIClient 驱动）。
public actor E2EEChannel {
    public struct Session: Sendable {
        let sid: String
        /// client→server
        let sendKey: Data
        /// server→client
        let receiveKey: Data
    }

    struct RPCRequestContext: Sendable {
        let request: URLRequest
        let sid: String
        let receiveKey: Data
    }

    struct DecodedResponse: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    static let requestAADPrefix = "pi-eink-e2ee/v1 request:"
    static let responseAADPrefix = "pi-eink-e2ee/v1 response:"
    static let maxFrameLength = 1024 * 1024

    private let apiBase: URL
    private let configuration: E2EEConfiguration
    private let urlSession: URLSession
    private var activeSession: Session?
    private var inFlightHandshake: Task<Session, Error>?
    private var handshakeToken: UUID?

    public init(
        baseURL: URL,
        configuration: E2EEConfiguration,
        urlSession: URLSession = .shared
    ) {
        self.apiBase = APIClient.normalizeBaseURL(baseURL)
        self.configuration = configuration
        self.urlSession = urlSession
    }

    // MARK: Session lifecycle

    /// 返回当前会话；没有会话（或并发首次调用）时共享同一次 Noise NK 握手。
    func session() async throws -> Session {
        if let activeSession { return activeSession }
        if let inFlightHandshake {
            return try await inFlightHandshake.value
        }
        let base = apiBase
        let config = configuration
        let session = urlSession
        let token = UUID()
        handshakeToken = token
        let task = Task<Session, Error> { [self] in
            do {
                let established = try await E2EEChannel.performHandshake(
                    baseURL: base,
                    configuration: config,
                    urlSession: session
                )
                self.storeSession(established, token: token)
                return established
            } catch {
                self.clearHandshake(token: token)
                throw error
            }
        }
        inFlightHandshake = task
        return try await task.value
    }

    /// 清除当前会话（可选按 sid 精确清理，避免误删并发建立的新会话）。
    func invalidateSession(sid: String? = nil) {
        if let sid, let current = activeSession, current.sid != sid {
            return
        }
        activeSession = nil
    }

    private func storeSession(_ session: Session, token: UUID) {
        guard handshakeToken == token else { return }
        activeSession = session
        inFlightHandshake = nil
        handshakeToken = nil
    }

    private func clearHandshake(token: UUID) {
        guard handshakeToken == token else { return }
        inFlightHandshake = nil
        handshakeToken = nil
    }

    // MARK: Handshake

    private static func performHandshake(
        baseURL: URL,
        configuration: E2EEConfiguration,
        urlSession: URLSession
    ) async throws -> Session {
        let url = baseURL.appendingPathComponent("e2ee").appendingPathComponent("handshake")
        var noise: NoiseNK
        do {
            noise = try NoiseNK(remoteStatic: configuration.pinnedPublicKey, prologue: configuration.prologue)
        } catch {
            throw E2EEError(
                code: E2EEError.Code.invalidConfiguration,
                message: "invalid E2EE pinned key or prologue"
            )
        }
        let payload = HandshakePayload(
            v: 1,
            ts: Int(Date().timeIntervalSince1970),
            rid: NoiseNK.randomHex32()
        )
        let payloadData: Data
        do {
            payloadData = try JSONEncoder().encode(payload)
        } catch {
            throw E2EEError(code: E2EEError.Code.handshakeFailed, message: "failed to encode handshake payload")
        }
        let message1: Data
        do {
            message1 = try noise.writeMessage1(payload: payloadData)
        } catch {
            throw E2EEError(code: E2EEError.Code.handshakeFailed, message: "failed to create handshake message")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.httpBody = message1

        let result: (Data, URLResponse)
        do {
            result = try await urlSession.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw E2EEError(
                code: E2EEError.Code.transport,
                message: "E2EE handshake transport failed: \(error.localizedDescription)"
            )
        }
        let data = result.0
        guard let http = result.1 as? HTTPURLResponse else {
            throw E2EEError(code: E2EEError.Code.handshakeFailed, message: "E2EE handshake response is not HTTP")
        }
        guard http.statusCode == 200 else {
            let serverCode = E2EEChannel.errorCode(in: data)
            if http.statusCode == 404 {
                throw E2EEError(
                    code: E2EEError.Code.notEnabled,
                    message: "E2EE is not available on this server",
                    statusCode: 404,
                    serverCode: serverCode
                )
            }
            if http.statusCode == 503, serverCode == "e2ee_unavailable" {
                throw E2EEError(
                    code: E2EEError.Code.notEnabled,
                    message: "E2EE is disabled on this server",
                    statusCode: 503,
                    serverCode: serverCode
                )
            }
            throw E2EEError(
                code: E2EEError.Code.handshakeFailed,
                message: serverCode ?? "E2EE handshake failed",
                statusCode: http.statusCode,
                serverCode: serverCode
            )
        }
        guard let sid = http.value(forHTTPHeaderField: "X-Pi-E2EE-Session"),
              E2EEChannel.isLowerHex(sid, length: 32)
        else {
            throw E2EEError(
                code: E2EEError.Code.handshakeFailed,
                message: "E2EE handshake response is missing a valid session id"
            )
        }
        guard data.count <= NoiseNK.maxMessageLength else {
            throw E2EEError(code: E2EEError.Code.handshakeFailed, message: "E2EE handshake response too large")
        }
        let ackData: Data
        do {
            ackData = try noise.readMessage2(data)
        } catch {
            // pinned 公钥无法验证服务端应答：pin 不匹配或握手被篡改
            throw E2EEError(
                code: E2EEError.Code.pinMismatch,
                message: "E2EE handshake key mismatch or corrupted response"
            )
        }
        guard let ack = try? JSONDecoder().decode(HandshakeAck.self, from: ackData),
              ack.v == 1, ack.ok
        else {
            throw E2EEError(code: E2EEError.Code.handshakeFailed, message: "E2EE handshake acknowledgement invalid")
        }
        let keys = noise.split()
        return Session(sid: sid, sendKey: keys.k1, receiveKey: keys.k2)
    }

    // MARK: RPC request / response

    /// 构造下一条加密 RPC 请求（确保已有会话；每次随机 rid/ts/nonce）。
    func makeRPCRequest(
        method: String,
        path: String,
        headers: [String: String],
        body: Data,
        timeout: TimeInterval? = nil
    ) async throws -> RPCRequestContext {
        let session = try await session()
        return try makeRPCRequest(
            method: method,
            path: path,
            headers: headers,
            body: body,
            session: session,
            timeout: timeout
        )
    }

    private func makeRPCRequest(
        method: String,
        path: String,
        headers: [String: String],
        body: Data,
        session: Session,
        timeout: TimeInterval?
    ) throws -> RPCRequestContext {
        let envelope = E2EERequestEnvelope(
            v: 1,
            ts: Int(Date().timeIntervalSince1970),
            rid: NoiseNK.randomHex32(),
            method: method.uppercased(),
            path: path,
            headers: headers,
            body: body.base64EncodedString()
        )
        let plaintext: Data
        do {
            plaintext = try JSONEncoder().encode(envelope)
        } catch {
            throw E2EEError(code: E2EEError.Code.invalidEnvelope, message: "failed to encode E2EE envelope")
        }
        let nonce = NoiseNK.randomBytes(12)
        let aad = Data((E2EEChannel.requestAADPrefix + session.sid).utf8)
        let ciphertext: Data
        do {
            ciphertext = try NoiseNK.seal(
                key: session.sendKey,
                nonce: nonce,
                plaintext: plaintext,
                aad: aad
            )
        } catch {
            throw E2EEError(code: E2EEError.Code.invalidEnvelope, message: "failed to seal E2EE request")
        }
        var request = URLRequest(url: rpcURL)
        request.httpMethod = "POST"
        if let timeout {
            request.timeoutInterval = timeout
        }
        request.setValue(session.sid, forHTTPHeaderField: "X-Pi-E2EE-Session")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.httpBody = nonce + ciphertext
        return RPCRequestContext(request: request, sid: session.sid, receiveKey: session.receiveKey)
    }

    /// 非流式响应：完整解密 head + data + end。
    func decodeResponse(sid: String, key: Data, data: Data) throws -> DecodedResponse {
        var decoder = E2EEFrameStreamDecoder(sid: sid, key: key)
        let frames = try decoder.append(data)
        try decoder.finish(requireEnd: true)
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        for frame in frames {
            switch frame.kind {
            case .head:
                status = frame.status ?? 200
                headers = frame.headers
            case .data:
                body.append(frame.data)
            case .end:
                break
            }
        }
        return DecodedResponse(status: status, headers: headers, body: body)
    }

    /// 供 SSE 流式消费创建的增量帧解码器。
    nonisolated func makeFrameDecoder(sid: String, key: Data) -> E2EEFrameStreamDecoder {
        E2EEFrameStreamDecoder(sid: sid, key: key)
    }

    // MARK: Frame / helpers

    static func openFrame(_ frame: Data, sid: String, key: Data, index: Int) throws -> E2EEFrame {
        guard frame.count >= 12 + 16, frame.count <= maxFrameLength else {
            throw badFrame("invalid frame size")
        }
        let nonce = Data(frame.prefix(12))
        let ciphertext = Data(frame.dropFirst(12))
        let aad = Data((responseAADPrefix + sid + ":" + String(index)).utf8)
        let plaintext: Data
        do {
            plaintext = try NoiseNK.open(key: key, nonce: nonce, ciphertext: ciphertext, aad: aad)
        } catch {
            throw badFrame("frame authentication failed")
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: plaintext)
        } catch {
            throw badFrame("frame is not JSON")
        }
        guard let dict = object as? [String: Any] else {
            throw badFrame("frame is not an object")
        }
        guard let version = dict["v"] as? Int, version == 1 else {
            throw badFrame("unsupported frame version")
        }
        guard let kindRaw = dict["kind"] as? String, let kind = E2EEFrame.Kind(rawValue: kindRaw) else {
            throw badFrame("unknown frame kind")
        }
        switch kind {
        case .head:
            guard index == 0 else { throw badFrame("duplicate or misplaced head frame") }
            guard let status = dict["status"] as? Int, (100...599).contains(status) else {
                throw badFrame("invalid head status")
            }
            var headers: [String: String] = [:]
            if let rawHeaders = dict["headers"] {
                guard let headerDict = rawHeaders as? [String: Any] else {
                    throw badFrame("invalid head headers")
                }
                for (name, value) in headerDict {
                    guard let string = value as? String else {
                        throw badFrame("invalid head header value")
                    }
                    headers[name] = string
                }
            }
            return E2EEFrame(kind: .head, status: status, headers: headers, data: Data())
        case .data:
            guard index > 0 else { throw badFrame("data frame before head") }
            guard let encoded = dict["b64"] as? String else {
                throw badFrame("missing data frame payload")
            }
            let bytes: Data
            if encoded.isEmpty {
                bytes = Data()
            } else if let decoded = Data(base64Encoded: encoded) {
                bytes = decoded
            } else {
                throw badFrame("invalid data frame base64")
            }
            return E2EEFrame(kind: .data, status: nil, headers: [:], data: bytes)
        case .end:
            guard index > 0 else { throw badFrame("end frame before head") }
            return E2EEFrame(kind: .end, status: nil, headers: [:], data: Data())
        }
    }

    static func badFrame(_ message: String) -> E2EEError {
        E2EEError(code: E2EEError.Code.badFrame, message: message)
    }

    /// 外层明文错误 JSON 的 `error` 字段。
    static func errorCode(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object["error"] as? String
    }

    static func isLowerHex(_ text: String, length: Int) -> Bool {
        guard text.count == length else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 97 && scalar.value <= 102)
        }
    }

    private var rpcURL: URL {
        apiBase.appendingPathComponent("e2ee").appendingPathComponent("rpc")
    }
}

// MARK: - Private wire payloads

private struct HandshakePayload: Encodable {
    let v: Int
    let ts: Int
    let rid: String
}

private struct HandshakeAck: Decodable {
    let v: Int
    let ok: Bool
}

private struct E2EERequestEnvelope: Encodable {
    let v: Int
    let ts: Int
    let rid: String
    let method: String
    let path: String
    let headers: [String: String]
    let body: String
}
