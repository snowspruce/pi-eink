import Foundation

/// Time and duration formatting that matches the viewer/bridge conventions.
public enum TimeFormatting {
    /// Running durations are floored into 5 s buckets so UI timers do not trigger
    /// repaints on every second.
    public static let runningBucketMilliseconds = 5_000

    public static func floorToRunningBucket(milliseconds: Int) -> Int {
        guard milliseconds > 0 else { return 0 }
        return (milliseconds / runningBucketMilliseconds) * runningBucketMilliseconds
    }

    public static func floorToRunningBucket(seconds: TimeInterval) -> TimeInterval {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return (seconds / 5).rounded(.down) * 5
    }

    /// `MM:SS`, with minutes continuing past 59 like the viewer (`%02d:%02d`).
    public static func elapsed(milliseconds: Int) -> String {
        let totalSeconds = max(0, milliseconds) / 1000
        return String(format: "%02d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    public static func elapsed(seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "00:00" }
        return elapsed(milliseconds: Int((max(0, seconds) * 1000).rounded()))
    }

    /// 5 s-bucketed running duration for a still-active task started at `start`.
    public static func runningElapsed(startMilliseconds: Int?, nowMilliseconds: Int) -> Int {
        guard let start = startMilliseconds, start > 0 else { return 0 }
        return floorToRunningBucket(milliseconds: max(0, nowMilliseconds - start))
    }

    /// Human-input timestamp shown under the message: `HH:mm` today, `MM-dd HH:mm`
    /// earlier this year, `yyyy-MM-dd HH:mm` before that. 24h clock, digits only so the
    /// zh/en rendering is identical. Empty when the timestamp is missing/<=0.
    public static func messageTimestamp(milliseconds: Int?, now: Date = Date(),
                                         calendar: Calendar = .current) -> String {
        guard let ms = milliseconds, ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        // Pure component math: no DateFormatter allocation per row (this runs while
        // scrolling the transcript), thread-safe, and locale-independent digits.
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        if calendar.isDate(date, inSameDayAs: now) {
            return time
        }
        let sameYear = parts.year == calendar.component(.year, from: now)
        let day = sameYear
            ? String(format: "%02d-%02d", parts.month ?? 1, parts.day ?? 1)
            : String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
        return day + " " + time
    }
}

/// Token/cost/context formatting shared by cards and the session footer.
public enum UsageFormatting {
    /// Compact workflow/subagent token style: `850t`, `1.5kt`, `12kt` (empty for <= 0).
    public static func tokens(_ value: Int) -> String {
        guard value > 0 else { return "" }
        if value < 1_000 {
            return "\(value)t"
        }
        let thousands = Double(value) / 1_000
        if thousands < 10 {
            return String(format: "%.1fkt", thousands)
        }
        return String(format: "%.0fkt", thousands)
    }

    /// Footer token style: `950`, `12k`, `1.2M`.
    public static func humanTokens(_ value: Int) -> String {
        let number = Double(max(0, value))
        if number >= 1_000_000 {
            return String(format: "%.1fM", number / 1_000_000)
        }
        if number >= 1_000 {
            return String(format: "%.0fk", number / 1_000)
        }
        return "\(max(0, value))"
    }

    /// `$0.004` under a cent, `$0.42` above (empty for <= 0).
    public static func cost(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "" }
        return value < 0.01 ? String(format: "$%.3f", value) : String(format: "$%.2f", value)
    }

    public static func percent(_ value: Double) -> String {
        guard value.isFinite else { return "0%" }
        return String(format: "%.0f%%", value)
    }

    /// Footer usage pair: `↑1.2k ↓300`.
    public static func usage(_ usage: Usage) -> String {
        "↑\(humanTokens(usage.input)) ↓\(humanTokens(usage.output))"
    }

    /// `12k/100k · 12%`.
    public static func context(_ context: ContextUsage) -> String {
        "\(humanTokens(context.tokens))/\(humanTokens(context.window)) · \(percent(context.percent))"
    }
}

/// 5 s tick helper: bucket alignment plus a cancellable AsyncStream of ticks.
public enum Tick {
    public static let interval: TimeInterval = 5
    public static let intervalNanoseconds: UInt64 = 5_000_000_000

    /// Floors a date to the start of its 5 s bucket.
    public static func bucket(_ date: Date, interval: TimeInterval = Tick.interval) -> Date {
        guard interval.isFinite, interval > 0 else { return date }
        let reference = date.timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (reference / interval).rounded(.down) * interval)
    }

    /// Emits a tick immediately (optional) and then every `interval` seconds.
    /// Cancelling the consuming task terminates the stream.
    public static func stream(
        interval: TimeInterval = Tick.interval,
        emitImmediately: Bool = true
    ) -> AsyncStream<Date> {
        let safeInterval = interval.isFinite && interval > 0 ? interval : Tick.interval
        let nanos = UInt64(max(0.001, safeInterval) * 1_000_000_000)
        return AsyncStream<Date> { continuation in
            let task = Task {
                if emitImmediately {
                    continuation.yield(Date())
                }
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(nanoseconds: nanos)
                    } catch {
                        break
                    }
                    if Task.isCancelled { break }
                    continuation.yield(Date())
                }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }
}
