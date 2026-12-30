import CryptoKit
import Foundation

/// `Noise_NK_25519_ChaChaPoly_SHA256` 握手状态机（Noise Protocol Framework rev 34）。
///
/// 契约：`docs/E2EE.md` §2；wire 格式参考服务端 `viewer/e2ee.py`。
/// NK pattern（含 pre-message `<- s`）：
/// ```
/// <- s
/// ...
/// -> e, es
/// <- e, ee
/// ```
/// initiator（App）只 pin responder 静态公钥，无客户端静态密钥。该类型为 PiKit 内部
/// 实现细节：`E2EEChannel` 使用；测试用 `@testable` 直接验证官方向量与 responder 侧构造。
struct NoiseNK {
    static let protocolName = "Noise_NK_25519_ChaChaPoly_SHA256"
    static let defaultPrologue = Data("pi-eink-e2ee/v1".utf8)
    static let maxMessageLength = 65_535

    struct Error: Swift.Error, Equatable, LocalizedError, CustomStringConvertible {
        let message: String

        var errorDescription: String? { message }
        var description: String { "noise: \(message)" }
    }

    private var h: Data
    private var ck: Data
    private var k: Data?
    private var n: UInt64 = 0
    private var ephemeralPrivate: Data?
    private var remoteEphemeral: Data?
    private let remoteStatic: Data

    /// - Parameters:
    ///   - remoteStatic: responder 静态公钥（X25519 raw 32 字节，来自配对码或用户确认后 pin）。
    ///   - prologue: Noise prologue；契约默认 `pi-eink-e2ee/v1`，官方向量可参数化覆盖。
    init(remoteStatic: Data, prologue: Data = NoiseNK.defaultPrologue) throws {
        guard remoteStatic.count == 32 else {
            throw Error(message: "remote static key must be 32 bytes")
        }
        self.remoteStatic = remoteStatic
        var initial = Data(NoiseNK.protocolName.utf8)
        if initial.count <= 32 {
            if initial.count < 32 {
                initial.append(Data(count: 32 - initial.count))
            }
        } else {
            initial = NoiseNK.sha256(initial)
        }
        self.h = initial
        self.ck = initial
        self.k = nil
        self.mixHash(prologue)
        // pre-message `<- s`：responder 静态公钥在初始化时混入 h
        self.mixHash(remoteStatic)
    }

    // MARK: - Handshake (initiator side)

    /// initiator `-> e, es`：输出 `e.pub || AEAD(payload)`。
    mutating func writeMessage1(payload: Data, ephemeral: Data? = nil) throws -> Data {
        guard payload.count <= NoiseNK.maxMessageLength - 48 else {
            throw Error(message: "handshake payload too large")
        }
        let ePrivRaw = ephemeral ?? NoiseNK.randomBytes(32)
        let ePublic = try NoiseNK.derivePublicKey(fromPrivate: ePrivRaw)
        mixHash(ePublic)
        let shared = try NoiseNK.dh(privateKey: ePrivRaw, publicKey: remoteStatic)
        try mixKey(shared)
        let ciphertext = try encryptAndHash(payload)
        ephemeralPrivate = ePrivRaw
        return ePublic + ciphertext
    }

    /// initiator 读 `<- e, ee`。
    mutating func readMessage2(_ message: Data) throws -> Data {
        guard let ePriv = ephemeralPrivate else {
            throw Error(message: "message1 not written yet")
        }
        try NoiseNK.validateHandshakeMessage(message, minimum: 48)
        let ePublic = Data(message.prefix(32))
        let ciphertext = Data(message.dropFirst(32))
        mixHash(ePublic)
        let shared = try NoiseNK.dh(privateKey: ePriv, publicKey: ePublic)
        try mixKey(shared)
        return try decryptAndHash(ciphertext)
    }

    // MARK: - Handshake (responder side, 仅测试/互通验证需要)

    /// responder 读 `-> e, es`。
    mutating func readMessage1(_ message: Data, localStatic: Data) throws -> Data {
        try NoiseNK.validateHandshakeMessage(message, minimum: 48)
        let ePublic = Data(message.prefix(32))
        let ciphertext = Data(message.dropFirst(32))
        mixHash(ePublic)
        let shared = try NoiseNK.dh(privateKey: localStatic, publicKey: ePublic)
        try mixKey(shared)
        let plaintext = try decryptAndHash(ciphertext)
        remoteEphemeral = ePublic
        return plaintext
    }

    /// responder `<- e, ee`：输出 `e.pub || AEAD(payload)`。
    mutating func writeMessage2(localStatic: Data, payload: Data, ephemeral: Data? = nil) throws -> Data {
        guard let remoteE = remoteEphemeral else {
            throw Error(message: "message1 not read yet")
        }
        guard localStatic.count == 32 else {
            throw Error(message: "local static key must be 32 bytes")
        }
        guard payload.count <= NoiseNK.maxMessageLength - 48 else {
            throw Error(message: "handshake payload too large")
        }
        let ePrivRaw = ephemeral ?? NoiseNK.randomBytes(32)
        let ePublic = try NoiseNK.derivePublicKey(fromPrivate: ePrivRaw)
        mixHash(ePublic)
        let shared = try NoiseNK.dh(privateKey: ePrivRaw, publicKey: remoteE)
        try mixKey(shared)
        let ciphertext = try encryptAndHash(payload)
        ephemeralPrivate = ePrivRaw
        return ePublic + ciphertext
    }

    /// split：`k1` = initiator→responder，`k2` = responder→initiator。
    func split() -> (k1: Data, k2: Data) {
        NoiseNK.hkdf2(chainingKey: ck, ikm: Data())
    }

    // MARK: - Symmetric state

    private mutating func mixHash(_ data: Data) {
        h = NoiseNK.sha256(h + data)
    }

    private mutating func mixKey(_ ikm: Data) throws {
        let derived = NoiseNK.hkdf2(chainingKey: ck, ikm: ikm)
        ck = derived.0
        k = derived.1
        n = 0
    }

    private mutating func encryptAndHash(_ plaintext: Data) throws -> Data {
        guard let key = k else { throw Error(message: "missing cipher key") }
        let ciphertext: Data
        do {
            ciphertext = try NoiseNK.seal(
                key: key,
                nonce: NoiseNK.noiseNonce(counter: n),
                plaintext: plaintext,
                aad: h
            )
        } catch {
            throw Error(message: "encrypt failed")
        }
        n += 1
        mixHash(ciphertext)
        return ciphertext
    }

    private mutating func decryptAndHash(_ ciphertext: Data) throws -> Data {
        guard let key = k else { throw Error(message: "missing cipher key") }
        let plaintext: Data
        do {
            plaintext = try NoiseNK.open(
                key: key,
                nonce: NoiseNK.noiseNonce(counter: n),
                ciphertext: ciphertext,
                aad: h
            )
        } catch {
            throw Error(message: "decrypt failed")
        }
        n += 1
        mixHash(ciphertext)
        return plaintext
    }

    private static func validateHandshakeMessage(_ message: Data, minimum: Int) throws {
        guard message.count <= maxMessageLength else {
            throw Error(message: "handshake message too large")
        }
        guard message.count >= minimum else {
            throw Error(message: "handshake message too short")
        }
    }

    // MARK: - Primitives (internal，供 E2EEChannel 与 @testable 测试复用)

    /// Noise §5.1 nonce：4 字节零 || 8 字节小端计数器。
    static func noiseNonce(counter: UInt64) -> Data {
        var bytes = [UInt8](repeating: 0, count: 4)
        var little = counter.littleEndian
        withUnsafeBytes(of: &little) { raw in
            bytes.append(contentsOf: raw)
        }
        return Data(bytes)
    }

    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    static func hmac(key: Data, data: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    /// Noise §4.3 的 HKDF-SHA256 两输出构造：
    /// `temp = HMAC(ck, ikm); o1 = HMAC(temp, 0x01); o2 = HMAC(temp, o1 || 0x02)`。
    static func hkdf2(chainingKey: Data, ikm: Data) -> (Data, Data) {
        let temp = hmac(key: chainingKey, data: ikm)
        let out1 = hmac(key: temp, data: Data([0x01]))
        let out2 = hmac(key: temp, data: out1 + Data([0x02]))
        return (out1, out2)
    }

    /// ChaCha20-Poly1305 加密，返回 `ciphertext || tag`（不含 nonce）。
    static func seal(key: Data, nonce: Data, plaintext: Data, aad: Data) throws -> Data {
        guard key.count == 32, nonce.count == 12 else {
            throw Error(message: "invalid key or nonce size")
        }
        let chachaNonce: ChaChaPoly.Nonce
        do {
            chachaNonce = try ChaChaPoly.Nonce(data: nonce)
        } catch {
            throw Error(message: "invalid nonce")
        }
        let box: ChaChaPoly.SealedBox
        do {
            box = try ChaChaPoly.seal(
                plaintext,
                using: SymmetricKey(data: key),
                nonce: chachaNonce,
                authenticating: aad
            )
        } catch {
            throw Error(message: "seal failed")
        }
        return Data(box.ciphertext) + Data(box.tag)
    }

    /// ChaCha20-Poly1305 解密 `ciphertext || tag`。
    static func open(key: Data, nonce: Data, ciphertext: Data, aad: Data) throws -> Data {
        guard key.count == 32, nonce.count == 12, ciphertext.count >= 16 else {
            throw Error(message: "invalid ciphertext")
        }
        let chachaNonce: ChaChaPoly.Nonce
        do {
            chachaNonce = try ChaChaPoly.Nonce(data: nonce)
        } catch {
            throw Error(message: "invalid nonce")
        }
        let body = Data(ciphertext.prefix(ciphertext.count - 16))
        let tag = Data(ciphertext.suffix(16))
        let box: ChaChaPoly.SealedBox
        do {
            box = try ChaChaPoly.SealedBox(nonce: chachaNonce, ciphertext: body, tag: tag)
            return try ChaChaPoly.open(box, using: SymmetricKey(data: key), authenticating: aad)
        } catch {
            throw Error(message: "decrypt failed")
        }
    }

    static func derivePublicKey(fromPrivate raw: Data) throws -> Data {
        guard raw.count == 32 else { throw Error(message: "invalid private key size") }
        let key: Curve25519.KeyAgreement.PrivateKey
        do {
            key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw)
        } catch {
            throw Error(message: "invalid private key")
        }
        return key.publicKey.rawRepresentation
    }

    /// X25519 ECDH；拒绝全零共享密钥（低阶点）。
    static func dh(privateKey rawPrivate: Data, publicKey rawPublic: Data) throws -> Data {
        guard rawPrivate.count == 32, rawPublic.count == 32 else {
            throw Error(message: "invalid key size")
        }
        let privateKey: Curve25519.KeyAgreement.PrivateKey
        let publicKey: Curve25519.KeyAgreement.PublicKey
        do {
            privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: rawPrivate)
            publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: rawPublic)
        } catch {
            throw Error(message: "invalid key")
        }
        let shared: SharedSecret
        do {
            shared = try privateKey.sharedSecretFromKeyAgreement(with: publicKey)
        } catch {
            // CryptoKit 对低阶/非法公钥可能直接抛错
            throw Error(message: "key agreement failed")
        }
        let raw = shared.withUnsafeBytes { Data($0) }
        guard raw.count == 32, !raw.allSatisfy({ $0 == 0 }) else {
            throw Error(message: "low order public key")
        }
        return raw
    }

    /// 系统安全随机字节（nonce / rid / 临时私钥）。
    static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: count)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: 0...255, using: &generator)
        }
        return Data(bytes)
    }

    /// 32 位小写 hex 随机串（16 字节）。
    static func randomHex32() -> String {
        randomBytes(16).map { String(format: "%02x", $0) }.joined()
    }
}
