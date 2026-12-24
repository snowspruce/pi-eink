import SwiftUI
import PiKit

/// One transcript row. Equatable so that unchanged messages are skipped when a new
/// snapshot arrives (only rows whose message or display settings changed re-render).
struct MessageRow: View, Equatable {
    let message: Message
    let sessionId: String
    let showThinking: Bool
    let scale: CGFloat

    static func == (lhs: MessageRow, rhs: MessageRow) -> Bool {
        lhs.message == rhs.message
            && lhs.sessionId == rhs.sessionId
            && lhs.showThinking == rhs.showThinking
            && lhs.scale == rhs.scale
    }

    var body: some View {
        switch message.role {
        case .user:
            UserMessageView(message: message, sessionId: sessionId, scale: scale)
        case .assistant:
            AssistantMessageView(message: message, sessionId: sessionId, showThinking: showThinking, scale: scale)
        case .tool:
            ToolMessageView(message: message, sessionId: sessionId, scale: scale)
        case .note:
            NoteMessageView(message: message, sessionId: sessionId, scale: scale)
        case .compaction:
            CompactionMessageView(scale: scale)
        case .system, .other:
            SystemMessageView(message: message, sessionId: sessionId, scale: scale)
        }
    }
}

extension Message {
    /// Plain text shared from a message row: non-empty text blocks (including code
    /// fences and tool result text), falling back to inline note text.
    var shareableText: String? {
        let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return plainText
    }
}

/// Compact message-level share control. Hidden by callers when the message has no
/// shareable text (for example image-only messages).
struct MessageShareLink: View {
    let text: String
    let messageId: String
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        ShareLink(item: text) {
            Image(systemName: "square.and.arrow.up")
                .font(piFont(11, weight: .medium, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(settings.t("message.share"))
        .accessibilityHint(settings.t("a11y.message.share.hint"))
        .accessibilityIdentifier("msg.share.\(messageId)")
    }
}

// MARK: - Role bodies

struct UserMessageView: View {
    let message: Message
    let sessionId: String
    let scale: CGFloat
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Spacer(minLength: 44)
            VStack(alignment: .leading, spacing: 6) {
                BlocksView(
                    message: message,
                    sessionId: sessionId,
                    allowThinking: false,
                    showThinking: false,
                    scale: scale
                )
                if let shareText = message.shareableText {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        MessageShareLink(text: shareText, messageId: message.id, scale: scale)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.accentColor.opacity(0.13))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(settings.t("role.user"))
    }
}

struct AssistantMessageView: View {
    let message: Message
    let sessionId: String
    let showThinking: Bool
    let scale: CGFloat
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "sparkle")
                    .font(.system(size: 9 * scale))
                    .foregroundStyle(Color.accentColor)
                Text(settings.t("role.assistant"))
                    .font(piFont(11, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                Spacer(minLength: 0)
                if let shareText = message.shareableText {
                    MessageShareLink(text: shareText, messageId: message.id, scale: scale)
                }
            }
            BlocksView(
                message: message,
                sessionId: sessionId,
                allowThinking: true,
                showThinking: showThinking,
                scale: scale
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ToolMessageView: View {
    let message: Message
    let sessionId: String
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.piReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if expanded || !canCollapse {
                BlocksView(
                    message: message,
                    sessionId: sessionId,
                    allowThinking: false,
                    showThinking: false,
                    scale: scale
                )
            } else {
                collapsedText
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.piSurface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(message.isError ? Color.red.opacity(0.45) : Color.piSeparator.opacity(0.5), lineWidth: 1)
        )
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: message.isError ? "exclamationmark.triangle.fill" : "wrench.and.screwdriver.fill")
                .font(.caption)
                .foregroundStyle(message.isError ? Color.red : Color.secondary)
            Text(toolTitle)
                .font(piFont(12, weight: .semibold, scale: scale))
                .foregroundStyle(message.isError ? Color.red : Color.secondary)
                .lineLimit(1)
            if message.isError {
                StatusBadge(text: settings.t("role.toolError"), color: .red)
            }
            Spacer(minLength: 0)
            if let shareText = message.shareableText {
                MessageShareLink(text: shareText, messageId: message.id, scale: scale)
            }
            if canCollapse {
                Button {
                    piWithAnimation(reduceMotion) { expanded.toggle() }
                } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(Color.piTextSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? settings.t("common.close") : settings.t("message.toolArgs"))
                .accessibilityValue(expanded ? settings.t("common.expanded") : settings.t("common.collapsed"))
            }
        }
    }

    private var collapsedText: some View {
        Text(String(fullText.prefix(600)) + (fullText.count > 600 ? "…" : ""))
            .font(.system(size: 12.5 * scale, design: .monospaced))
            .foregroundStyle(Color.piTextSecondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var toolTitle: String {
        let base = settings.t("role.tool")
        if let name = message.name, !name.isEmpty {
            return "\(base) · \(name)"
        }
        return base
    }

    private var textBlocks: [String] {
        message.blocks.compactMap { block -> String? in
            if case .text(let text) = block { return text }
            return nil
        }
    }

    private var fullText: String {
        let joined = textBlocks.joined(separator: "\n")
        if !joined.isEmpty { return joined }
        if !message.plainText.isEmpty { return message.plainText }
        return message.text ?? ""
    }

    private var canCollapse: Bool {
        fullText.count > 600 || fullText.components(separatedBy: "\n").count > 12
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
/// the extension's `<background-task-notification>` XML as message text, so the card
/// parses those fields to match the Web mobile card (status/name/id/exit/output/error).
struct BackgroundTaskNote: Equatable {
    let status: String
    let name: String
    let id: String
    let exitCode: Int?
    let outputPath: String
    let command: String
    let error: String

    var normalizedStatus: String {
        status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var mark: CardRowMark {
        CardRowMark.background(normalizedStatus)
    }

    var glyph: String {
        switch normalizedStatus {
        case "completed": return "✓"
        case "failed": return "✗"
        case "killed": return "■"
        case "running": return ""
        default: return "▷"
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
            error: rawError ?? ""
        )
    }
}

struct SubagentNotifyRun: Equatable {
    let agent: String
    let state: String
}

/// Structured view of a `subagent-notify` completion message, parsed from the content
/// header produced by pi-subagents (`Background task failed: **worker**`). Successful
/// completions stay compact; failed/paused/stopped entries show the result excerpt.
struct SubagentNotifyNote: Equatable {
    let runs: [SubagentNotifyRun]
    let excerpt: String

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
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("\(note.glyph) \(note.statusLabel(settings))")
                    .font(piFont(12, weight: .semibold, scale: scale))
                    .foregroundStyle(note.mark.color)
                    .accessibilityIdentifier("note.background.status.\(messageId)")
                if !note.displayName.isEmpty {
                    Text(note.displayName)
                        .font(piFont(12.5, weight: .semibold, scale: scale))
                        .lineLimit(1)
                        .accessibilityIdentifier("note.background.name.\(messageId)")
                }
                Spacer(minLength: 0)
            }
            if !metaLine.isEmpty {
                Text(metaLine)
                    .font(.caption2)
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("note.background.meta.\(messageId)")
            }
            if !note.command.isEmpty {
                Text(noteClip(note.command, 240) + (note.command.count > 240 ? "…" : ""))
                    .font(.caption2.monospaced())
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(2)
                    .accessibilityIdentifier("note.background.command.\(messageId)")
            }
            if !note.error.isEmpty {
                Text(noteClip(note.error, 400))
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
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
        if !note.outputPath.isEmpty { parts.append(note.outputPath) }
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
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(note.runs.enumerated()), id: \.offset) { item in
                runRow(item.element, index: item.offset)
            }
            if !note.excerpt.isEmpty {
                let clipped = noteClip(note.excerpt, 900)
                let collapsible = clipped.count > 200
                Text(collapsible && !expanded ? String(clipped.prefix(200)) + "…" : clipped)
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(expanded ? nil : 4)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("note.subagent.excerpt.\(messageId)")
                if collapsible {
                    Button {
                        expanded.toggle()
                    } label: {
                        Label(
                            expanded ? settings.t("note.collapse") : settings.t("note.expand"),
                            systemImage: expanded ? "chevron.up" : "chevron.down"
                        )
                        .font(.caption.weight(.medium))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityIdentifier("note.toggle.\(messageId)")
                }
            }
        }
    }

    private func runRow(_ run: SubagentNotifyRun, index: Int) -> some View {
        let style = stateStyle(run.state)
        return HStack(spacing: 6) {
            Text(style.glyph)
                .font(piFont(12, weight: .semibold, scale: scale))
                .foregroundStyle(style.color)
                .accessibilityLabel(Text(settings.t(style.labelKey)))
                .accessibilityIdentifier("note.subagent.glyph.\(messageId).\(index)")
            Text(run.agent)
                .font(piFont(12.5, weight: .semibold, scale: scale))
                .lineLimit(1)
                .accessibilityIdentifier("note.subagent.agent.\(messageId).\(index)")
            Text(run.state)
                .font(.caption)
                .foregroundStyle(Color.piTextSecondary)
                .accessibilityIdentifier("note.subagent.state.\(messageId).\(index)")
            Spacer(minLength: 0)
        }
    }

    private func stateStyle(_ state: String) -> (glyph: String, color: Color, labelKey: String) {
        switch state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "completed", "complete", "done":
            return ("✓", .green, "cards.workflow.completed")
        case "failed", "error":
            return ("✗", .red, "cards.workflow.failed")
        case "stopped":
            return ("■", .red, "cards.stopped")
        case "paused":
            return ("‖", .orange, "cards.paused")
        case "running":
            return ("", .accentColor, "cards.running")
        default:
            return ("·", .secondary, "cards.state")
        }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "bell.badge")
                    .font(.caption2)
                    .foregroundStyle(Color.piTextSecondary)
                Text(noteTitle)
                    .font(piFont(11, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                Spacer(minLength: 0)
                if let shareText = message.shareableText {
                    MessageShareLink(text: shareText, messageId: message.id, scale: scale)
                }
            }
            noteBody
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.piElevated)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private var noteBody: some View {
        if noteType == "background-task-notification",
           let note = BackgroundTaskNote.parse(message.plainText) {
            BackgroundTaskNoteCard(note: note, messageId: message.id, scale: scale)
        } else if noteType == "subagent-notify",
                  let note = SubagentNotifyNote.parse(message.plainText) {
            SubagentNotifyNoteCard(note: note, messageId: message.id, scale: scale)
        } else if message.plainText.count > 280 && !expanded {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(message.plainText.prefix(280)) + "…")
                    .font(piFont(15, scale: scale))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("note.excerpt.\(message.id)")
                Button {
                    expanded = true
                } label: {
                    Label(settings.t("note.expand"), systemImage: "chevron.down")
                        .font(.caption.weight(.medium))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityIdentifier("note.toggle.\(message.id)")
            }
        } else {
            BlocksView(
                message: message,
                sessionId: sessionId,
                allowThinking: false,
                showThinking: false,
                scale: scale
            )
        }
    }

    private var noteTitle: String {
        let type = noteType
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
    let scale: CGFloat
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        HStack(spacing: 8) {
            line
            Label(settings.t("message.compaction.body"), systemImage: "arrow.down.right.and.arrow.up.left")
                .font(piFont(11, weight: .medium, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .fixedSize()
            line
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var line: some View {
        Rectangle()
            .fill(Color.piSeparator.opacity(0.5))
            .frame(height: 1)
    }
}

struct SystemMessageView: View {
    let message: Message
    let sessionId: String
    let scale: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            BlocksView(
                message: message,
                sessionId: sessionId,
                allowThinking: false,
                showThinking: false,
                scale: scale
            )
            if let shareText = message.shareableText {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    MessageShareLink(text: shareText, messageId: message.id, scale: scale)
                }
            }
        }
        .padding(.horizontal, 4)
        .opacity(0.85)
    }
}

// MARK: - Blocks

struct BlocksView: View {
    let message: Message
    let sessionId: String
    let allowThinking: Bool
    let showThinking: Bool
    let scale: CGFloat

    var body: some View {
        let blocks = message.blocks
        if blocks.isEmpty {
            fallbackText
        } else {
            VStack(alignment: .leading, spacing: 8) {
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
            MarkdownTextView(text: text, scale: scale, idPrefix: message.id)
        }
    }

    @ViewBuilder
    private func blockView(_ block: MessageBlock, index: Int) -> some View {
        switch block {
        case .text(let text):
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                MarkdownTextView(text: text, scale: scale, idPrefix: message.id)
            }
        case .thinking(let text):
            if allowThinking && showThinking && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ThinkingBlockView(text: text, scale: scale)
            }
        case .toolCall(let name, let arguments):
            ToolCallBlockView(name: name, arguments: arguments, scale: scale)
        case .image(let mime, let url):
            AttachmentImageView(
                sessionId: sessionId,
                entryId: message.id,
                blockIndex: index,
                mime: mime,
                url: url,
                scale: scale
            )
        case .unknown:
            EmptyView()
        }
    }
}

struct ThinkingBlockView: View {
    let text: String
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.piReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                piWithAnimation(reduceMotion) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain")
                        .font(.caption2)
                    Text(settings.t("message.thinking"))
                        .font(piFont(12, weight: .medium, scale: scale))
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.piTextSecondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? settings.t("message.thinking.hide") : settings.t("message.thinking.show"))

            if expanded {
                HStack(alignment: .top, spacing: 8) {
                    Rectangle()
                        .fill(Color.piSeparator)
                        .frame(width: 2)
                    Text(text)
                        .font(piFont(13, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.bottom, 6)
            } else {
                Text(previewLine)
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .padding(.bottom, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 10)
        .background(Color.piElevated.opacity(0.7))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var previewLine: String {
        let collapsed = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if collapsed.count > 140 {
            return String(collapsed.prefix(140)) + "…"
        }
        return collapsed
    }
}

struct ToolCallBlockView: View {
    let name: String
    let arguments: String
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.piReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                piWithAnimation(reduceMotion) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "hammer.fill")
                        .font(.system(size: 10 * scale))
                        .foregroundStyle(Color.accentColor)
                    Text(name.isEmpty ? settings.t("role.tool") : name)
                        .font(piFont(12.5, weight: .semibold, scale: scale))
                        .lineLimit(1)
                    if !summary.isEmpty {
                        Text(summary)
                            .font(piFont(12, design: .monospaced, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(Color.piTextSecondary)
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(settings.t("message.toolCall")) \(name)")

            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(settings.t("message.toolArgs"))
                            .font(.caption)
                            .foregroundStyle(Color.piTextSecondary)
                        Spacer(minLength: 0)
                        Button {
                            PlatformPasteboard.copy(pretty)
                            PlatformHaptics.play(.light, tag: "copy")
                            copied = true
                            Task {
                                try? await Task.sleep(nanoseconds: 1_500_000_000)
                                copied = false
                            }
                        } label: {
                            Label(
                                copied ? settings.t("common.copied") : settings.t("common.copy"),
                                systemImage: copied ? "checkmark" : "doc.on.doc"
                            )
                            .font(.caption2)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.piTextSecondary)
                    }
                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(pretty.isEmpty ? "{}" : pretty)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.bottom, 8)
                    }
                }
                .padding(.horizontal, 10)
            }
        }
        .background(Color.piElevated)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var summary: String {
        AppFormatting.toolSummary(arguments)
    }

    private var pretty: String {
        AppFormatting.prettyArguments(arguments)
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
                image: image,
                settings: settings
            )
        )
    }

    private func thumbnailButton(_ image: PlatformImage) -> some View {
        Button {
            showFullscreen = true
        } label: {
            Image(platformImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 280, maxHeight: 320)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.piSeparator.opacity(0.6), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(settings.t("message.image.label"))
        .accessibilityHint(settings.t("a11y.message.image.hint"))
    }

    private var loadingPlaceholder: some View {
        VStack(spacing: 8) {
            ProgressView()
            Text(settings.t("message.image.loading"))
                .font(.caption)
                .foregroundStyle(Color.piTextSecondary)
        }
        .frame(width: 220, height: 150)
        .background(Color.piElevated)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(settings.t("message.image.loading"))
    }

    private var failedPlaceholder: some View {
        Button {
            reload()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.title3)
                Text(settings.t("message.image.failed"))
                    .font(.caption)
                Text(settings.t("message.image.retry"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(Color.piTextSecondary)
            .frame(width: 220, height: 150)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color.piElevated)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityLabel(settings.t("message.image.failed"))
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
