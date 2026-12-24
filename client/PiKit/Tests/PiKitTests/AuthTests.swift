import XCTest
@testable import PiKit

final class AuthTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PiKitAuthTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
    }

    func testMemoryTokenStore() throws {
        let store = MemoryTokenStore()
        XCTAssertNil(try store.loadToken())
        try store.saveToken("token-1")
        XCTAssertEqual(try store.loadToken(), "token-1")
        try store.saveToken("token-2")
        XCTAssertEqual(try store.loadToken(), "token-2")
        try store.deleteToken()
        XCTAssertNil(try store.loadToken())

        let seeded = MemoryTokenStore(token: "seed")
        XCTAssertEqual(try seeded.loadToken(), "seed")
    }

    func testFileTokenStoreRoundTripPermissionsAndDelete() throws {
        let fileURL = tempDirectory.appendingPathComponent("auth/token", isDirectory: false)
        let store = FileTokenStore(fileURL: fileURL)
        XCTAssertNil(try store.loadToken())

        try store.saveToken("token-1")
        XCTAssertEqual(try store.loadToken(), "token-1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let permissions = try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue & 0o777
        XCTAssertEqual(permissions, 0o600)

        try store.saveToken("token-2")
        XCTAssertEqual(try store.loadToken(), "token-2")

        try store.deleteToken()
        XCTAssertNil(try store.loadToken())
        // Deleting a missing token is a no-op.
        try store.deleteToken()
    }

    func testServerConfigStoreRoundTrip() throws {
        let store = ServerConfigStore(directory: tempDirectory)
        XCTAssertNil(try store.load())

        let config = ServerConfig(
            baseURL: URL(string: "https://pi.example.test")!,
            deviceName: "iPhone",
            deviceId: "dev-1"
        )
        try store.save(config)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDirectory.appendingPathComponent("server-config.json").path))

        let reopened = ServerConfigStore(directory: tempDirectory)
        let loaded = try reopened.load()
        XCTAssertEqual(loaded, config)

        try reopened.clear()
        XCTAssertNil(try reopened.load())
        try reopened.clear()
    }

    func testDefaultLocations() {
        let defaultDirectory = SessionCache.defaultDirectory()
        XCTAssertEqual(defaultDirectory.lastPathComponent, "pi-native")
        XCTAssertEqual(ServerConfigStore.defaultDirectory(), defaultDirectory)
        XCTAssertEqual(FileTokenStore.defaultFileURL().lastPathComponent, "token")
        XCTAssertEqual(FileTokenStore.defaultFileURL().deletingLastPathComponent(), defaultDirectory)
    }

    func testKeychainTokenStoreInitialization() {
        let store = KeychainTokenStore(service: "test-service", account: "test-account")
        XCTAssertEqual(store.service, "test-service")
        XCTAssertEqual(store.account, "test-account")
        let defaultStore = KeychainTokenStore()
        XCTAssertEqual(defaultStore.service, "pi-eink")
        XCTAssertEqual(defaultStore.account, "device-token")
    }
}
