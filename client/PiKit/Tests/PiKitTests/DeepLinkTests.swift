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
}
