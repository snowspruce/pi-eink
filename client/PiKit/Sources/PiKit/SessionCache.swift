import Foundation

/// Disk-backed JSON cache under Application Support/pi-native (or an injected
/// directory for test isolation). Stores per-session snapshots, message pages keyed by
/// their `before` cursor, and the last synced cursor for cold-start rendering.
public actor SessionCache {
    public struct CachedSession: Sendable, Equatable {
        public var snapshot: SessionSnapshot?
        public var pages: [String: MessagePage]
        public var cursor: String?

        public init(
            snapshot: SessionSnapshot? = nil,
            pages: [String: MessagePage] = [:],
            cursor: String? = nil
        ) {
            self.snapshot = snapshot
            self.pages = pages
            self.cursor = cursor
        }
    }

    public let directory: URL

    public init(directory: URL = SessionCache.defaultDirectory()) {
        self.directory = directory
    }

    public static func defaultDirectory() -> URL {
        PiPaths.defaultDirectory()
    }

    private struct StoredMessages: Codable {
        var pages: [String: MessagePage]
    }

    private struct StoredCursor: Codable {
        var cursor: String
    }

    private var sessionsDirectory: URL {
        directory.appendingPathComponent("sessions", isDirectory: true)
    }

    private func sessionDirectory(for sessionId: String) -> URL {
        sessionsDirectory.appendingPathComponent(Self.directoryName(for: sessionId), isDirectory: true)
    }

    private func fileURL(sessionId: String, name: String) -> URL {
        sessionDirectory(for: sessionId).appendingPathComponent(name, isDirectory: false)
    }

    private static func directoryName(for sessionId: String) -> String {
        let encoded = Data(sessionId.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "s_\(encoded)"
    }

    private static func pageKey(before: String?) -> String {
        guard let before, !before.isEmpty else { return "tail" }
        return "before:\(before)"
    }

    // MARK: - Snapshots

    public func saveSnapshot(_ snapshot: SessionSnapshot, for sessionId: String) throws {
        try ensureDirectory(sessionDirectory(for: sessionId))
        try writeJSON(snapshot, to: fileURL(sessionId: sessionId, name: "snapshot.json"))
    }

    public func snapshot(for sessionId: String) throws -> SessionSnapshot? {
        let url = fileURL(sessionId: sessionId, name: "snapshot.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        return try? JSONDecoder().decode(SessionSnapshot.self, from: data)
    }

    // MARK: - Message pages

    public func saveMessages(_ page: MessagePage, for sessionId: String, before: String? = nil) throws {
        try ensureDirectory(sessionDirectory(for: sessionId))
        var stored = loadMessagesFile(sessionId: sessionId) ?? StoredMessages(pages: [:])
        stored.pages[Self.pageKey(before: before)] = page
        try writeJSON(stored, to: fileURL(sessionId: sessionId, name: "messages.json"))
    }

    public func messages(for sessionId: String, before: String? = nil) throws -> MessagePage? {
        guard let stored = loadMessagesFile(sessionId: sessionId) else { return nil }
        return stored.pages[Self.pageKey(before: before)]
    }

    private func loadMessagesFile(sessionId: String) -> StoredMessages? {
        let url = fileURL(sessionId: sessionId, name: "messages.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(StoredMessages.self, from: data)
    }

    // MARK: - Cursor

    public func saveCursor(_ cursor: String, for sessionId: String) throws {
        try ensureDirectory(sessionDirectory(for: sessionId))
        try writeJSON(StoredCursor(cursor: cursor), to: fileURL(sessionId: sessionId, name: "cursor.json"))
    }

    public func cursor(for sessionId: String) throws -> String? {
        let url = fileURL(sessionId: sessionId, name: "cursor.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard let stored = try? JSONDecoder().decode(StoredCursor.self, from: data) else { return nil }
        let trimmed = stored.cursor.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Cold start / cleanup

    /// Reads everything cached for a session in one lookup. Returns nil when nothing
    /// has been cached yet. Cursor falls back to `snapshot.cursor` when no cursor file
    /// was saved separately.
    public func loadSession(for sessionId: String) throws -> CachedSession? {
        let directory = sessionDirectory(for: sessionId)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            return nil
        }
        let snapshot = try snapshot(for: sessionId)
        let pages = loadMessagesFile(sessionId: sessionId)?.pages ?? [:]
        let explicitCursor = try cursor(for: sessionId)
        let resolvedCursor = explicitCursor ?? (snapshot?.cursor.isEmpty == false ? snapshot?.cursor : nil)
        if snapshot == nil, pages.isEmpty, resolvedCursor == nil {
            return nil
        }
        return CachedSession(snapshot: snapshot, pages: pages, cursor: resolvedCursor)
    }

    public func clear(sessionId: String) throws {
        let directory = sessionDirectory(for: sessionId)
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    public func clearAll() throws {
        if FileManager.default.fileExists(atPath: sessionsDirectory.path) {
            try FileManager.default.removeItem(at: sessionsDirectory)
        }
    }

    // MARK: - Disk helpers

    private func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        try data.write(to: url, options: .atomic)
    }
}
