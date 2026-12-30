import CryptoKit
import Foundation

/// 配对码解析结果（契约 `docs/E2EE.md` §3.2）。
public struct PairingPayload: Sendable, Equatable {
    public let server: URL
    public let publicKey: Data
    public let fingerprint: String
    public let token: String

    public init(server: URL, publicKey: Data, fingerprint: String, token: String) {
        self.server = server
        self.publicKey = publicKey
        self.fingerprint = fingerprint
        self.token = token
    }
}

internal enum E2EEFingerprint {
    static func compute(publicKey: Data) -> String {
        "sha256:" + SHA256.hash(data: publicKey).map { String(format: "%02x", $0) }.joined()
    }
}

/// 公钥指纹：`sha256:<32 字节 raw 公钥的 SHA-256 小写 hex>`。
public func makeFingerprint(publicKey: Data) -> String {
    E2EEFingerprint.compute(publicKey: publicKey)
}

/// 配对码：`piapp://pair#v=1&server=<urlencoded>&pub=<base64url 无 padding>&token=<urlencoded>`。
///
/// 只接受 URL fragment 参数（避免 server/token 进入 HTTP 请求）；scheme 大小写不敏感；
/// `server` 必须通过 `ServerURLPolicy.isAllowed`；`pub` 必须是 32 字节 raw 公钥的
/// base64url（无 padding）。
public enum PairingCode {
    public static let scheme = "piapp"

    public static func makeFingerprint(publicKey: Data) -> String {
        E2EEFingerprint.compute(publicKey: publicKey)
    }

    public static func parse(_ raw: String) -> PairingPayload? {
        guard let cleaned = sanitize(raw) else { return nil }
        guard let url = URL(string: cleaned) else { return nil }
        return parse(url)
    }

    /// 容错清理粘贴文本：允许整段输出（指纹行 + 配对码行）、终端折行、首尾空白、
    /// 零宽字符/全角标点等噪声；从 `piapp://` 开始只保留 ASCII 可打印字符。
    static func sanitize(_ raw: String) -> String? {
        guard let start = raw.range(of: "piapp://", options: [.caseInsensitive]) else {
            return nil
        }
        var out = String.UnicodeScalarView()
        for scalar in raw[start.lowerBound...].unicodeScalars {
            if scalar.value >= 0x21 && scalar.value <= 0x7E {
                out.append(scalar)
            }
            // 丢弃空白/换行（折行粘贴）与非 ASCII（零宽/全角/中文说明等）
        }
        var cleaned = String(out)
        while let last = cleaned.last, "\"'<>`.,;)]}".contains(last) {
            cleaned.removeLast()
        }
        return cleaned.isEmpty ? nil : cleaned
    }

    public static func parse(_ url: URL) -> PairingPayload? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        guard components.scheme?.lowercased() == scheme else { return nil }
        guard (components.host ?? "").lowercased() == "pair" else { return nil }
        guard components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/" else {
            return nil
        }
        // 只接受 fragment 参数；任何 query 都拒绝（避免参数走明文 HTTP 语义）
        if components.percentEncodedQuery != nil || components.query != nil {
            return nil
        }
        guard let fragment = components.percentEncodedFragment, !fragment.isEmpty else {
            return nil
        }

        var params: [String: String] = [:]
        for pair in fragment.split(separator: "&", omittingEmptySubsequences: true) {
            guard let separator = pair.firstIndex(of: "=") else { continue }
            let rawKey = String(pair[..<separator])
            let rawValue = String(pair[pair.index(after: separator)...])
            guard let key = rawKey.removingPercentEncoding,
                  let value = rawValue.removingPercentEncoding
            else {
                return nil
            }
            params[key] = value
        }

        guard params["v"] == "1" else { return nil }
        guard let serverString = params["server"], !serverString.isEmpty,
              let pubString = params["pub"], !pubString.isEmpty,
              let token = params["token"], !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        guard let server = URL(string: serverString),
              let scheme = server.scheme,
              let host = server.host,
              ServerURLPolicy.isAllowed(scheme: scheme, host: host)
        else {
            return nil
        }
        guard let publicKey = decodeBase64URL(pubString), publicKey.count == 32 else {
            return nil
        }
        return PairingPayload(
            server: server,
            publicKey: publicKey,
            fingerprint: makeFingerprint(publicKey: publicKey),
            token: token
        )
    }

    /// 严格 base64url（无 padding）解码；拒绝 `=`/`+`/`/` 与非规范尾位。
    static func decodeBase64URL(_ raw: String) -> Data? {
        guard !raw.isEmpty else { return nil }
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
        )
        guard raw.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        if raw.count % 4 == 1 { return nil }
        var standard = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while standard.count % 4 != 0 {
            standard.append("=")
        }
        guard let decoded = Data(base64Encoded: standard), !decoded.isEmpty else { return nil }
        // 规范化检查：拒绝非零填充位等非规范编码
        let canonical = decoded.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        guard canonical == raw else { return nil }
        return decoded
    }
}
