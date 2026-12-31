import Foundation

/// Incoming app deep links. `piapp://session/<sessionId>` (also tolerating the
/// `piapp:///session/<sessionId>` form), `piapp://pair#...` pairing codes and
/// `piapp://autoloop` (autoloop decision section) are recognized; anything else is ignored.
public enum DeepLink: Equatable, Sendable {
    case session(id: String)
    case pair(PairingPayload)
    case autoloop

    public static let scheme = "piapp"

    public static func parse(_ url: URL) -> DeepLink? {
        if let payload = PairingCode.parse(url) {
            return .pair(payload)
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        guard components.scheme?.lowercased() == scheme else { return nil }
        let host = (components.host ?? "").lowercased()
        let segments = components.percentEncodedPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        if (host == "autoloop" && segments.isEmpty)
            || (host.isEmpty && segments.count == 1
                && segments[0].lowercased() == "autoloop") {
            return .autoloop
        }

        let rawId: String?
        if host == "session" {
            rawId = segments.count == 1 ? segments[0] : nil
        } else if host.isEmpty, segments.count == 2, segments[0].lowercased() == "session" {
            rawId = segments[1]
        } else {
            rawId = nil
        }
        guard let rawId,
              let decoded = rawId.removingPercentEncoding,
              let id = SessionID.validated(decoded)
        else {
            return nil
        }
        return .session(id: id)
    }
}
