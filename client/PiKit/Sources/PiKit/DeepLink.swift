import Foundation

/// Incoming app deep links. Only `piapp://session/<sessionId>` (also tolerating the
/// `piapp:///session/<sessionId>` form) is recognized; anything else is ignored.
public enum DeepLink: Equatable, Sendable {
    case session(id: String)

    public static let scheme = "piapp"

    public static func parse(_ url: URL) -> DeepLink? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        guard components.scheme?.lowercased() == scheme else { return nil }
        let host = (components.host ?? "").lowercased()
        let segments = components.percentEncodedPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)

        let rawId: String?
        if host == "session" {
            rawId = segments.count == 1 ? segments[0] : nil
        } else if host.isEmpty, segments.count == 2, segments[0].lowercased() == "session" {
            rawId = segments[1]
        } else {
            rawId = nil
        }
        guard let rawId,
              let decoded = rawId.removingPercentEncoding
        else {
            return nil
        }
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
        )
        guard !trimmed.isEmpty, trimmed.count <= 128,
              trimmed == decoded,
              trimmed != ".", trimmed != "..",
              trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) })
        else {
            return nil
        }
        return .session(id: trimmed)
    }
}
