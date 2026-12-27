import Foundation

/// Base-URL transport policy: HTTPS is required for remote hosts; cleartext HTTP is
/// only accepted for loopback / LAN / `.local` hosts, matching the app's
/// `NSAllowsLocalNetworking` ATS exception. A public `http://` server would be blocked
/// by ATS at request time anyway — rejecting it during pairing gives an actionable
/// error instead of an opaque transport failure and keeps bearer tokens off cleartext.
public enum ServerURLPolicy {
    public static func allowsCleartextHTTP(host rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if host.isEmpty { return false }
        if host == "localhost" || host == "::1" || host == "127.0.0.1" { return true }
        if host.hasPrefix("fe80:") { return true }
        if host.hasSuffix(".local") { return true }
        // Single-label hostnames (e.g. `mac-mini`) only resolve on the local network.
        if !host.contains(".") && !host.contains(":") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else {
            return false
        }
        let a = parts[0]
        let b = parts[1]
        if a == 10 { return true }
        if a == 127 { return true }
        if a == 192 && b == 168 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 169 && b == 254 { return true }
        return false
    }

    /// True when `scheme` + `host` may be used as a pi viewer base URL.
    public static func isAllowed(scheme: String, host: String) -> Bool {
        switch scheme.lowercased() {
        case "https": return !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "http": return allowsCleartextHTTP(host: host)
        default: return false
        }
    }
}
