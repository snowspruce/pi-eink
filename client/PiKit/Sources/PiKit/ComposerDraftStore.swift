import Foundation

/// Per-session composer draft storage so unsent text survives an app refresh/restart.
/// Backed by `UserDefaults` under `pi.composerDraft.<sessionId>`; a whitespace-only
/// draft removes the key (nothing to restore) and overlong text is clipped to the
/// composer's own limit.
public enum ComposerDraftStore {
    public static let maxLength = 20_000
    public static let maxSkillLength = 200
    private static let prefix = "pi.composerDraft."
    private static let skillPrefix = "pi.composerSkill."

    public static func load(sessionId: String, defaults: UserDefaults = .standard) -> String {
        let key = key(sessionId)
        guard !key.isEmpty else { return "" }
        return defaults.string(forKey: key) ?? ""
    }

    /// Selected skill command (without the `/skill:` prefix) stored with the per-session
    /// draft so leaving the screen or relaunching does not lose the chosen skill.
    public static func loadSkill(sessionId: String, defaults: UserDefaults = .standard) -> String {
        let key = key(sessionId, prefix: skillPrefix)
        guard !key.isEmpty else { return "" }
        return defaults.string(forKey: key) ?? ""
    }

    public static func saveSkill(_ name: String, sessionId: String, defaults: UserDefaults = .standard) {
        let key = key(sessionId, prefix: skillPrefix)
        guard !key.isEmpty else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(String(trimmed.prefix(maxSkillLength)), forKey: key)
        }
    }

    public static func clearSkill(sessionId: String, defaults: UserDefaults = .standard) {
        let key = key(sessionId, prefix: skillPrefix)
        guard !key.isEmpty else { return }
        defaults.removeObject(forKey: key)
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
        defaults.removeObject(forKey: self.key(sessionId, prefix: skillPrefix))
    }

    private static func key(_ sessionId: String, prefix: String = prefix) -> String {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        return sid.isEmpty ? "" : prefix + sid
    }
}
