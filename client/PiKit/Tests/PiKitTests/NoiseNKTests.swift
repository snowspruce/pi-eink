import XCTest
@testable import PiKit

/// 官方向量：`viewer/testdata/noise_nk_vector.json`
/// （cacophony / noise-c 的 `Noise_NK_25519_ChaChaPoly_SHA256`）。
private enum NoiseVector {
    static let initPrologue = "4a6f686e2047616c74" // "John Galt"
    static let initEphemeral = "893e28b9dc6ca8d611ab664754b8ceb7bac5117349a4439a6b0569da977c464a"
    static let initRemoteStatic = "31e0303fd6418d2f8c0e78b91f22e8caed0fbe48656dcf4767e4834f701b8f62"
    static let respPrologue = "4a6f686e2047616c74"
    static let respStatic = "4a3acbfdb163dec651dfa3194dece676d437029c62a408b4c5ea9114246e4893"
    static let respEphemeral = "bbdb4cdbd309f1a1f2e1456967fe288cadd6f712d65dc7b7793d5e63da6b375b"

    static let msg0Payload = "4c756477696720766f6e204d69736573"
    static let msg0Cipher = "ca35def5ae56cec33dc2036731ab14896bc4c75dbb07a61f879f8e3afa4c79448134d00711fdb390a0d178fa008f6d47d2891e5ea18ae136c3b4c23ac384efb0"
    static let msg1Payload = "4d757272617920526f746862617264"
    static let msg1Cipher = "95ebc60d2b1fa672c1f46a8aa265ef51bfe38e7ccb39ec5be34069f1448088438ea16e3701bc0d77744f117bee22451c9afa7f4cdbbcff00c04a8ee0913c88"
    static let msg2Payload = "462e20412e20486179656b"
    static let msg2Cipher = "a62de29ce27cb80245d440d986ed816c156e9d757d7008df2198b0"
    static let msg3Payload = "4361726c204d656e676572"
    static let msg3Cipher = "174a35f11c689f4530d7208618e0564ae12f2f50ba8eb4df5382ff"
    static let msg4Payload = "4a65616e2d426170746973746520536179"
    static let msg4Cipher = "337e475ebb8eae60f91974c4e455a5af38d1d8628d1803b160d60442874b0a1777"
    static let msg5Payload = "457567656e2042f6686d20766f6e2042617765726b"
    static let msg5Cipher = "047e80e060b7bb08b53c5a23dfe9920cae135b9d1dc6302fc475003062723700366346ac9d"
}

private func hexData(_ hex: String) -> Data {
    var data = Data(capacity: hex.count / 2)
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        guard let byte = UInt8(hex[index..<next], radix: 16) else {
            fatalError("invalid hex: \(hex)")
        }
        data.append(byte)
        index = next
    }
    return data
}

final class NoiseNKTests: XCTestCase {
    func testGoldenVectorByteExact() throws {
        let remoteStatic = hexData(NoiseVector.initRemoteStatic)
        XCTAssertEqual(
            try NoiseNK.derivePublicKey(fromPrivate: hexData(NoiseVector.respStatic)),
            remoteStatic
        )

        // initiator -> e, es
        var initiator = try NoiseNK(
            remoteStatic: remoteStatic,
            prologue: hexData(NoiseVector.initPrologue)
        )
        let msg1 = try initiator.writeMessage1(
            payload: hexData(NoiseVector.msg0Payload),
            ephemeral: hexData(NoiseVector.initEphemeral)
        )
        XCTAssertEqual(msg1, hexData(NoiseVector.msg0Cipher))

        // responder read msg1 / write msg2
        var responder = try NoiseNK(
            remoteStatic: remoteStatic,
            prologue: hexData(NoiseVector.respPrologue)
        )
        let plain1 = try responder.readMessage1(
            hexData(NoiseVector.msg0Cipher),
            localStatic: hexData(NoiseVector.respStatic)
        )
        XCTAssertEqual(plain1, hexData(NoiseVector.msg0Payload))

        let msg2 = try responder.writeMessage2(
            localStatic: hexData(NoiseVector.respStatic),
            payload: hexData(NoiseVector.msg1Payload),
            ephemeral: hexData(NoiseVector.respEphemeral)
        )
        XCTAssertEqual(msg2, hexData(NoiseVector.msg1Cipher))

        // initiator read msg2
        let plain2 = try initiator.readMessage2(hexData(NoiseVector.msg1Cipher))
        XCTAssertEqual(plain2, hexData(NoiseVector.msg1Payload))

        // split 后 4 条传输消息：msg2(k1,0) msg3(k2,0) msg4(k1,1) msg5(k2,1)
        let initiatorKeys = initiator.split()
        let responderKeys = responder.split()
        XCTAssertEqual(initiatorKeys.k1, responderKeys.k1)
        XCTAssertEqual(initiatorKeys.k2, responderKeys.k2)
        XCTAssertNotEqual(initiatorKeys.k1, initiatorKeys.k2)

        let transportCases: [(Int, Data, String, String, UInt64)] = [
            (2, initiatorKeys.k1, NoiseVector.msg2Payload, NoiseVector.msg2Cipher, 0),
            (3, initiatorKeys.k2, NoiseVector.msg3Payload, NoiseVector.msg3Cipher, 0),
            (4, initiatorKeys.k1, NoiseVector.msg4Payload, NoiseVector.msg4Cipher, 1),
            (5, initiatorKeys.k2, NoiseVector.msg5Payload, NoiseVector.msg5Cipher, 1),
        ]
        for (index, key, payloadHex, cipherHex, counter) in transportCases {
            let nonce = NoiseNK.noiseNonce(counter: counter)
            let sealed = try NoiseNK.seal(
                key: key,
                nonce: nonce,
                plaintext: hexData(payloadHex),
                aad: Data()
            )
            XCTAssertEqual(sealed, hexData(cipherHex), "transport message \(index)")
        }
    }

    func testDefaultPrologueMatchesContract() throws {
        XCTAssertEqual(NoiseNK.defaultPrologue, Data("pi-eink-e2ee/v1".utf8))
        XCTAssertEqual(NoiseNK.noiseNonce(counter: 0), Data([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
        XCTAssertEqual(
            NoiseNK.noiseNonce(counter: 1),
            Data([0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0])
        )

        let serverPrivate = NoiseNK.randomBytes(32)
        let serverPublic = try NoiseNK.derivePublicKey(fromPrivate: serverPrivate)
        let ephemeral = NoiseNK.randomBytes(32)
        var defaulted = try NoiseNK(remoteStatic: serverPublic)
        var explicit = try NoiseNK(remoteStatic: serverPublic, prologue: Data("pi-eink-e2ee/v1".utf8))
        let first = try defaulted.writeMessage1(payload: Data("hi".utf8), ephemeral: ephemeral)
        let second = try explicit.writeMessage1(payload: Data("hi".utf8), ephemeral: ephemeral)
        XCTAssertEqual(first, second)
    }

    func testHandshakeRoundtripAndSplitKeys() throws {
        let serverPrivate = NoiseNK.randomBytes(32)
        let serverPublic = try NoiseNK.derivePublicKey(fromPrivate: serverPrivate)
        var initiator = try NoiseNK(remoteStatic: serverPublic)
        var responder = try NoiseNK(remoteStatic: serverPublic)

        let requestPayload = try JSONSerialization.data(withJSONObject: ["v": 1])
        let msg1 = try initiator.writeMessage1(payload: requestPayload)
        XCTAssertEqual(msg1.count, 32 + requestPayload.count + 16)
        XCTAssertEqual(try responder.readMessage1(msg1, localStatic: serverPrivate), requestPayload)

        let ackPayload = Data(#"{"v":1,"ok":true}"#.utf8)
        let msg2 = try responder.writeMessage2(localStatic: serverPrivate, payload: ackPayload)
        XCTAssertEqual(msg2.count, 32 + ackPayload.count + 16)
        XCTAssertEqual(try initiator.readMessage2(msg2), ackPayload)

        let initiatorKeys = initiator.split()
        let responderKeys = responder.split()
        XCTAssertEqual(initiatorKeys.k1, responderKeys.k1)
        XCTAssertEqual(initiatorKeys.k2, responderKeys.k2)
        XCTAssertNotEqual(initiatorKeys.k1, initiatorKeys.k2)
    }

    func testWrongPrologueStaticKeyAndTamperingFail() throws {
        let serverPrivate = NoiseNK.randomBytes(32)
        let serverPublic = try NoiseNK.derivePublicKey(fromPrivate: serverPrivate)

        // 错误 prologue：server 用默认 prologue 读客户端用其它 prologue 写的 msg1 必须失败
        var otherPrologue = try NoiseNK(remoteStatic: serverPublic, prologue: Data("other/v1".utf8))
        let msg1Other = try otherPrologue.writeMessage1(payload: Data("payload".utf8))
        var goodResponder = try NoiseNK(remoteStatic: serverPublic)
        XCTAssertThrowsError(try goodResponder.readMessage1(msg1Other, localStatic: serverPrivate))

        // 错误静态公钥（pin 错误）：msg1 无法被真实服务端解密
        let wrongPublic = try NoiseNK.derivePublicKey(fromPrivate: NoiseNK.randomBytes(32))
        var badPinned = try NoiseNK(remoteStatic: wrongPublic)
        let msg1BadPin = try badPinned.writeMessage1(payload: Data("payload".utf8))
        var correctResponder = try NoiseNK(remoteStatic: serverPublic)
        XCTAssertThrowsError(try correctResponder.readMessage1(msg1BadPin, localStatic: serverPrivate))

        // 篡改 msg1（密文位翻转）
        var initiator = try NoiseNK(remoteStatic: serverPublic)
        var msg1 = try initiator.writeMessage1(payload: Data("payload".utf8))
        msg1[40] ^= 0x01
        var responder = try NoiseNK(remoteStatic: serverPublic)
        XCTAssertThrowsError(try responder.readMessage1(msg1, localStatic: serverPrivate))

        // 篡改 msg2
        var goodInitiator = try NoiseNK(remoteStatic: serverPublic)
        let freshMsg1 = try goodInitiator.writeMessage1(payload: Data("payload".utf8))
        var responder2 = try NoiseNK(remoteStatic: serverPublic)
        _ = try responder2.readMessage1(freshMsg1, localStatic: serverPrivate)
        var msg2 = try responder2.writeMessage2(localStatic: serverPrivate, payload: Data("ack".utf8))
        msg2[msg2.count - 1] ^= 0x01
        XCTAssertThrowsError(try goodInitiator.readMessage2(msg2))

        // 错误 prologue 的 initiator 读正确 responder 的 msg2 也会失败
        var wrongPrologueInitiator = try NoiseNK(remoteStatic: serverPublic, prologue: Data("other/v1".utf8))
        let msg1Wrong = try wrongPrologueInitiator.writeMessage1(payload: Data("payload".utf8))
        var responder3 = try NoiseNK(remoteStatic: serverPublic)
        XCTAssertThrowsError(try responder3.readMessage1(msg1Wrong, localStatic: serverPrivate))
    }

    func testRejectsLowOrderPublicKeysAndZeroDH() throws {
        // 全零远端静态公钥（低阶点）：DH 输出全零，必须拒绝
        var zeroStaticInitiator = try NoiseNK(remoteStatic: Data(count: 32))
        XCTAssertThrowsError(try zeroStaticInitiator.writeMessage1(payload: Data("payload".utf8)))

        // responder 读到全零临时公钥：DH 全零，必须拒绝
        let serverPrivate = NoiseNK.randomBytes(32)
        let serverPublic = try NoiseNK.derivePublicKey(fromPrivate: serverPrivate)
        var responder = try NoiseNK(remoteStatic: serverPublic)
        let lowOrderMessage = Data(count: 32 + 16) // e.pub = 32 个零 + 占位密文
        XCTAssertThrowsError(try responder.readMessage1(lowOrderMessage, localStatic: serverPrivate))

        // 拒绝 31/33 字节的远端静态公钥
        XCTAssertThrowsError(try NoiseNK(remoteStatic: Data(count: 31)))
        XCTAssertThrowsError(try NoiseNK(remoteStatic: Data(count: 33)))
    }

    func testRejectsOversizedAndTruncatedHandshakeMessages() throws {
        let serverPrivate = NoiseNK.randomBytes(32)
        let serverPublic = try NoiseNK.derivePublicKey(fromPrivate: serverPrivate)

        var responder = try NoiseNK(remoteStatic: serverPublic)
        let oversized = Data(repeating: 0x41, count: 65_536)
        XCTAssertThrowsError(try responder.readMessage1(oversized, localStatic: serverPrivate))
        let truncated = Data(repeating: 0x41, count: 47)
        XCTAssertThrowsError(try responder.readMessage1(truncated, localStatic: serverPrivate))

        var initiator = try NoiseNK(remoteStatic: serverPublic)
        XCTAssertThrowsError(try initiator.writeMessage1(payload: Data(count: 65_535 - 48 + 1)))
        _ = try initiator.writeMessage1(payload: Data("ok".utf8))
        XCTAssertThrowsError(try initiator.readMessage2(oversized))
        XCTAssertThrowsError(try initiator.readMessage2(truncated))
    }

    func testTransportSealBindsAADNonceAndKey() throws {
        let key = NoiseNK.randomBytes(32)
        let otherKey = NoiseNK.randomBytes(32)
        let nonce = NoiseNK.randomBytes(12)
        let aad = Data("pi-eink-e2ee/v1 request:abc".utf8)
        let ciphertext = try NoiseNK.seal(key: key, nonce: nonce, plaintext: Data("hello".utf8), aad: aad)
        XCTAssertEqual(
            try NoiseNK.open(key: key, nonce: nonce, ciphertext: ciphertext, aad: aad),
            Data("hello".utf8)
        )
        XCTAssertThrowsError(
            try NoiseNK.open(key: key, nonce: nonce, ciphertext: ciphertext, aad: aad + Data("x".utf8))
        )
        XCTAssertThrowsError(
            try NoiseNK.open(key: otherKey, nonce: nonce, ciphertext: ciphertext, aad: aad)
        )
        XCTAssertThrowsError(
            try NoiseNK.open(key: key, nonce: NoiseNK.randomBytes(12), ciphertext: ciphertext, aad: aad)
        )
        var tampered = ciphertext
        tampered[0] ^= 0x01
        XCTAssertThrowsError(try NoiseNK.open(key: key, nonce: nonce, ciphertext: tampered, aad: aad))
    }
}
