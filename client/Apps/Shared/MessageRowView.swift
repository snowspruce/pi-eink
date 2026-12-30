import SwiftUI
import PiKit

/// One transcript row. Equatable so that unchanged messages are skipped when a new
/// snapshot arrives (only rows whose message or display settings changed re-render).

extension Message {
    /// Plain text for copying one complete message (across markdown blocks).
    var copyableText: String {
        let source = blocks.compactMap { block -> String? in
            if case .text(let text) = block { return text }
            return nil
        }.joined(separator: "\n\n")
        let raw = source.isEmpty ? (text ?? plainText) : source
        let flat = MarkdownTextView.plainText(raw)
        return flat.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : flat
    }

    /// Whether a row has anything the Web-mobile transcript would show. Thinking,
    /// tool-call blocks and tool results are intentionally hidden; an assistant message
    /// with only those produces no row (avoiding repeated blank "agent" headers).
    var hasVisibleContent: Bool {
        switch role {
        case .tool:
            return false
        case .compaction:
            return true
        case .user, .assistant, .note, .system, .other:
            for block in blocks {
                switch block {
                case .text(let text):
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return true
                    }
                case .image:
                    return true
                case .thinking, .toolCall, .unknown:
                    continue
                }
            }
            if blocks.isEmpty {
                return !(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return false
        }
    }
}

struct MessageRow: View, Equatable {
    let message: Message
    let sessionId: String
    let scale: CGFloat
    /// Non-nil only on the current turn's assistant message while the agent is busy.
    let runningActivity: String?
    let runningActivityKind: String
    let runningActivityStartedAt: Int?
    let liveText: String
    let liveBody: String?
    let liveToolText: String?
    let completedActivity: String?
    let completedActivityElapsedMs: Int?
    let artifacts: [TurnArtifact]
    let onOpenActivity: (() -> Void)?
    let onOpenDocument: ((String) -> Void)?
    let forkDisabled: Bool
    let onFork: (() -> Void)?
    let showsFork: Bool

    init(
        message: Message,
        sessionId: String,
        scale: CGFloat,
        runningActivity: String? = nil,
        runningActivityKind: String = "",
        runningActivityStartedAt: Int? = nil,
        liveText: String = "",
        liveBody: String? = nil,
        liveToolText: String? = nil,
        completedActivity: String? = nil,
        completedActivityElapsedMs: Int? = nil,
        artifacts: [TurnArtifact] = [],
        onOpenActivity: (() -> Void)? = nil,
        onOpenDocument: ((String) -> Void)? = nil,
        forkDisabled: Bool = true,
        onFork: (() -> Void)? = nil,
        showsFork: Bool = false
    ) {
        self.message = message
        self.sessionId = sessionId
        self.scale = scale
        self.runningActivity = runningActivity
        self.runningActivityKind = runningActivityKind
        self.runningActivityStartedAt = runningActivityStartedAt
        self.liveText = liveText
        self.liveBody = liveBody
        self.liveToolText = liveToolText
        self.completedActivity = completedActivity
        self.completedActivityElapsedMs = completedActivityElapsedMs
        self.artifacts = artifacts
        self.onOpenActivity = onOpenActivity
        self.onOpenDocument = onOpenDocument
        self.forkDisabled = forkDisabled
        self.onFork = onFork
        self.showsFork = showsFork
    }

    static func == (lhs: MessageRow, rhs: MessageRow) -> Bool {
        lhs.message == rhs.message
            && lhs.sessionId == rhs.sessionId
            && lhs.scale == rhs.scale
            && lhs.runningActivity == rhs.runningActivity
            && lhs.runningActivityKind == rhs.runningActivityKind
            && lhs.runningActivityStartedAt == rhs.runningActivityStartedAt
            && lhs.liveText == rhs.liveText
            && lhs.liveBody == rhs.liveBody
            && lhs.liveToolText == rhs.liveToolText
            && lhs.completedActivity == rhs.completedActivity
            && lhs.completedActivityElapsedMs == rhs.completedActivityElapsedMs
            && lhs.artifacts == rhs.artifacts
            && lhs.forkDisabled == rhs.forkDisabled
            && lhs.showsFork == rhs.showsFork
    }

    var body: some View {
        switch message.role {
        case .user:
            UserMessageView(message: message, sessionId: sessionId, scale: scale)
        case .assistant:
            if message.hasVisibleContent {
                AssistantMessageView(
                    message: message,
                    sessionId: sessionId,
                    scale: scale,
                    runningActivity: runningActivity,
                    runningActivityKind: runningActivityKind,
                    runningActivityStartedAt: runningActivityStartedAt,
                    liveText: liveText,
                    liveBody: liveBody,
                    liveToolText: liveToolText,
                    completedActivity: completedActivity,
                    completedActivityElapsedMs: completedActivityElapsedMs,
                    artifacts: artifacts,
                    onOpenActivity: onOpenActivity,
                    onOpenDocument: onOpenDocument,
                    forkDisabled: forkDisabled,
                    onFork: onFork,
                    showsFork: showsFork
                )
            } else {
                EmptyView()
            }
        case .tool:
            // Web mobile parity: tool results are hidden; the live activity line under
            // the agent carries what is currently running.
            EmptyView()
        case .note:
            NoteMessageView(message: message, sessionId: sessionId, scale: scale)
        case .compaction:
            CompactionMessageView(message: message, scale: scale)
        case .system, .other:
            SystemMessageView(message: message, sessionId: sessionId, scale: scale)
        }
    }
}

/// Compact 44pt copy control for a complete message. Native SwiftUI text selection
/// cannot span the separate Text views used for markdown blocks/lists/tables, so this
/// is the reliable way to copy a multi-line reply.
struct MessageCopyButton: View {
    let text: String
    let messageId: String
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings
    @State private var copied = false

    var body: some View {
        Button {
            PlatformPasteboard.copy(text)
            PlatformHaptics.play(.light, tag: "copy")
            copied = true
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                copied = false
            }
        } label: {
            DSIconView(icon: copied ? .checkmark : .docOnDoc, size: .small, weight: .medium)
                .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(copied ? Color.piSuccess : Color.piTextSecondary)
        .disabled(text.isEmpty)
        .accessibilityLabel(copied ? settings.t("common.copied") : settings.t("message.copy"))
        .help(settings.t("message.copy"))
        .accessibilityIdentifier("message.copy.\(messageId)")
    }
}

// MARK: - Role bodies

struct UserMessageView: View {
    let message: Message
    let sessionId: String
    let scale: CGFloat
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            DSChatRoleHeader(
                role: .user,
                name: settings.t("role.user"),
                scale: scale,
                nameIdentifier: "user.header.\(message.id)"
            )
            .overlay(alignment: .trailing) {
                MessageCopyButton(text: message.copyableText, messageId: message.id, scale: scale)
            }
            BlocksView(message: message, sessionId: sessionId, scale: scale)
            let timeText = AppFormatting.messageTime(message.timestamp)
            if !timeText.isEmpty {
                Text(timeText)
                    .font(piFont(11, scale: scale).monospacedDigit())
                    .foregroundStyle(Color.piTextSecondary)
                    .accessibilityIdentifier("user.time.\(message.id)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(settings.t("role.user"))
    }
}

struct AssistantMessageView: View {
    let message: Message
    let sessionId: String
    let scale: CGFloat
    let runningActivity: String?
    var runningActivityKind: String = ""
    var runningActivityStartedAt: Int? = nil
    var liveText: String = ""
    var liveBody: String? = nil
    var liveToolText: String? = nil
    var completedActivity: String? = nil
    var completedActivityElapsedMs: Int? = nil
    var artifacts: [TurnArtifact] = []
    var onOpenActivity: (() -> Void)? = nil
    var onOpenDocument: ((String) -> Void)? = nil
    var forkDisabled: Bool = true
    var onFork: (() -> Void)? = nil
    var showsFork: Bool = false
    @EnvironmentObject private var settings: AppSettings

    private var liveStage: String {
        let head = (runningActivity ?? "").split(whereSeparator: { $0.isWhitespace })
            .first.map(String.init) ?? ""
        return (runningActivityKind.isEmpty ? "running" : runningActivityKind) + "|" + head
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            DSChatRoleHeader(
                role: .agent,
                name: settings.t("role.assistant"),
                scale: scale,
                nameIdentifier: "assistant.header.\(message.id)",
                running: runningActivity != nil,
                dotsIdentifier: "activity.dots",
                runningLabel: settings.t("cards.running")
            )
            .overlay(alignment: .trailing) {
                MessageCopyButton(text: message.copyableText, messageId: message.id, scale: scale)
            }
            BlocksView(message: message, sessionId: sessionId, scale: scale)
            if showsFork || (message.elapsedMs ?? -1) >= 0 {
                HStack(alignment: .center, spacing: DSSpacing.md) {
                    if let elapsedMs = message.elapsedMs, elapsedMs >= 0 {
                        Text(String(format: settings.t("assistant.elapsed"),
                                    AppFormatting.turnElapsed(milliseconds: elapsedMs,
                                                              language: settings.effectiveLanguage) as NSString))
                            .font(piFont(12, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .accessibilityIdentifier("assistant.elapsed.\(message.id)")
                    }
                    Spacer(minLength: 0)
                    if showsFork, let onFork {
                        Button(action: onFork) {
                            HStack(spacing: DSSpacing.xs) {
                                DSIconView(icon: .branch, size: .micro)
                                Text(settings.t("session.fork"))
                                    .font(piFont(11, weight: .medium, scale: scale))
                            }
                            .foregroundStyle(Color.piTextSecondary)
                            .frame(minWidth: DSHitTarget.minimum, minHeight: DSHitTarget.minimum)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(forkDisabled)
                        .accessibilityLabel(settings.t("session.fork"))
                        .accessibilityIdentifier("fork.\(message.id)")
                    }
                }
            }
            if !artifacts.isEmpty {
                TurnArtifactsView(
                    artifacts: artifacts,
                    messageId: message.id,
                    sessionId: sessionId,
                    scale: scale,
                    onOpenDocument: onOpenDocument
                )
            }
            if let runningActivity {
                LiveStatusReveal(stage: liveStage) {
                    RunningActivityLine(
                        activity: runningActivity,
                        kind: runningActivityKind,
                        startedAtMs: runningActivityStartedAt,
                        liveText: liveText,
                        liveBody: liveBody,
                        liveToolText: liveToolText,
                        onTap: onOpenActivity
                    )
                }
            } else if let completedActivity {
                RunningActivityLine(
                    activity: completedActivity,
                    kind: "",
                    startedAtMs: nil,
                    onTap: onOpenActivity,
                    isRunning: false,
                    completedElapsedMs: completedActivityElapsedMs
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private func noteClip(_ value: String, _ limit: Int) -> String {
    value.count > limit ? String(value.prefix(limit)) : value
}

private func noteXMLTag(_ name: String, in text: String) -> String? {
    let pattern = "<\(name)>(.*?)</\(name)>"
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
        return nil
    }
    let ns = text as NSString
    guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
          match.numberOfRanges > 1
    else { return nil }
    return noteUnescapeXML(ns.substring(with: match.range(at: 1)))
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

private func noteUnescapeXML(_ raw: String) -> String {
    raw
        .replacingOccurrences(of: "&lt;", with: "<")
        .replacingOccurrences(of: "&gt;", with: ">")
        .replacingOccurrences(of: "&quot;", with: "\"")
        .replacingOccurrences(of: "&apos;", with: "'")
        .replacingOccurrences(of: "&amp;", with: "&")
}

/// Structured view of a `background-task-notification` custom message. The API exposes
/// a whitelisted structured `details` object on the message; the card also keeps the
/// legacy `<background-task-notification>` XML text parser as a per-field fallback
/// because historical session rows may lack `details` (or some fields in it).
/// Priority: structured `details` field > XML text parse > default.
struct BackgroundTaskNote: Equatable {
    let status: String
    let name: String
    let id: String
    let exitCode: Int?
    let outputPath: String
    let command: String
    let error: String
    let durationMs: Int?

    var normalizedStatus: String {
        status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var isFailure: Bool {
        normalizedStatus == "failed" || normalizedStatus == "error" || normalizedStatus == "killed"
    }

    /// "Exited with code 1" only repeats the exit code already shown in the meta line;
    /// keep it out of the compact row unless it carries another error message.
    var displayError: String {
        let trimmed = error.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.range(of: #"^exited with code\s+-?\d+$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return ""
        }
        return trimmed
    }

    var mark: CardRowMark {
        CardRowMark.background(normalizedStatus)
    }

    var icon: DSIcon {
        switch normalizedStatus {
        case "completed": return .checkmark
        case "failed": return .close
        case "killed": return .stopFill
        case "running": return .ellipsis
        default: return .play
        }
    }

    @MainActor func statusLabel(_ settings: AppSettings) -> String {
        switch normalizedStatus {
        case "completed": return settings.t("cards.status.completed")
        case "failed": return settings.t("cards.status.failed")
        case "killed": return settings.t("cards.status.killed")
        case "running": return settings.t("cards.status.running")
        default: return status
        }
    }

    var displayName: String {
        if name.isEmpty { return id }
        if id.isEmpty { return name }
        return "\(name) (\(id))"
    }

    static func parse(_ text: String) -> BackgroundTaskNote? {
        let rawStatus = noteXMLTag("status", in: text)
        let rawId = noteXMLTag("task-id", in: text)
        let rawName = noteXMLTag("task-name", in: text)
        let rawOutput = noteXMLTag("output-file", in: text)
        let rawError = noteXMLTag("error", in: text)
        let rawExit = noteXMLTag("exit-code", in: text)
        guard rawStatus != nil || rawId != nil || rawName != nil || rawOutput != nil
            || rawError != nil || rawExit != nil
        else { return nil }
        return BackgroundTaskNote(
            status: (rawStatus?.isEmpty == false ? rawStatus! : "completed"),
            name: rawName ?? "",
            id: rawId ?? "",
            exitCode: rawExit.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) },
            outputPath: rawOutput ?? "",
            command: noteXMLTag("command", in: text) ?? "",
            error: rawError ?? "",
            durationMs: nil
        )
    }

    static func from(details: BackgroundTaskDetails?, text: String) -> BackgroundTaskNote? {
        let parsed = BackgroundTaskNote.parse(text)
        guard let details else { return parsed }
        func nonEmpty(_ value: String?) -> String? {
            guard let value else { return nil }
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        }
        let status = nonEmpty(details.status) ?? parsed?.status
        let name = nonEmpty(details.name) ?? parsed?.name ?? ""
        let ident = nonEmpty(details.id) ?? parsed?.id ?? ""
        let output = nonEmpty(details.outputPath) ?? parsed?.outputPath ?? ""
        let command = nonEmpty(details.command) ?? parsed?.command ?? ""
        let error = nonEmpty(details.error) ?? parsed?.error ?? ""
        let exitCode = details.exitCode ?? parsed?.exitCode
        let durationMs = details.resolvedDurationMs
        let explicitStatus = nonEmpty(status)
        let statusText = explicitStatus ?? "completed"
        let hasAny = parsed != nil || explicitStatus != nil || !name.isEmpty || !ident.isEmpty
            || !output.isEmpty || !command.isEmpty || !error.isEmpty || exitCode != nil
            || durationMs != nil
        guard hasAny else { return nil }
        return BackgroundTaskNote(
            status: statusText,
            name: name,
            id: ident,
            exitCode: exitCode,
            outputPath: output,
            command: command,
            error: error,
            durationMs: durationMs
        )
    }
}

struct SubagentNotifyRun: Equatable {
    let agent: String
    let state: String
    let durationMs: Int?

    init(agent: String, state: String, durationMs: Int? = nil) {
        self.agent = agent
        self.state = state
        self.durationMs = durationMs
    }
}

/// Structured view of a `subagent-notify` completion message. The API exposes
/// whitelisted `details.runs` (agent/status/durationMs); when absent the card falls
/// back to parsing the content header produced by pi-subagents
/// (`Background task failed: **worker**`). Successful completions stay compact;
/// failed/paused/stopped entries show the result excerpt. Priority: structured
/// `details.runs` > text header parse; the excerpt always comes from the text.
struct SubagentNotifyNote: Equatable {
    let runs: [SubagentNotifyRun]
    let excerpt: String

    var isFailure: Bool {
        if !excerpt.isEmpty { return true }
        return runs.contains { run in
            let state = run.state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return state == "failed" || state == "error" || state == "paused" || state == "stopped"
        }
    }

    static func from(details: SubagentNotifyDetails?, text: String) -> SubagentNotifyNote? {
        let parsed = SubagentNotifyNote.parse(text)
        guard let details, !details.runs.isEmpty else { return parsed }
        let runs = details.runs.map { run -> SubagentNotifyRun in
            let agent = run.agent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let state = run.status?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let duration = run.durationMs.flatMap { $0 >= 0 ? $0 : nil }
            return SubagentNotifyRun(
                agent: agent.isEmpty ? "subagent" : agent,
                state: state.isEmpty ? "completed" : state,
                durationMs: duration
            )
        }
        return SubagentNotifyNote(runs: runs, excerpt: parsed?.excerpt ?? "")
    }

    static func parse(_ content: String) -> SubagentNotifyNote? {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lines = text.components(separatedBy: "\n")
        let first = (lines.first ?? "").trimmingCharacters(in: .whitespaces)
        let body = lines.dropFirst().joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let singlePattern = #"^(?:Background task|Detached foreground task) (completed|failed|paused|stopped): \*\*(.+?)\*\*(?:\s+(\([^)]*\)))?$"#
        if let regex = try? NSRegularExpression(pattern: singlePattern),
           let match = regex.firstMatch(in: first, range: NSRange(location: 0, length: (first as NSString).length)),
           match.numberOfRanges > 2 {
            let ns = first as NSString
            let state = ns.substring(with: match.range(at: 1))
            let agent = ns.substring(with: match.range(at: 2))
            let excerpt = state == "completed" ? "" : body
            return SubagentNotifyNote(runs: [SubagentNotifyRun(agent: agent, state: state)], excerpt: excerpt)
        }

        if first.hasPrefix("Background tasks completed") {
            let pattern = #"\*\*(.+?)\*\*"#
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let ns = first as NSString
                let matches = regex.matches(in: first, range: NSRange(location: 0, length: ns.length))
                let agents = matches.compactMap { match -> String? in
                    guard match.numberOfRanges > 1 else { return nil }
                    return ns.substring(with: match.range(at: 1))
                }
                if !agents.isEmpty {
                    return SubagentNotifyNote(
                        runs: agents.map { SubagentNotifyRun(agent: $0, state: "completed") },
                        excerpt: ""
                    )
                }
            }
        }
        return nil
    }
}

private struct BackgroundTaskNoteCard: View {
    let note: BackgroundTaskNote
    let messageId: String
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xxs) {
            HStack(spacing: DSSpacing.sm) {
                HStack(spacing: DSSpacing.xs) {
                    DSIconView(icon: note.icon, size: .tiny, weight: .semibold)
                    Text(note.statusLabel(settings))
                }
                .font(piFont(12, weight: .semibold, scale: scale))
                .foregroundStyle(note.mark.color)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(note.statusLabel(settings))
                .accessibilityIdentifier("note.background.status.\(messageId)")
                if !note.displayName.isEmpty {
                    Text(note.displayName)
                        .font(piFont(note.isFailure ? 12.5 : 12, weight: note.isFailure ? .semibold : .medium, scale: scale))
                        .lineLimit(1)
                        .accessibilityIdentifier("note.background.name.\(messageId)")
                }
                Spacer(minLength: 0)
            }
            if !metaLine.isEmpty {
                Text(metaLine)
                    .font(piFont(11, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("note.background.meta.\(messageId)")
            }
            let errorText = note.displayError
            if note.isFailure, !errorText.isEmpty {
                Text(noteClip(errorText, 160) + (errorText.count > 160 ? "…" : ""))
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piDanger)
                    .lineLimit(1)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("note.background.error.\(messageId)")
            }
        }
    }

    private var metaLine: String {
        var parts: [String] = []
        if let exit = note.exitCode {
            parts.append(String(format: settings.t("cards.exit"), exit))
        }
        if let duration = note.durationMs {
            parts.append(TimeFormatting.elapsed(milliseconds: duration))
        }
        return parts.joined(separator: " · ")
    }
}

private struct SubagentNotifyNoteCard: View {
    let note: SubagentNotifyNote
    let messageId: String
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            ForEach(Array(note.runs.enumerated()), id: \.offset) { item in
                runRow(item.element, index: item.offset)
            }
            if !note.excerpt.isEmpty {
                let clipped = noteClip(note.excerpt, 900)
                let collapsible = clipped.count > 200
                Text(collapsible && !expanded ? String(clipped.prefix(200)) + "…" : clipped)
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(expanded ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("note.subagent.excerpt.\(messageId)")
                if collapsible {
                    Button {
                        expanded.toggle()
                    } label: {
                        DSLabel(
                            title: expanded ? settings.t("note.collapse") : settings.t("note.expand"),
                            icon: expanded ? .chevronUp : .chevronDown
                        )
                        .font(piFont(12, weight: .medium, scale: scale))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.piAccent)
                    .accessibilityIdentifier("note.toggle.\(messageId)")
                }
            }
        }
    }

    private func runRow(_ run: SubagentNotifyRun, index: Int) -> some View {
        let style = stateStyle(run.state)
        return HStack(spacing: DSSpacing.sm) {
            DSIconView(
                icon: style.icon,
                size: .tiny,
                weight: .semibold,
                label: settings.t(style.labelKey)
            )
            .foregroundStyle(style.color)
            .accessibilityIdentifier("note.subagent.glyph.\(messageId).\(index)")
            Text(run.agent)
                .font(piFont(12.5, weight: .semibold, scale: scale))
                .lineLimit(1)
                .accessibilityIdentifier("note.subagent.agent.\(messageId).\(index)")
            Text(AppFormatting.statusLabel(run.state, settings: settings))
                .font(piFont(12, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .accessibilityIdentifier("note.subagent.state.\(messageId).\(index)")
            if let durationMs = run.durationMs, durationMs > 0 {
                Text(TimeFormatting.elapsed(milliseconds: durationMs))
                    .font(piFont(11, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .accessibilityIdentifier("note.subagent.duration.\(messageId).\(index)")
            }
            Spacer(minLength: 0)
        }
    }

    private func stateStyle(_ state: String) -> (icon: DSIcon, color: Color, labelKey: String) {
        switch state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "completed", "complete", "done":
            return (.checkmark, .piTextSecondary, "cards.workflow.completed")
        case "failed", "error":
            return (.close, .piDanger, "cards.workflow.failed")
        case "stopped":
            return (.stopFill, .piTextSecondary, "cards.stopped")
        case "paused":
            return (.pauseFill, .piWarning, "cards.paused")
        case "running":
            return (.ellipsis, .piAccent, "cards.running")
        default:
            return (.ellipsis, .piTextSecondary, "cards.state")
        }
    }
}

/// Normalized presentation for plugin custom_message types that previously all fell
/// back to the generic "Note · customType" card. Unknown types keep the fallback.
private struct PluginNoteStyle {
    let titleKey: String
    let icon: DSIcon
    let iconColor: Color
    var titleColor: Color = .piTextSecondary

    static func style(for customType: String) -> PluginNoteStyle? {
        switch customType.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "workflow":
            return PluginNoteStyle(titleKey: "note.plugin.workflow", icon: .flowchart, iconColor: .piAccent)
        case "intercom_message":
            return PluginNoteStyle(titleKey: "note.plugin.intercom", icon: .bubbleLeftRight, iconColor: .piInfo)
        case "intercom_sent":
            return PluginNoteStyle(titleKey: "note.plugin.intercomSent", icon: .bubbleLeftRight, iconColor: .piAccent)
        case "scheduled_prompt":
            return PluginNoteStyle(titleKey: "note.plugin.scheduledPrompt", icon: .clock, iconColor: .piAccent)
        case "proposed-plan":
            return PluginNoteStyle(titleKey: "note.plugin.planMode", icon: .checklist, iconColor: .piAccent)
        case "web-search-content-ready":
            return PluginNoteStyle(titleKey: "note.plugin.webContent", icon: .globe, iconColor: .piTextSecondary)
        case "subagent-incremental-child-notify":
            return PluginNoteStyle(titleKey: "note.plugin.subagent", icon: .people, iconColor: .piTextSecondary)
        case "subagent_steering_notice":
            return PluginNoteStyle(
                titleKey: "note.plugin.subagentSteering",
                icon: .arrowDownRight,
                iconColor: .piWarning,
                titleColor: .piWarning
            )
        case "subagent_control_notice":
            return PluginNoteStyle(
                titleKey: "note.plugin.subagentAttention",
                icon: .warning,
                iconColor: .piWarning,
                titleColor: .piWarning
            )
        case "ask_user_question_result":
            return PluginNoteStyle(
                titleKey: "decision.result.title",
                icon: .checklist,
                iconColor: .piSuccess
            )
        default:
            return nil
        }
    }
}

/// Normalized pi-intercom incoming message. Uses the whitelisted API `details`
/// (`fromName/fromCwd/bodyText/replyCommand/expectsReply`) when available, and parses
/// the legacy markdown envelope (`**From ...**`, `_id ..._`, reply instruction) when
/// historical rows predate structured details.
struct IntercomMessageNote: Equatable {
    let fromName: String
    let fromCwd: String
    let bodyText: String
    let replyCommand: String
    let expectsReply: Bool
    let replied: Bool

    static func from(details: IntercomMessageDetails?, text: String) -> IntercomMessageNote {
        if let details {
            let structuredBody = (details.bodyText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = parsedLegacy(text)
            return IntercomMessageNote(
                fromName: details.fromName ?? fallback.fromName,
                fromCwd: details.fromCwd ?? fallback.fromCwd,
                bodyText: structuredBody.isEmpty ? (fallback.bodyText.isEmpty ? text : fallback.bodyText) : structuredBody,
                replyCommand: details.replyCommand ?? fallback.replyCommand,
                expectsReply: details.expectsReply || !(details.replyCommand ?? "").isEmpty || fallback.expectsReply,
                replied: details.replied
            )
        }
        return parsedLegacy(text)
    }

    private static func parsedLegacy(_ text: String) -> IntercomMessageNote {
        let chunks = text.components(separatedBy: "\n\n")
        var fromName = ""
        var fromCwd = ""
        var replyCommand = ""
        var bodyParts: [String] = []
        for raw in chunks {
            let chunk = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if chunk.isEmpty { continue }
            if fromName.isEmpty, chunk.hasPrefix("**From ") {
                var rest = String(chunk.dropFirst("**From ".count))
                if let close = rest.range(of: "**") {
                    fromName = String(rest[..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let tail = String(rest[close.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if tail.hasPrefix("("), tail.hasSuffix(")") {
                        fromCwd = String(tail.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                continue
            }
            if chunk.hasPrefix("To reply, use the intercom tool") {
                if let colon = chunk.range(of: "intercom tool:") {
                    replyCommand = String(chunk[colon.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                continue
            }
            if chunk.hasPrefix("_id ") || (chunk.hasPrefix("_") && chunk.hasSuffix("_") && chunk.contains(" · ")) {
                continue
            }
            bodyParts.append(chunk)
        }
        let body = bodyParts.joined(separator: "\n\n")
        return IntercomMessageNote(
            fromName: fromName,
            fromCwd: fromCwd,
            bodyText: body,
            replyCommand: replyCommand,
            expectsReply: !replyCommand.isEmpty,
            replied: false
        )
    }
}

/// Dedicated intercom note card: sender/meta in a quiet header, the full message body
/// rendered as Markdown (structured interview questions/options are visible without a
/// 280-char plain-text preview that used to hide them), and a reply-requested badge.
private struct IntercomMessageNoteCard: View {
    let note: IntercomMessageNote
    let messageId: String
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings

    private var senderText: String {
        let name = note.fromName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "" }
        return String(format: settings.t("note.intercom.from"), name)
    }

    private var cwdText: String {
        note.fromCwd.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            HStack(spacing: DSSpacing.xs) {
                DSIconView(icon: .bubbleLeftRight, size: .tiny)
                    .foregroundStyle(Color.piInfo)
                Text(settings.t("note.plugin.intercom"))
                    .font(piFont(11, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("note.title.\(messageId)")
                if note.expectsReply && !note.replied {
                    StatusBadge(text: settings.t("note.intercom.replyExpected"), color: .piWarning)
                        .accessibilityIdentifier("note.intercom.reply.\(messageId)")
                }
                Spacer(minLength: 0)
            }
            if !senderText.isEmpty {
                Text(senderText)
                    .font(piFont(13, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineLimit(1)
                    .accessibilityIdentifier("note.intercom.meta.\(messageId)")
            }
            if !cwdText.isEmpty {
                Text(cwdText)
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("note.intercom.fromCwd.\(messageId)")
            }
            if !note.bodyText.isEmpty {
                MarkdownTextView(text: note.bodyText, scale: scale)
                    .accessibilityIdentifier("note.intercom.body.\(messageId)")
            }
        }
        .padding(DSSpacing.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.field)
    }
}

/// Normalized outgoing pi-intercom send (`custom/intercom_sent` entry).
private struct IntercomSentNote: Equatable {
    let toName: String
    let bodyText: String
}

/// Outgoing intercom send card: shows who it was sent to and the full message body,
/// matching the incoming Intercom card on the sender side.
private struct IntercomSentNoteCard: View {
    let note: IntercomSentNote
    let messageId: String
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings

    private var toText: String {
        let to = note.toName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !to.isEmpty else { return "" }
        return String(format: settings.t("note.intercom.to"), to)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            HStack(spacing: DSSpacing.xs) {
                DSIconView(icon: .bubbleLeftRight, size: .tiny)
                    .foregroundStyle(Color.piAccent)
                Text(settings.t("note.plugin.intercomSent"))
                    .font(piFont(11, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("note.title.\(messageId)")
                Spacer(minLength: 0)
            }
            if !toText.isEmpty {
                Text(toText)
                    .font(piFont(13, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineLimit(1)
                    .accessibilityIdentifier("note.intercom.to.\(messageId)")
            }
            if !note.bodyText.isEmpty {
                MarkdownTextView(text: note.bodyText, scale: scale)
                    .accessibilityIdentifier("note.intercom.body.\(messageId)")
            }
        }
        .padding(DSSpacing.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.field)
    }
}

/// Visible decision result for ask_user_question (or compatible option prompt) tool
/// results, so answered choices stay readable in the transcript instead of vanishing
/// when the pending question card closes.
private struct AskDecisionNoteCard: View {
    let details: AskDecisionDetails
    let messageId: String
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings

    private var sortedAnswers: [AskDecisionAnswer] {
        details.answers.sorted { ($0.questionIndex ?? 0) < ($1.questionIndex ?? 0) }
    }

    private var failed: Bool {
        details.cancelled || (details.error?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
    }

    private func answerText(_ answer: AskDecisionAnswer) -> String {
        let kind = (answer.kind ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if kind == "multi" {
            var picks = answer.selected
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if let custom = answer.answer?.trimmingCharacters(in: .whitespacesAndNewlines),
               !custom.isEmpty {
                picks.append(custom)
            }
            return picks.isEmpty ? settings.t("decision.result.notAnswered") : picks.joined(separator: "、")
        }
        if let text = answer.answer?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return text
        }
        return settings.t("decision.result.notAnswered")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            HStack(spacing: DSSpacing.xs) {
                DSIconView(icon: failed ? .warning : .checkmark, size: .tiny)
                    .foregroundStyle(failed ? Color.piWarning : Color.piSuccess)
                Text(settings.t("decision.result.title"))
                    .font(piFont(11, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("note.title.\(messageId)")
                Spacer(minLength: 0)
            }
            if details.cancelled {
                Text(settings.t("decision.result.cancelled"))
                    .font(piFont(14, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("decision.result.cancelled.\(messageId)")
            }
            if let error = details.error?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
                Text("\(settings.t("decision.result.failed")): \(error)")
                    .font(piFont(13, scale: scale))
                    .foregroundStyle(Color.piWarning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("decision.result.error.\(messageId)")
            }
            ForEach(Array(sortedAnswers.enumerated()), id: \.offset) { index, answer in
                VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                    if let question = answer.question?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !question.isEmpty {
                        Text(question)
                            .font(piFont(13, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: DSSpacing.xs) {
                        DSIconView(icon: .checkmark, size: .tiny)
                            .foregroundStyle(Color.piSuccess)
                        Text(answerText(answer))
                            .font(piFont(15, weight: .medium, scale: scale))
                            .foregroundStyle(Color.piTextPrimary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let notes = answer.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !notes.isEmpty {
                        Text("✎ \(notes)")
                            .font(piFont(12, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("decision.result.answer.\(messageId).\(answer.questionIndex ?? index)")
            }
            if !details.unanswered.isEmpty {
                Text(String(format: settings.t("decision.result.unanswered"),
                            details.unanswered.count))
                    .font(piFont(13, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .accessibilityIdentifier("decision.result.unanswered.\(messageId)")
            }
            if let globalNote = details.globalNote?.trimmingCharacters(in: .whitespacesAndNewlines),
               !globalNote.isEmpty {
                Text("✎ \(globalNote)")
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DSSpacing.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.field)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("decision.result.\(messageId)")
    }
}

struct NoteMessageView: View {
    let message: Message
    let sessionId: String
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings
    @State private var expanded = false

    private var noteType: String {
        (message.customType ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var pluginStyle: PluginNoteStyle? {
        PluginNoteStyle.style(for: noteType)
    }

    var body: some View {
        if let decision = askDecisionDetails {
            AskDecisionNoteCard(details: decision, messageId: message.id, scale: scale)
                .padding(.vertical, DSSpacing.xxs)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let note = intercomSentNote {
            IntercomSentNoteCard(note: note, messageId: message.id, scale: scale)
                .padding(.vertical, DSSpacing.xxs)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let note = intercomNote {
            IntercomMessageNoteCard(note: note, messageId: message.id, scale: scale)
                .padding(.vertical, DSSpacing.xxs)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let note = backgroundNote {
            BackgroundTaskNoteCard(note: note, messageId: message.id, scale: scale)
                .padding(.vertical, DSSpacing.xxs)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let note = subagentNote {
            SubagentNotifyNoteCard(note: note, messageId: message.id, scale: scale)
                .padding(.vertical, DSSpacing.xxs)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    DSIconView(icon: pluginStyle?.icon ?? .bellBadge, size: .tiny)
                        .foregroundStyle(pluginStyle?.iconColor ?? Color.piTextSecondary)
                    Text(noteTitle)
                        .font(piFont(11, weight: .semibold, scale: scale))
                        .foregroundStyle(pluginStyle?.titleColor ?? Color.piTextSecondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("note.title.\(message.id)")
                    Spacer(minLength: 0)
                }
                noteBody
            }
            .padding(DSSpacing.cardInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dsSurface(Color.piSurface, cornerRadius: DSRadius.field)
        }
    }

    private var askDecisionDetails: AskDecisionDetails? {
        guard noteType == "ask_user_question_result" else { return nil }
        if case .askDecision(let value)? = message.details { return value }
        return nil
    }

    private var intercomSentNote: IntercomSentNote? {
        guard noteType == "intercom_sent" else { return nil }
        var toName = ""
        var bodyText = ""
        if case .intercomSent(let value)? = message.details {
            toName = (value.toName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            bodyText = (value.bodyText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if bodyText.isEmpty {
            bodyText = message.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !toName.isEmpty || !bodyText.isEmpty else { return nil }
        return IntercomSentNote(toName: toName, bodyText: bodyText)
    }

    private var intercomNote: IntercomMessageNote? {
        guard noteType == "intercom_message" else { return nil }
        var details: IntercomMessageDetails?
        if case .intercom(let value)? = message.details { details = value }
        return IntercomMessageNote.from(details: details, text: message.plainText)
    }

    private var backgroundNote: BackgroundTaskNote? {
        guard noteType == "background-task-notification" else { return nil }
        var details: BackgroundTaskDetails?
        if case .backgroundTask(let value)? = message.details { details = value }
        return BackgroundTaskNote.from(details: details, text: message.plainText)
    }

    private var subagentNote: SubagentNotifyNote? {
        guard noteType == "subagent-notify" else { return nil }
        var details: SubagentNotifyDetails?
        if case .subagentNotify(let value)? = message.details { details = value }
        return SubagentNotifyNote.from(details: details, text: message.plainText)
    }

    @ViewBuilder
    private var noteBody: some View {
        if message.plainText.count > 280 && !expanded {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                Text(String(message.plainText.prefix(280)) + "…")
                    .font(piFont(15, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("note.excerpt.\(message.id)")
                Button {
                    expanded = true
                } label: {
                    DSLabel(title: settings.t("note.expand"), icon: .chevronDown)
                        .font(piFont(12, weight: .medium, scale: scale))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.piAccent)
                .accessibilityIdentifier("note.toggle.\(message.id)")
            }
        } else {
            BlocksView(message: message, sessionId: sessionId, scale: scale)
        }
    }

    private var noteTitle: String {
        let type = noteType
        if let key = pluginStyle?.titleKey {
            return settings.t(key)
        }
        switch type {
        case "subagent-notify":
            return settings.t("note.subagent")
        case "background-task-notification":
            return settings.t("note.background")
        default:
            if type.isEmpty { return settings.t("role.note") }
            return "\(settings.t("role.note")) · \(type)"
        }
    }
}

struct CompactionMessageView: View {
    let message: Message
    let scale: CGFloat
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.piReduceMotion) private var reduceMotion
    @State private var expanded = false

    private var summary: String {
        message.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isBranchSummary: Bool {
        message.compaction?.kind == "branchSummary"
    }

    private var title: String {
        isBranchSummary
            ? settings.t("message.branchSummary.title")
            : settings.t("message.compaction.title")
    }

    private var tokensText: String? {
        guard let tokens = message.compaction?.tokensBefore, tokens > 0 else { return nil }
        return String(format: settings.t("message.compaction.tokens"), UsageFormatting.humanTokens(tokens))
    }

    var body: some View {
        if summary.isEmpty || message.compaction == nil {
            legacyLine
        } else {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                Button {
                    piWithAnimation(reduceMotion) { expanded.toggle() }
                    PlatformHaptics.play(.selection, tag: "compaction.toggle")
                } label: {
                    HStack(spacing: DSSpacing.sm) {
                        DSIconView(icon: isBranchSummary ? .flowchart : .compact, size: .small)
                            .foregroundStyle(Color.piTextSecondary)
                        Text(title)
                            .font(piFont(12, weight: .semibold, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                        if let tokensText {
                            Text(tokensText)
                                .font(piFont(11, scale: scale))
                                .foregroundStyle(Color.piTextSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        DSIconView(icon: expanded ? .chevronDown : .chevronRight, size: .tiny)
                            .foregroundStyle(Color.piTextSecondary)
                    }
                    .frame(minHeight: DSHitTarget.minimum)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tokensText.map { "\(title), \($0)" } ?? title)
                .accessibilityValue(expanded ? settings.t("common.expanded") : settings.t("common.collapsed"))
                .accessibilityIdentifier("message.compaction.toggle.\(message.id)")

                if expanded {
                    MarkdownTextView(text: summary, scale: scale)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(DSSpacing.lg)
                        .dsSurface(Color.piSurface, cornerRadius: DSRadius.cardCompact)
                        .accessibilityIdentifier("message.compaction.summary.\(message.id)")
                }
            }
            .padding(.vertical, DSSpacing.xxs)
        }
    }

    private var legacyLine: some View {
        HStack(spacing: DSSpacing.md) {
            line
            DSLabel(title: settings.t("message.compaction.body"), icon: .compact)
                .font(piFont(11, weight: .medium, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .fixedSize()
            line
        }
        .padding(.vertical, DSSpacing.xs)
        .accessibilityElement(children: .combine)
    }

    private var line: some View {
        Rectangle()
            .fill(Color.piSeparator)
            .frame(height: 1)
    }
}

struct SystemMessageView: View {
    let message: Message
    let sessionId: String
    let scale: CGFloat

    var body: some View {
        BlocksView(message: message, sessionId: sessionId, scale: scale)
            .padding(.horizontal, DSSpacing.xs)
    }
}

// MARK: - Blocks

struct BlocksView: View {
    let message: Message
    let sessionId: String
    let scale: CGFloat

    var body: some View {
        let blocks = message.blocks
        if blocks.isEmpty {
            fallbackText
        } else {
            VStack(alignment: .leading, spacing: DSSpacing.md) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { item in
                    blockView(item.element, index: item.offset)
                }
            }
        }
    }

    @ViewBuilder
    private var fallbackText: some View {
        let text = message.plainText.isEmpty ? (message.text ?? "") : message.plainText
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            MarkdownTextView(text: text, scale: scale)
        }
    }

    @ViewBuilder
    private func blockView(_ block: MessageBlock, index: Int) -> some View {
        switch block {
        case .text(let text):
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                MarkdownTextView(text: text, scale: scale)
            }
        case .thinking, .toolCall, .unknown:
            // Web mobile default hides detailed thinking and tool call content; the
            // one-line live activity under the agent replaces them.
            EmptyView()
        case .image(let mime, let url):
            AttachmentImageView(
                sessionId: sessionId,
                entryId: message.id,
                blockIndex: index,
                mime: mime,
                url: url,
                scale: scale
            )
        }
    }
}

// MARK: - Images in transcript

struct AttachmentImageView: View {
    let sessionId: String
    let entryId: String
    let blockIndex: Int
    let mime: String
    let url: String
    let scale: CGFloat

    @EnvironmentObject private var imageLoader: ImageLoader
    @EnvironmentObject private var settings: AppSettings

    @State private var image: PlatformImage?
    @State private var fullImage: PlatformImage?
    @State private var phase: LoadPhase = .idle
    @State private var showFullscreen = false

    enum LoadPhase: Equatable {
        case idle
        case loading
        case loaded
        case failed
    }

    private var taskKey: String {
        "\(sessionId)|\(entryId)|\(blockIndex)"
    }

    var body: some View {
        Group {
            switch phase {
            case .loaded:
                if let image {
                    thumbnailButton(image)
                } else {
                    failedPlaceholder
                }
            case .failed:
                failedPlaceholder
            case .idle, .loading:
                loadingPlaceholder
            }
        }
        .task(id: taskKey) { await load() }
        .modifier(
            FullscreenImagePresentation(
                isPresented: $showFullscreen,
                image: fullImage ?? image,
                settings: settings
            )
        )
    }

    private func thumbnailButton(_ image: PlatformImage) -> some View {
        Button {
            showFullscreen = true
            let loader = imageLoader
            let entry = entryId
            let index = blockIndex
            Task {
                if let full = await loader.loadFull(entryId: entry, blockIndex: index) {
                    fullImage = full
                }
            }
        } label: {
            Image(platformImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 280, maxHeight: 320)
                .clipShape(RoundedRectangle(cornerRadius: DSRadius.cardCompact, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(settings.t("message.image.label"))
        .accessibilityHint(settings.t("a11y.message.image.hint"))
        .accessibilityIdentifier("message.image.\(entryId).\(blockIndex)")
    }

    private var loadingPlaceholder: some View {
        DSMediaPlaceholder(
            showsProgress: true,
            text: settings.t("message.image.loading"),
            identifier: "message.image.loading.\(entryId).\(blockIndex)"
        )
    }

    private var failedPlaceholder: some View {
        DSMediaPlaceholder(
            icon: .photoFailed,
            text: settings.t("message.image.failed"),
            detail: settings.t("message.image.retry"),
            action: { reload() },
            accessibilityLabel: settings.t("message.image.failed"),
            identifier: "message.image.failed.\(entryId).\(blockIndex)"
        )
    }

    private func load() async {
        if let cached = imageLoader.cached(entryId: entryId, blockIndex: blockIndex) {
            image = cached
            phase = .loaded
            return
        }
        phase = .loading
        let loaded = await imageLoader.load(entryId: entryId, blockIndex: blockIndex)
        if Task.isCancelled { return }
        if let loaded {
            image = loaded
            phase = .loaded
        } else {
            phase = .failed
        }
    }

    private func reload() {
        phase = .loading
        Task {
            let loaded = await imageLoader.load(entryId: entryId, blockIndex: blockIndex)
            if let loaded {
                image = loaded
                phase = .loaded
            } else {
                phase = .failed
            }
        }
    }
}
