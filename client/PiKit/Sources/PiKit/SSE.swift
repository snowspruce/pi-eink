import Foundation

/// A single server-sent event after line framing, before snapshot decoding.
public struct SSERawEvent: Sendable, Equatable, Hashable {
    public let event: String
    public let id: String?
    public let data: String

    public init(event: String = "message", id: String? = nil, data: String = "") {
        self.event = event
        self.id = id
        self.data = data
    }
}

/// Incremental line-based SSE parser.
///
/// Follows the text/event-stream framing rules that matter to PiKit: comments
/// (heartbeats like `: ping`) are ignored, multiple `data:` lines are joined with
/// `\n`, and a blank line dispatches the buffered event. `lastEventId` persists
/// across events so it can be sent back as `Last-Event-ID` on reconnect.
public struct SSEParser: Sendable {
    public private(set) var lastEventId: String?

    private var eventName: String?
    private var dataLines: [String] = []
    private var hasExplicitId = false
    private var explicitId: String?

    public init(lastEventId: String? = nil) {
        self.lastEventId = lastEventId
    }

    public mutating func consume(line rawLine: String) -> SSERawEvent? {
        var line = rawLine
        if line.hasSuffix("\r") {
            line.removeLast()
        }
        if line.first == "\u{FEFF}" {
            line.removeFirst()
        }
        if line.isEmpty {
            return dispatch()
        }
        if line.hasPrefix(":") {
            return nil
        }

        let field: String
        let value: String
        if let colon = line.firstIndex(of: ":") {
            field = String(line[..<colon])
            var rest = String(line[line.index(after: colon)...])
            if rest.hasPrefix(" ") {
                rest.removeFirst()
            }
            value = rest
        } else {
            field = line
            value = ""
        }

        switch field {
        case "event":
            eventName = value
        case "data":
            dataLines.append(value)
        case "id":
            if !value.contains("\0") {
                hasExplicitId = true
                explicitId = value
            }
        default:
            // `retry:` and unknown fields are ignored.
            break
        }
        return nil
    }

    /// Dispatches a buffered event. An incomplete event without a trailing blank
    /// line is discarded, matching the SSE specification.
    private mutating func dispatch() -> SSERawEvent? {
        defer {
            eventName = nil
            dataLines.removeAll(keepingCapacity: true)
            hasExplicitId = false
            explicitId = nil
        }
        guard !dataLines.isEmpty else { return nil }
        if hasExplicitId {
            if let value = explicitId, !value.isEmpty {
                lastEventId = value
            } else {
                lastEventId = nil
            }
        }
        return SSERawEvent(
            event: eventName ?? "message",
            id: lastEventId,
            data: dataLines.joined(separator: "\n")
        )
    }
}

/// A decoded SSE event from `/sessions/{sid}/events`. The contract only emits
/// `snapshot` and `update`, both carrying the same snapshot payload as `/snapshot`.
public struct SessionEvent: Sendable, Equatable, Hashable {
    public enum Kind: String, Sendable, Equatable, Hashable {
        case snapshot
        case update
    }

    public let kind: Kind
    public let event: String
    public let id: String?
    public let data: String
    public let snapshot: SessionSnapshot

    public init(kind: Kind, event: String? = nil, id: String? = nil, data: String = "", snapshot: SessionSnapshot) {
        self.kind = kind
        self.event = event ?? kind.rawValue
        self.id = id
        self.data = data
        self.snapshot = snapshot
    }
}

/// Exponential backoff with jitter for SSE reconnects.
public struct SSERetryPolicy: Sendable, Equatable {
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    public var jitterFraction: Double

    public static let `default` = SSERetryPolicy()

    public init(baseDelay: TimeInterval = 0.5, maxDelay: TimeInterval = 30, jitterFraction: Double = 0.25) {
        let safeBase = baseDelay.isFinite ? max(0, baseDelay) : 0
        let safeMax = maxDelay.isFinite ? max(safeBase, maxDelay) : safeBase
        self.baseDelay = safeBase
        self.maxDelay = safeMax
        self.jitterFraction = jitterFraction.isFinite ? min(max(0, jitterFraction), 1) : 0
    }

    /// Deterministic core used by tests: `jitterUnit` in `0...1`.
    public func delay(forAttempt attempt: Int, jitterUnit: Double) -> TimeInterval {
        let exponent = Double(max(0, attempt))
        let raw = baseDelay * pow(2, exponent)
        let capped = min(maxDelay, raw.isFinite ? raw : maxDelay)
        let unit = jitterUnit.isFinite ? min(max(0, jitterUnit), 1) : 0
        return max(0, capped * (1 - jitterFraction * unit))
    }

    public func delay(forAttempt attempt: Int) -> TimeInterval {
        delay(forAttempt: attempt, jitterUnit: Double.random(in: 0...1))
    }
}
