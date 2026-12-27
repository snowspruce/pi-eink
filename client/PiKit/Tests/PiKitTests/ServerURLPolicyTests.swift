import XCTest
@testable import PiKit

final class ServerURLPolicyTests: XCTestCase {
    func testHTTPSAllowedForAnyHost() {
        XCTAssertTrue(ServerURLPolicy.isAllowed(scheme: "https", host: "eink.blueberry.cafe"))
        XCTAssertTrue(ServerURLPolicy.isAllowed(scheme: "HTTPS", host: "example.com"))
        XCTAssertFalse(ServerURLPolicy.isAllowed(scheme: "https", host: "  "))
    }

    func testCleartextHTTPOnlyForLocalHosts() {
        for host in ["localhost", "127.0.0.1", "::1", "[::1]", "mac-mini", "mac-mini.local",
                     "10.0.0.5", "192.168.1.20", "172.16.0.1", "172.31.255.254", "169.254.1.2",
                     "fe80::1"] {
            XCTAssertTrue(ServerURLPolicy.allowsCleartextHTTP(host: host), host)
            XCTAssertTrue(ServerURLPolicy.isAllowed(scheme: "http", host: host), host)
        }
    }

    func testCleartextHTTPRejectedForPublicHosts() {
        for host in ["example.com", "eink.blueberry.cafe", "8.8.8.8", "172.32.0.1",
                     "192.169.1.1", "11.0.0.1", "api.pi.dev"] {
            XCTAssertFalse(ServerURLPolicy.allowsCleartextHTTP(host: host), host)
            XCTAssertFalse(ServerURLPolicy.isAllowed(scheme: "http", host: host), host)
        }
        XCTAssertFalse(ServerURLPolicy.isAllowed(scheme: "ftp", host: "192.168.1.2"))
        XCTAssertFalse(ServerURLPolicy.isAllowed(scheme: "file", host: "localhost"))
    }

    func testAppModelNormalizeRejectsPublicCleartext() {
        XCTAssertNil(AppModelPolicyCheck.normalize("http://example.com"))
        XCTAssertNotNil(AppModelPolicyCheck.normalize("https://example.com"))
        XCTAssertNotNil(AppModelPolicyCheck.normalize("http://127.0.0.1:8000"))
        XCTAssertNotNil(AppModelPolicyCheck.normalize("mac-mini:8000"))
    }
}

/// Mirrors the host/scheme gate `AppModel.normalizeServerURL` applies; living in PiKit
/// lets the policy be unit-tested without an app target.
private enum AppModelPolicyCheck {
    static func normalize(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              ServerURLPolicy.isAllowed(scheme: scheme, host: host) else { return nil }
        return components.url
    }
}
