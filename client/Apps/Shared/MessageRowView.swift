import SwiftUI
import PiKit

/// One transcript row. Equatable so that unchanged messages are skipped when a new
/// snapshot arrives (only rows whose message or display settings changed re-render).

extension Message {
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

    init(message: Message, sessionId: String, scale: CGFloat, runningActivity: String? = nil) {
        self.message = message
        self.sessionId = sessionId
        self.scale = scale
        self.runningActivity = runningActivity
    }

    static func == (lhs: MessageRow, rhs: MessageRow) -> Bool {
        lhs.message == rhs.message
            && lhs.sessionId == rhs.sessionId
            && lhs.scale == rhs.scale
            && lhs.runningActivity == rhs.runningActivity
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
                    runningActivity: runningActivity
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
            CompactionMessageView(scale: scale)
        case .system, .other:
            SystemMessageView(message: message, sessionId: sessionId, scale: scale)
        }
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
                BlocksView(message: message, sessionId: sessionId, scale: scale)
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
    let scale: CGFloat
    let runningActivity: String?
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
                    .accessibilityIdentifier("assistant.header.\(message.id)")
                if runningActivity != nil {
                    AgentRunningDots(identifier: "activity.dots", scale: scale)
                }
                Spacer(minLength: 0)
            }
            BlocksView(message: message, sessionId: sessionId, scale: scale)
            if let runningActivity {
                RunningActivityLine(activity: runningActivity)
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
                    .foregroundStyle(Color.piTextPrimary)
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
            BlocksView(message: message, sessionId: sessionId, scale: scale)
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
        BlocksView(message: message, sessionId: sessionId, scale: scale)
            .padding(.horizontal, 4)
            .opacity(0.85)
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
