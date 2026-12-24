import XCTest
@testable import PiKit

final class SessionCacheTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PiKitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
    }

    func testSnapshotMessagesAndCursorRoundTripAcrossColdStart() async throws {
        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: Data(Fixtures.snapshotJSON.utf8))
        let tailPage = try JSONDecoder().decode(MessagePage.self, from: Data(Fixtures.messagePageJSON.utf8))
        let olderPage = MessagePage(
            messages: [Message(id: "m0", role: .user, blocks: [.text("oldest")])],
            nextBefore: nil,
            total: 43
        )

        let cache = SessionCache(directory: tempDirectory)
        try await cache.saveSnapshot(snapshot, for: "sess-1")
        try await cache.saveMessages(tailPage, for: "sess-1")
        try await cache.saveMessages(olderPage, for: "sess-1", before: "m1")
        try await cache.saveCursor("12", for: "sess-1")

        // A fresh actor pointed at the same directory simulates a cold launch.
        let reopened = SessionCache(directory: tempDirectory)
        let coldSnapshot = try await reopened.snapshot(for: "sess-1")
        XCTAssertEqual(coldSnapshot, snapshot)

        let coldTail = try await reopened.messages(for: "sess-1")
        XCTAssertEqual(coldTail, tailPage)

        let coldOlder = try await reopened.messages(for: "sess-1", before: "m1")
        XCTAssertEqual(coldOlder, olderPage)

        let missing = try await reopened.messages(for: "sess-1", before: "missing")
        XCTAssertNil(missing)

        let cursor = try await reopened.cursor(for: "sess-1")
        XCTAssertEqual(cursor, "12")

        let loaded = try await reopened.loadSession(for: "sess-1")
        XCTAssertEqual(loaded?.snapshot, snapshot)
        XCTAssertEqual(loaded?.pages["tail"], tailPage)
        XCTAssertEqual(loaded?.pages["before:m1"], olderPage)
        XCTAssertEqual(loaded?.cursor, "12")
    }

    func testColdStartFallsBackToSnapshotCursor() async throws {
        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: Data(Fixtures.snapshotJSON.utf8))
        let cache = SessionCache(directory: tempDirectory)
        try await cache.saveSnapshot(snapshot, for: "sess-1")

        let explicit = try await cache.cursor(for: "sess-1")
        XCTAssertNil(explicit)

        let loaded = try await cache.loadSession(for: "sess-1")
        XCTAssertEqual(loaded?.snapshot, snapshot)
        XCTAssertEqual(loaded?.cursor, "12")
    }

    func testSessionsAreIsolatedAndCanBeCleared() async throws {
        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: Data(Fixtures.snapshotJSON.utf8))
        let page = MessagePage(messages: [Message(id: "m1", role: .assistant, blocks: [.text("s2")])], nextBefore: nil, total: 1)
        let cache = SessionCache(directory: tempDirectory)

        try await cache.saveSnapshot(snapshot, for: "sess-1")
        try await cache.saveSnapshot(snapshot, for: "sess-2")
        try await cache.saveMessages(page, for: "sess-2")
        try await cache.saveCursor("2", for: "sess-2")

        let first = try await cache.loadSession(for: "sess-1")
        XCTAssertNotNil(first?.snapshot)
        XCTAssertEqual(first?.cursor, "12")

        let second = try await cache.loadSession(for: "sess-2")
        XCTAssertEqual(second?.cursor, "2")
        XCTAssertEqual(second?.pages["tail"], page)

        try await cache.clear(sessionId: "sess-1")
        let cleared = try await cache.loadSession(for: "sess-1")
        XCTAssertNil(cleared)
        let kept = try await cache.loadSession(for: "sess-2")
        XCTAssertNotNil(kept)

        try await cache.clearAll()
        let clearedSecond = try await cache.loadSession(for: "sess-2")
        XCTAssertNil(clearedSecond)
    }

    func testUnknownSessionReturnsNil() async throws {
        let cache = SessionCache(directory: tempDirectory)
        let snapshot = try await cache.snapshot(for: "missing")
        XCTAssertNil(snapshot)
        let messages = try await cache.messages(for: "missing")
        XCTAssertNil(messages)
        let cursor = try await cache.cursor(for: "missing")
        XCTAssertNil(cursor)
        let session = try await cache.loadSession(for: "missing")
        XCTAssertNil(session)
    }

    func testCorruptSnapshotFileIsIgnored() async throws {
        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: Data(Fixtures.snapshotJSON.utf8))
        let cache = SessionCache(directory: tempDirectory)
        try await cache.saveSnapshot(snapshot, for: "sess-1")

        let sessionsDirectory = tempDirectory.appendingPathComponent("sessions", isDirectory: true)
        let sessionDirectories = try FileManager.default.contentsOfDirectory(
            at: sessionsDirectory,
            includingPropertiesForKeys: nil
        )
        let snapshotURL = try XCTUnwrap(sessionDirectories.first?.appendingPathComponent("snapshot.json"))
        try Data("{broken".utf8).write(to: snapshotURL, options: .atomic)

        let corrupt = try await cache.snapshot(for: "sess-1")
        XCTAssertNil(corrupt)
        let loaded = try await cache.loadSession(for: "sess-1")
        XCTAssertNil(loaded)
    }

    func testMessagesPageKeyWithSpecialCharactersInBeforeCursor() async throws {
        let page = MessagePage(messages: [Message(id: "m1")], nextBefore: nil, total: 1)
        let cache = SessionCache(directory: tempDirectory)
        let before = "msg/with:odd chars"
        try await cache.saveMessages(page, for: "sess/with:odd chars", before: before)
        let loadedPage = try await cache.messages(for: "sess/with:odd chars", before: before)
        XCTAssertEqual(loadedPage, page)
        let snapshot = try await cache.snapshot(for: "sess/with:odd chars")
        XCTAssertNil(snapshot)
    }
}
