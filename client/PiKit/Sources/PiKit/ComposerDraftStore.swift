import Foundation

/// Per-session composer draft storage so unsent text survives an app refresh/restart.
/// Backed by `UserDefaults` under `pi.composerDraft.<sessionId>`; a whitespace-only
/// draft removes the key (nothing to restore) and overlong text is clipped to the
/// composer's own limit.
public enum ComposerDraftStore {
    public static let maxLength = 20_000
    private static let prefix = "pi.composerDraft."

    public static func load(sessionId: String, defaults: UserDefaults = .standard) -> String {
        let key = key(sessionId)
        guard !key.isEmpty else { return "" }
        return defaults.string(forKey: key) ?? ""
    }

    public static func save(_ text: String, sessionId: String, defaults: UserDefaults = .standard) {
        let key = key(sessionId)
        guard !key.isEmpty else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(String(text.prefix(maxLength)), forKey: key)
        }
    }

    public static func clear(sessionId: String, defaults: UserDefaults = .standard) {
        let key = key(sessionId)
        guard !key.isEmpty else { return }
        defaults.removeObject(forKey: key)
    }

    private static func key(_ sessionId: String) -> String {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        return sid.isEmpty ? "" : prefix + sid
    }
}
