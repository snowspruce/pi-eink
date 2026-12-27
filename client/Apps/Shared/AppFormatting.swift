import Foundation
import PiKit

enum AppFormatting {
    /// Formats a session's `updatedAt` string. The server returns ISO-8601 for finished
    /// sessions and bridge-provided strings for live ones, so fall back to the raw value.
    static func sessionTime(_ raw: String, language: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var parsed: Date?
        if let numeric = Double(trimmed), numeric > 0 {
            let seconds = numeric > 1_000_000_000_000 ? numeric / 1000 : numeric
            parsed = Date(timeIntervalSince1970: seconds)
        }
        if parsed == nil {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            parsed = formatter.date(from: trimmed)
            if parsed == nil {
                formatter.formatOptions = [.withInternetDateTime]
                parsed = formatter.date(from: trimmed)
            }
        }
        guard let date = parsed else { return trimmed }
        let relative = RelativeDateTimeFormatter()
        relative.locale = Locale(identifier: language == "zh" ? "zh_Hans_CN" : "en_US")
        relative.unitsStyle = .short
        return relative.localizedString(for: date, relativeTo: Date())
    }

    /// Localized label for task/subagent/bridge status strings used across notes/cards.
    @MainActor static func statusLabel(_ raw: String, settings: AppSettings) -> String {
        let state = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch state {
        case "completed", "complete", "done":
            return settings.t("cards.status.completed")
        case "failed", "error":
            return settings.t("cards.status.failed")
        case "killed":
            return settings.t("cards.status.killed")
        case "running", "active", "in_progress", "in-progress":
            return settings.t("cards.status.running")
        case "stopped", "cancelled", "canceled":
            return settings.t("cards.stopped")
        case "paused":
            return settings.t("cards.paused")
        default:
            return raw
        }
    }

    static func nowMilliseconds() -> Int {
        Int(Date().timeIntervalSince1970 * 1000)
    }

    /// Timestamp shown under a human input message (`HH:mm` today, `MM-dd HH:mm` older,
    /// `yyyy-MM-dd HH:mm` previous years).
    static func messageTime(_ milliseconds: Int?) -> String {
        TimeFormatting.messageTimestamp(milliseconds: milliseconds)
    }

    /// 5 s-bucketed duration string (`MM:SS`).
    static func duration(milliseconds: Int) -> String {
        TimeFormatting.elapsed(milliseconds: TimeFormatting.floorToRunningBucket(milliseconds: milliseconds))
    }

    /// Completed-turn duration shown under the final assistant reply: `12s` /
    /// `1m23s` / `1h2m` (zh: `12 秒` / `1 分 23 秒` / `1 小时 2 分`), floored to 1 s.
    static func turnElapsed(milliseconds: Int, language: String) -> String {
        let zh = language == "zh"
        let seconds = max(1, max(0, milliseconds) / 1000)
        if seconds < 60 { return zh ? "\(seconds) 秒" : "\(seconds)s" }
        let minutes = seconds / 60
        let secs = seconds % 60
        if minutes < 60 { return zh ? "\(minutes) 分 \(secs) 秒" : "\(minutes)m\(secs)s" }
        let hours = minutes / 60
        return zh ? "\(hours) 小时 \(minutes % 60) 分" : "\(hours)h\(minutes % 60)m"
    }

    static func durationText(ms: Int, startTime: Int?, endTime: Int?, running: Bool, nowMilliseconds: Int) -> String {
        if running {
            let start = startTime ?? endTime ?? 0
            guard start > 0 else { return TimeFormatting.elapsed(milliseconds: ms) }
            return TimeFormatting.elapsed(
                milliseconds: TimeFormatting.runningElapsed(startMilliseconds: start, nowMilliseconds: nowMilliseconds)
            )
        }
        if let start = startTime, let end = endTime, start > 0, end > start {
            return TimeFormatting.elapsed(milliseconds: TimeFormatting.floorToRunningBucket(milliseconds: end - start))
        }
        return TimeFormatting.elapsed(milliseconds: TimeFormatting.floorToRunningBucket(milliseconds: ms))
    }

    /// One-line summary of tool-call arguments for the collapsed tool chip.
    static func toolSummary(_ arguments: String, maxLength: Int = 96) -> String {
        let raw = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        var summary = raw
        if let data = raw.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let preferredKeys = ["command", "path", "file_path", "filePath", "query", "pattern", "url", "prompt", "target", "label"]
            var picked: String?
            for key in preferredKeys {
                if let value = object[key] as? String, !value.isEmpty {
                    picked = "\(key): \(value)"
                    break
                }
            }
            if picked == nil, let first = object.keys.sorted().first, let value = object[first] {
                if let string = value as? String {
                    picked = "\(first): \(string)"
                } else {
                    picked = "\(first): \(value)"
                }
            }
            if let picked {
                summary = picked
            }
        }
        summary = summary.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
        if summary.count > maxLength {
            summary = String(summary.prefix(maxLength)) + "…"
        }
        return summary
    }

    /// Pretty-prints JSON arguments when possible, otherwise returns the raw string.
    static func prettyArguments(_ arguments: String) -> String {
        let raw = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              JSONSerialization.isValidJSONObject(object),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: pretty, encoding: .utf8)
        else {
            return arguments
        }
        return text
    }

    static func modelShortName(_ model: String) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let slash = trimmed.lastIndex(of: "/") {
            return String(trimmed[trimmed.index(after: slash)...])
        }
        return trimmed
    }
}
