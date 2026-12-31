import Foundation

/// Notification category identifiers shared with `viewer/push.py`.
public enum PushCategory {
    public static let approval = "PI_APPROVAL"
    public static let ask = "PI_ASK"
    public static let background = "PI_BG"
    public static let autoloop = "PI_AUTOLOOP"
}

/// Notification category action identifiers registered by the iOS client.
public enum PushActionIdentifier {
    public static let approve = "APPROVE"
    public static let deny = "DENY"
}

/// Session id validation mirroring `DeepLink` (charset / length / no traversal) so push
/// payloads cannot smuggle path segments or traversal into API calls.
public enum SessionID {
    public static let maxLength = 128
    public static let allowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
    )

    public static func validated(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == raw, trimmed.count <= maxLength else { return nil }
        guard trimmed != ".", trimmed != ".." else { return nil }
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return trimmed
    }
}

public struct PushAction: Equatable, Sendable {
    public var type: String
    public var id: String
    public var approve: String?
    public var deny: String?

    public init(type: String = "", id: String = "", approve: String? = nil, deny: String? = nil) {
        self.type = type
        self.id = id
        self.approve = approve
        self.deny = deny
    }
}

/// Parsed APNs payload produced by `viewer/push.py`.
public struct PushPayload: Equatable, Sendable {
    public enum Kind: String, Sendable, Equatable {
        case approval
        case ask
        case background = "bg"
        case sync
        case autoloop
        case unknown
    }

    public var kind: Kind
    /// Validated session id; `nil` when missing or rejected by `SessionID`.
    public var sessionId: String?
    public var sessionTitle: String?
    public var pendingId: String?
    /// agent-autoloop card id (string form; payload may carry a number or a string).
    public var cardId: String?
    public var action: PushAction?
    /// True for a `aps.content-available: 1` push without a visible alert.
    public var isSilent: Bool
    public var isContentAvailable: Bool
    public var category: String?

    public init(
        kind: Kind = .unknown,
        sessionId: String? = nil,
        sessionTitle: String? = nil,
        pendingId: String? = nil,
        action: PushAction? = nil,
        isSilent: Bool = false,
        isContentAvailable: Bool = false,
        category: String? = nil,
        cardId: String? = nil
    ) {
        self.kind = kind
        self.sessionId = sessionId
        self.sessionTitle = sessionTitle
        self.pendingId = pendingId
        self.cardId = cardId
        self.action = action
        self.isSilent = isSilent
        self.isContentAvailable = isContentAvailable
        self.category = category
    }

    /// Pure parser over the APNs `userInfo` dictionary. Returns `nil` when the
    /// dictionary carries no recognizable pi push fields.
    public static func parse(userInfo: [AnyHashable: Any]) -> PushPayload? {
        guard !userInfo.isEmpty else { return nil }
        let aps = userInfo["aps"] as? [AnyHashable: Any] ?? [:]
        let contentAvailable = contentAvailableFlag(in: aps)
        let hasAlert = alertVisible(in: aps)
        let category = nonEmptyString(aps["category"])
        let rawKind = (nonEmptyString(userInfo["kind"]) ?? "").lowercased()

        let kind: Kind
        switch rawKind {
        case "approval":
            kind = .approval
        case "ask":
            kind = .ask
        case "bg":
            kind = .background
        case "sync":
            kind = .sync
        case "autoloop":
            kind = .autoloop
        case "":
            if category == PushCategory.approval {
                kind = .approval
            } else if category == PushCategory.ask {
                kind = .ask
            } else if category == PushCategory.autoloop {
                kind = .autoloop
            } else if contentAvailable && !hasAlert {
                kind = .sync
            } else {
                kind = .unknown
            }
        default:
            kind = .unknown
        }
        guard kind != .unknown || category != nil || contentAvailable || hasAlert else {
            return nil
        }

        let sessionId = SessionID.validated(stringValue(userInfo["sessionId"]))
        let sessionTitle = nonEmptyString(userInfo["sessionTitle"])
        let pendingId = nonEmptyString(userInfo["pendingId"])
        let cardId = stringOrNumber(userInfo["cardId"])

        var action: PushAction?
        if let dict = userInfo["action"] as? [AnyHashable: Any] {
            action = PushAction(
                type: nonEmptyString(dict["type"]) ?? "",
                id: stringOrNumber(dict["id"]) ?? "",
                approve: nonEmptyString(dict["approve"]),
                deny: nonEmptyString(dict["deny"])
            )
        }

        return PushPayload(
            kind: kind,
            sessionId: sessionId,
            sessionTitle: sessionTitle,
            pendingId: pendingId,
            action: action,
            isSilent: contentAvailable && !hasAlert,
            isContentAvailable: contentAvailable,
            category: category,
            cardId: cardId
        )
    }

    private static func contentAvailableFlag(in aps: [AnyHashable: Any]) -> Bool {
        guard let raw = aps["content-available"] ?? aps["contentAvailable"] else { return false }
        if let number = raw as? NSNumber { return number.intValue != 0 }
        if let bool = raw as? Bool { return bool }
        if let string = raw as? String {
            switch string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "1", "true", "yes":
                return true
            default:
                return false
            }
        }
        return false
    }

    private static func alertVisible(in aps: [AnyHashable: Any]) -> Bool {
        guard let alert = aps["alert"] else { return false }
        if let text = alert as? String {
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if let dict = alert as? [AnyHashable: Any] {
            return ["title", "subtitle", "body"].contains { key in
                nonEmptyString(dict[key]) != nil
            }
        }
        return false
    }

    private static func stringValue(_ raw: Any?) -> String {
        if let string = raw as? String { return string }
        return ""
    }

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let string = raw as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Accepts both `"56"` and `56` (JSON numbers arrive as NSNumber in APNs userInfo).
    private static func stringOrNumber(_ raw: Any?) -> String? {
        if let text = nonEmptyString(raw) { return text }
        if let number = raw as? NSNumber {
            let value = number.doubleValue
            if value.rounded() == value { return number.int64Value.description }
            return number.stringValue
        }
        return nil
    }
}
