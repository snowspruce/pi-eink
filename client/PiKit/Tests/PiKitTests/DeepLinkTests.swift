import XCTest
@testable import PiKit

final class DeepLinkTests: XCTestCase {
    private func parse(_ string: String) -> DeepLink? {
        guard let url = URL(string: string) else { return nil }
        return DeepLink.parse(url)
    }

    func testSessionDeepLink() {
        XCTAssertEqual(
            parse("piapp://session/01a20000-0000-7000-8000-000000000001"),
            .session(id: "01a20000-0000-7000-8000-000000000001")
        )
    }

    func testTripleSlashSessionDeepLink() {
        XCTAssertEqual(
            parse("piapp:///session/01a20000-0000-7000-8000-000000000001"),
            .session(id: "01a20000-0000-7000-8000-000000000001")
        )
    }

    func testDeepLinkValidatesSessionIdAndPercentEncoding() {
        XCTAssertEqual(parse("piapp://session/%61bc"), .session(id: "abc"))
        XCTAssertNil(parse("piapp://session/a%2Fb"))
        XCTAssertNil(parse("piapp://session/s%20one"))
        XCTAssertNil(parse("piapp://session/.."))
        XCTAssertNil(parse("piapp://session/."))
        XCTAssertNil(parse("piapp://session/bad%00id"))
        XCTAssertNil(parse("piapp://session/" + String(repeating: "a", count: 129)))
    }

    func testDeepLinkIgnoresQueryAndFragment() {
        XCTAssertEqual(parse("piapp://session/abc?x=1#frag"), .session(id: "abc"))
    }

    func testDeepLinkSchemeIsCaseInsensitive() {
        XCTAssertEqual(parse("PIAPP://SESSION/abc"), .session(id: "abc"))
    }

    func testInvalidDeepLinksAreRejected() {
        XCTAssertNil(parse("https://example.com/session/abc"))
        XCTAssertNil(parse("piapp://other/abc"))
        XCTAssertNil(parse("piapp://session"))
        XCTAssertNil(parse("piapp://session/"))
        XCTAssertNil(parse("piapp://session/a/b"))
        XCTAssertNil(parse("piapp:///session/"))
        XCTAssertNil(parse("piapp:///other/abc"))
        XCTAssertNil(parse("piapp://session/%20"))
    }

    // MARK: - Pairing deep link (`piapp://pair#...`)

    func testPairingDeepLinkParsesPairingPayload() throws {
        let pub = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
        let raw = "piapp://pair#v=1&server=https%3A%2F%2Feink.blueberry.cafe&pub=\(pub)&token=master-token"
        guard case .pair(let payload)? = parse(raw) else {
            return XCTFail("pairing deep link was not parsed")
        }
        XCTAssertEqual(payload.server.absoluteString, "https://eink.blueberry.cafe")
        XCTAssertEqual(payload.publicKey, Data((0..<32).map { UInt8($0) }))
        XCTAssertEqual(payload.token, "master-token")
        XCTAssertEqual(payload.fingerprint, makeFingerprint(publicKey: payload.publicKey))
    }

    func testPairingDeepLinkRejectsMalformedOrUnsafeCodes() {
        let pub = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
        // Missing fragment / token or public key.
        XCTAssertNil(parse("piapp://pair"))
        XCTAssertNil(parse("piapp://pair#v=1&server=https%3A%2F%2Fexample.com&pub=\(pub)"))
        // Public cleartext HTTP server is rejected by ServerURLPolicy.
        XCTAssertNil(parse("piapp://pair#v=1&server=http%3A%2F%2Fexample.com&pub=\(pub)&token=t"))
        // Query parameters are never accepted for pairing codes.
        XCTAssertNil(parse("piapp://pair?token=t#v=1&server=https%3A%2F%2Fexample.com&pub=\(pub)&token=t"))
    }

    func testPairingDeepLinkDoesNotStealSessionParsing() {
        XCTAssertEqual(
            parse("piapp://session/01a20000-0000-7000-8000-000000000001#frag"),
            .session(id: "01a20000-0000-7000-8000-000000000001")
        )
    }
}
