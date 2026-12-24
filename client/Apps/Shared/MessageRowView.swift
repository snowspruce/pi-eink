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
                .foregroundStyle(.secondary)
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(settings.t("message.share"))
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
                    .foregroundStyle(.secondary)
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
                    withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
                } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? settings.t("common.close") : settings.t("message.toolArgs"))
            }
        }
    }

    private var collapsedText: some View {
        Text(String(fullText.prefix(600)) + (fullText.count > 600 ? "…" : ""))
            .font(.system(size: 12.5 * scale, design: .monospaced))
            .foregroundStyle(.secondary)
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

struct NoteMessageView: View {
    let message: Message
    let sessionId: String
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "bell.badge")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(noteTitle)
                    .font(piFont(11, weight: .semibold, scale: scale))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let shareText = message.shareableText {
                    MessageShareLink(text: shareText, messageId: message.id, scale: scale)
                }
            }
            BlocksView(
                message: message,
                sessionId: sessionId,
                allowThinking: false,
                showThinking: false,
                scale: scale
            )
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.piElevated)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var noteTitle: String {
        let type = (message.customType ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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
                .foregroundStyle(.secondary)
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
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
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
                .foregroundStyle(.secondary)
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
                        .foregroundStyle(.secondary)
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
    @State private var expanded = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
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
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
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
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button {
                            PlatformPasteboard.copy(pretty)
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
                        .foregroundStyle(.secondary)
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
    }

    private var loadingPlaceholder: some View {
        VStack(spacing: 8) {
            ProgressView()
            Text(settings.t("message.image.loading"))
                .font(.caption)
                .foregroundStyle(.secondary)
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
            .foregroundStyle(.secondary)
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
