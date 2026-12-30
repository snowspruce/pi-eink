import XCTest
@testable import PiKit

final class PairingCodeTests: XCTestCase {
    private let publicKeyBytes = Data((0..<32).map { UInt8($0) })
    private let zeroKey = Data(count: 32)

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func encode(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? raw
    }

    private func makeCode(
        v: String? = "1",
        server: String? = "https://eink.blueberry.cafe",
        pub: String? = nil,
        token: String? = "master-token"
    ) -> String {
        var parts: [String] = []
        if let v { parts.append("v=\(encode(v))") }
        if let server { parts.append("server=\(encode(server))") }
        if let pub { parts.append("pub=\(pub)") }
        if let token { parts.append("token=\(encode(token))") }
        return "piapp://pair#" + parts.joined(separator: "&")
    }

    func testParsesValidPairingCodeFromFragment() throws {
        let pub = base64URL(publicKeyBytes)
        let raw = "piapp://pair#v=1&server=\(encode("https://eink.blueberry.cafe"))&pub=\(pub)&token=\(encode("master-token+1/2"))"
        let payload = try XCTUnwrap(PairingCode.parse(raw))
        XCTAssertEqual(payload.server.absoluteString, "https://eink.blueberry.cafe")
        XCTAssertEqual(payload.publicKey, publicKeyBytes)
        XCTAssertEqual(payload.token, "master-token+1/2")
        XCTAssertEqual(payload.fingerprint, makeFingerprint(publicKey: publicKeyBytes))
        XCTAssertEqual(payload.fingerprint, PairingCode.makeFingerprint(publicKey: publicKeyBytes))
        XCTAssertTrue(payload.fingerprint.hasPrefix("sha256:"))
        XCTAssertEqual(payload.fingerprint.count, "sha256:".count + 64)
        XCTAssertEqual(payload.fingerprint, payload.fingerprint.lowercased())

        // 与 viewer/pairing.py 一致：quote_via=quote 不转义 `/`，参数仍在 fragment
        let unescapedSlashes = "piapp://pair#v=1&server=https%3A//eink.blueberry.cafe%3A8443/base&pub=\(pub)&token=abc123"
        let second = try XCTUnwrap(PairingCode.parse(unescapedSlashes))
        XCTAssertEqual(second.server.absoluteString, "https://eink.blueberry.cafe:8443/base")
        XCTAssertEqual(second.token, "abc123")
        XCTAssertEqual(second.publicKey, publicKeyBytes)
    }

    func testSchemeAndHostAreCaseInsensitive() throws {
        let pub = base64URL(publicKeyBytes)
        let raw = "PIAPP://PAIR#v=1&server=https%3A%2F%2Fexample.com&pub=\(pub)&token=t"
        let payload = try XCTUnwrap(PairingCode.parse(raw))
        XCTAssertEqual(payload.server.host, "example.com")
    }

    func testAllowsLocalHTTPButRejectsPublicCleartextHTTP() throws {
        let pub = base64URL(publicKeyBytes)
        for server in ["http://127.0.0.1:8000", "http://192.168.1.5:8000", "http://mac-mini:8000"] {
            let raw = makeCode(server: server, pub: pub)
            let payload = try XCTUnwrap(PairingCode.parse(raw), "expected \(server) to be allowed")
            XCTAssertEqual(payload.server.absoluteString, server)
        }
        for server in [
            "http://eink.blueberry.cafe",
            "http://8.8.8.8:8000",
            "ftp://127.0.0.1",
            "https://",
        ] {
            let raw = makeCode(server: server, pub: pub)
            XCTAssertNil(PairingCode.parse(raw), "expected \(server) to be rejected")
        }
    }

    func testToleratesFingerprintLineWrappingAndNoise() throws {
        let pub = Data((0..<32).map { UInt8($0) })
        let uri = "piapp://pair#v=1&server=https%3A%2F%2Feink.blueberry.cafe&pub="
            + PairingCodeTests.base64url(pub) + "&token=abc_DEF-123"
        let expected = try XCTUnwrap(PairingCode.parse(uri))
        // CLI 默认输出两行（指纹 + 配对码），整段复制粘贴
        let bothLines = "sha256:" + String(repeating: "a", count: 64) + "\n" + uri + "\n"
        XCTAssertEqual(PairingCode.parse(bothLines), expected)
        // 终端折行把换行插进 token 中间 / 零宽字符 / 首尾空白
        let wrapped = uri.replacingOccurrences(of: "abc_DEF", with: "abc_\nDEF") + "\u{200B}"
        XCTAssertEqual(PairingCode.parse("  " + wrapped + "\n"), expected)
        // 中文标签前缀与全角标点不影响提取
        XCTAssertEqual(PairingCode.parse("配对码：\n" + uri + "。"), expected)
        XCTAssertNil(PairingCode.parse("没有配对码"))
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func testRejectsQueryParametersAndMissingFragment() {
        let pub = base64URL(publicKeyBytes)
        let queryOnly = "piapp://pair?v=1&server=\(encode("https://example.com"))&pub=\(pub)&token=t"
        XCTAssertNil(PairingCode.parse(queryOnly))
        let queryAndFragment = "piapp://pair?x=1#v=1&server=\(encode("https://example.com"))&pub=\(pub)&token=t"
        XCTAssertNil(PairingCode.parse(queryAndFragment))
        XCTAssertNil(PairingCode.parse("piapp://pair#"))
        XCTAssertNil(PairingCode.parse("piapp://pair"))
        // 非 pair host / 多余 path
        XCTAssertNil(PairingCode.parse("piapp://session#v=1&server=https%3A%2F%2Fexample.com&pub=\(pub)&token=t"))
        XCTAssertNil(PairingCode.parse("piapp://pair/extra#v=1&server=https%3A%2F%2Fexample.com&pub=\(pub)&token=t"))
    }

    func testRejectsInvalidVersionAndMissingFields() {
        let pub = base64URL(publicKeyBytes)
        for badVersion in ["0", "2", "01", "", "true"] {
            XCTAssertNil(PairingCode.parse(makeCode(v: badVersion, pub: pub)), "v=\(badVersion)")
        }
        XCTAssertNil(PairingCode.parse(makeCode(v: nil, pub: pub)))
        XCTAssertNil(PairingCode.parse(makeCode(server: nil, pub: pub)))
        XCTAssertNil(PairingCode.parse(makeCode(pub: nil)))
        XCTAssertNil(PairingCode.parse(makeCode(pub: pub, token: nil)))
        XCTAssertNil(PairingCode.parse(makeCode(pub: pub, token: "")))
        XCTAssertNil(PairingCode.parse(makeCode(pub: pub, token: "   ")))
        XCTAssertNil(PairingCode.parse(makeCode(server: "", pub: pub)))
        XCTAssertNil(PairingCode.parse(makeCode(pub: "")))
        let badPercent = "piapp://pair#v=1&server=\(encode("https://eink.blueberry.cafe"))&pub=\(pub)&token=bad%ZZ"
        XCTAssertNil(PairingCode.parse(badPercent))
    }

    func testRejectsInvalidPublicKeys() {
        // 31 / 33 字节
        XCTAssertNil(PairingCode.parse(makeCode(pub: base64URL(Data(count: 31)))))
        XCTAssertNil(PairingCode.parse(makeCode(pub: base64URL(Data(count: 33)))))
        // 带 padding 的标准 base64
        let publicKey = publicKeyBytes.base64EncodedString() // 以 = 结尾
        XCTAssertNil(PairingCode.parse(makeCode(pub: publicKey)))
        // 标准 base64 的 + / 字符
        let bytesWithFF = Data(repeating: 0xFF, count: 32)
        let standard = bytesWithFF.base64EncodedString()
        XCTAssertTrue(standard.contains("/"))
        XCTAssertNil(PairingCode.parse(makeCode(pub: standard)))
        // 合法 base64url 但非规范尾位（32 字节 → 43 字符，末字符低 4 位必须为 0）
        let zeroURL = base64URL(zeroKey) // 43 个 'A'
        XCTAssertNotNil(PairingCode.parse(makeCode(pub: zeroURL)))
        let nonCanonical = String(zeroURL.dropLast()) + "B"
        XCTAssertNil(PairingCode.parse(makeCode(pub: nonCanonical)))
        // 非法字符 / 长度
        XCTAssertNil(PairingCode.parse(makeCode(pub: String(zeroURL.dropLast()) + "!")))
        XCTAssertNil(PairingCode.parse(makeCode(pub: "AAAA")))
    }

    func testFingerprintFormatAndKnownValue() {
        let zeroFingerprint = "sha256:66687aadf862bd776c8fc18b8e9f8e20089714856ee233b3902a591d0d5f2925"
        XCTAssertEqual(makeFingerprint(publicKey: zeroKey), zeroFingerprint)
        XCTAssertEqual(PairingCode.makeFingerprint(publicKey: zeroKey), zeroFingerprint)
        let dynamic = makeFingerprint(publicKey: publicKeyBytes)
        XCTAssertTrue(dynamic.hasPrefix("sha256:"))
        XCTAssertEqual(dynamic.count, 71)
        XCTAssertEqual(dynamic, dynamic.lowercased())
        XCTAssertNotEqual(dynamic, zeroFingerprint)
    }
}
