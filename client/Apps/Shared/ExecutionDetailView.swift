import SwiftUI
import PiKit
import Foundation

/// One artifact produced during the current turn (shown below the final reply).
struct TurnArtifact: Identifiable, Equatable {
    enum Kind: Equatable {
        case image(entryId: String, blockIndex: Int, mime: String, url: String)
        case document(path: String)
    }

    let id: String
    let kind: Kind

    var displayName: String {
        switch kind {
        case .image:
            return ""
        case .document(let path):
            return URL(fileURLWithPath: path).lastPathComponent.isEmpty
                ? path
                : URL(fileURLWithPath: path).lastPathComponent
        }
    }

    var documentPath: String? {
        if case .document(let path) = kind { return path }
        return nil
    }
}

enum TurnArtifactExtractor {
    static let documentExtensions: Set<String> = [
        "md", "markdown", "txt", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx",
        "csv", "html", "htm", "rtf", "epub", "pages", "numbers", "key",
    ]
    private static let pathKeys: Set<String> = [
        "path", "file", "filepath", "file_path", "filename", "file_name",
        "target", "output", "outputpath", "output_path", "destination", "dest",
    ]
    private static let commandKeys: Set<String> = ["command", "cmd", "script"]
    private static let producingTools: Set<String> = [
        "write", "edit", "bash", "shell", "exec", "bg_run", "create_file", "apply_patch",
    ]

    private static let pathRegex: NSRegularExpression? = {
        // Longest extension first so `.markdown` is not truncated to `.md`;
        // trailing word boundary stops `/notes.md5` from matching `.md`.
        let exts = documentExtensions.sorted { $0.count > $1.count }.joined(separator: "|")
        let pattern = "(?<![\\w./:-])((?:~|\\.{1,2})?/?[\\w./~-]*[\\w-]\\.(?:" + exts + "))(?!\\w)"
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    /// Collect images/documents from the messages of the turn that ends at
    /// `finalAssistantId`: tool-result images rendered inline, plus document file
    /// paths from write/edit/bash tool calls, tool results and the final reply text.
    static func artifacts(from messages: [Message], finalAssistantId: String?) -> [TurnArtifact] {
        guard let finalId = finalAssistantId,
              let finalIndex = messages.firstIndex(where: { $0.id == finalId }) else {
            return []
        }
        // Turn boundaries: from the last user message at/before the final reply up to
        // the next user message (or end). This includes tool results that arrive after
        // the reply block, but never walks into a *new* turn and attaches its tool calls
        // to the previous turn's final reply.
        let start = messages[...finalIndex].lastIndex(where: { $0.role == .user }) ?? 0
        let end = messages[(finalIndex + 1)...].firstIndex(where: { $0.role == .user }) ?? messages.endIndex
        var out: [TurnArtifact] = []
        var seenImages = Set<String>()
        var seenDocs = Set<String>()
        for message in messages[start..<end] {
            switch message.role {
            case .assistant:
                for block in message.blocks {
                    if case .toolCall(let name, let arguments) = block {
                        extractPaths(fromToolArguments: arguments, toolName: name, into: &out, seen: &seenDocs)
                    } else if message.id == finalId, case .text(let text) = block {
                        // Final prose only contributes absolute/~/ paths; relative names in
                        // ordinary prose are too noisy as “produced documents”.
                        collectPathTokens(fromText: text, into: &out, seen: &seenDocs, absoluteOnly: true)
                    }
                }
            case .tool:
                var hasImage = false
                for (index, block) in message.blocks.enumerated() {
                    switch block {
                    case .image(let mime, let url):
                        hasImage = true
                        let key = "\(message.id)#\(index)"
                        guard seenImages.insert(key).inserted else { continue }
                        out.append(TurnArtifact(
                            id: key,
                            kind: .image(entryId: message.id, blockIndex: index, mime: mime, url: url)
                        ))
                    case .text:
                        // Tool output text often mentions paths that were read/grepped/tested,
                        // not produced; only explicit file-producing tool calls count as docs.
                        break
                    default:
                        break
                    }
                }
                _ = hasImage
            default:
                break
            }
            if out.count >= 16 { break }
        }
        return Array(out.prefix(12))
    }

    /// Artifacts grouped by the final visible assistant reply of each user turn.
    /// Every turn keeps its own produced documents/tool images instead of aggregating
    /// the whole session at the bottom of the transcript.
    static func artifactsByAssistant(from messages: [Message]) -> [String: [TurnArtifact]] {
        guard !messages.isEmpty else { return [:] }
        var anchors: [String] = []
        var turnAssistants: [String] = []
        for message in messages {
            if message.role == .user {
                if let last = turnAssistants.last {
                    anchors.append(last)
                }
                turnAssistants.removeAll(keepingCapacity: true)
            } else if message.role == .assistant, message.hasVisibleContent {
                turnAssistants.append(message.id)
            }
        }
        if let last = turnAssistants.last {
            anchors.append(last)
        }
        var out: [String: [TurnArtifact]] = [:]
        var seenIds = Set<String>()
        for id in anchors where seenIds.insert(id).inserted {
            let items = artifacts(from: messages, finalAssistantId: id)
            if !items.isEmpty {
                out[id] = items
            }
        }
        return out
    }

    private static let commandTools: Set<String> = ["bash", "shell", "exec", "bg_run"]

    private static let redirectionRegex = try? NSRegularExpression(
        pattern: "(?:^|[^<>&])>{1,2}\\s*(?:\"([^\"]+)\"|'([^']+)'|([^\\s;&|]+))"
    )
    private static let teeRegex = try? NSRegularExpression(
        pattern: "\\btee\\s+(?:-[a-zA-Z]+\\s+)*(?:\"([^\"]+)\"|'([^']+)'|([^\\s;&|]+))"
    )
    private static let outputFlagRegex = try? NSRegularExpression(
        pattern: "\\b(?:-o|--output)(?:=|\\s+)(?:\"([^\"]+)\"|'([^']+)'|([^\\s;&|]+))"
    )

    private static func extractPaths(fromToolArguments arguments: String, toolName: String, into: inout [TurnArtifact], seen: inout Set<String>) {
        // Only producing tools can create documents. Read/grep/ls arguments and bash
        // output text often name existing docs and must not show up as turn artifacts.
        let lower = toolName.lowercased()
        guard producingTools.contains(lower) else { return }
        let trimmed = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if commandTools.contains(lower) {
            // Shell/background commands only contribute explicit output targets
            // (`> file.md`, `tee file.md`, `-o file.md`), never every path mentioned
            // in the command or its output.
            extractCommandOutputs(fromText: trimmed, into: &into, seen: &seen)
            return
        }
        if let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) {
            collectPaths(fromJSON: json, into: &into, seen: &seen)
            return
        }
        // Malformed JSON fallback (rare): scan the raw string for path tokens.
        collectPathTokens(fromText: trimmed, into: &into, seen: &seen)
    }

    private static func extractCommandOutputs(fromText text: String, into: inout [TurnArtifact], seen: inout Set<String>) {
        guard !text.isEmpty else { return }
        let ns = text as NSString
        for regex in [redirectionRegex, teeRegex, outputFlagRegex] {
            guard let regex else { continue }
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                for group in 1..<match.numberOfRanges {
                    let range = match.range(at: group)
                    guard range.location != NSNotFound else { continue }
                    let candidate = ns.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
                    if isDocumentPath(candidate) {
                        addDocument(candidate, into: &into, seen: &seen)
                    }
                }
            }
        }
    }

    private static func collectPaths(fromJSON value: Any, pathKey: String = "", into: inout [TurnArtifact], seen: inout Set<String>) {
        if let string = value as? String {
            let key = pathKey.lowercased()
            if pathKeys.contains(key) {
                if isDocumentPath(string) {
                    addDocument(string, into: &into, seen: &seen)
                } else {
                    extractPaths(fromText: string, into: &into, seen: &seen)
                }
            } else if commandKeys.contains(key) {
                extractCommandOutputs(fromText: string, into: &into, seen: &seen)
            }
            return
        }
        if let array = value as? [Any] {
            for item in array { collectPaths(fromJSON: item, pathKey: pathKey, into: &into, seen: &seen) }
            return
        }
        if let dict = value as? [String: Any] {
            for (key, item) in dict {
                collectPaths(fromJSON: item, pathKey: key, into: &into, seen: &seen)
            }
        }
    }

    private static func extractPaths(fromText text: String, into: inout [TurnArtifact], seen: inout Set<String>) {
        collectPathTokens(fromText: text, into: &into, seen: &seen)
    }

    private static func collectPathTokens(fromText text: String, into: inout [TurnArtifact], seen: inout Set<String>, absoluteOnly: Bool = false) {
        guard !text.isEmpty, let regex = pathRegex else { return }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches where match.numberOfRanges > 1 {
            let candidate = ns.substring(with: match.range(at: 1))
            guard !candidate.contains("://"), !candidate.hasPrefix("http") else { continue }
            if absoluteOnly, !(candidate.hasPrefix("/") || candidate.hasPrefix("~/")) { continue }
            addDocument(candidate, into: &into, seen: &seen)
        }
    }

    private static func normalizedDocumentKey(_ path: String) -> String {
        var key = path
        while key.hasPrefix("./") { key.removeFirst(2) }
        if key.hasPrefix("/") {
            return (key as NSString).standardizingPath
        }
        return key
    }

    private static func isDocumentPath(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("://"), !trimmed.contains("\n") else { return false }
        return documentExtensions.contains((trimmed as NSString).pathExtension.lowercased())
    }

    private static func addDocument(_ raw: String, into: inout [TurnArtifact], seen: inout Set<String>) {
        let trimmed = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(
            CharacterSet(charactersIn: "()[]{}<>\"'`,;:"
        )))
        guard isDocumentPath(trimmed) else { return }
        let key = normalizedDocumentKey(trimmed)
        guard seen.insert(key).inserted else { return }
        into.append(TurnArtifact(id: "doc-\(key)", kind: .document(path: trimmed)))
    }
}

/// Artifacts block rendered below the final assistant reply of one turn.
struct TurnArtifactsView: View {
    let artifacts: [TurnArtifact]
    let messageId: String
    let sessionId: String
    let scale: CGFloat
    var onOpenDocument: ((String) -> Void)? = nil

    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            HStack(spacing: DSSpacing.xs) {
                DSIconView(icon: .tray, size: .tiny)
                    .foregroundStyle(Color.piTextSecondary)
                Text(settings.t("assistant.artifacts"))
                    .font(piFont(11, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            ForEach(Array(artifacts.enumerated()), id: \.element.id) { index, artifact in
                switch artifact.kind {
                case .image(let entryId, let blockIndex, let mime, let url):
                    AttachmentImageView(
                        sessionId: sessionId,
                        entryId: entryId,
                        blockIndex: blockIndex,
                        mime: mime,
                        url: url,
                        scale: scale
                    )
                    .accessibilityIdentifier("artifact.image.\(index)")
                case .document(let path):
                    Button {
                        onOpenDocument?(path)
                    } label: {
                        documentRow(path: path)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("artifact.document.\(index)")
                }
            }
        }
        .padding(DSSpacing.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.field)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("artifacts.section.\(messageId)")
    }

    private func documentRow(path: String) -> some View {
        let name = URL(fileURLWithPath: path).lastPathComponent.isEmpty
            ? path
            : URL(fileURLWithPath: path).lastPathComponent
        let normalized = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        return HStack(alignment: .top, spacing: DSSpacing.sm) {
            DSIconView(icon: .docText, size: .regular)
                .foregroundStyle(Color.piAccent)
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                Text(name)
                    .font(piFont(14, weight: .medium, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineLimit(2)
                if normalized != name {
                    Text(path)
                        .font(piFont(11, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            DSIconView(icon: .chevronRight, size: .tiny)
                .foregroundStyle(Color.piTextSecondary)
                .padding(.top, DSSpacing.xxs)
        }
        .padding(DSSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsSurface(Color.piElevated, cornerRadius: DSRadius.sm)
        .contentShape(Rectangle())
    }
}

private struct ExecutionImage: Identifiable, Equatable {
    let id: String
    let entryId: String
    let blockIndex: Int
    let mime: String
    let url: String
}

private struct ExecutionStep: Identifiable {
    enum Kind {
        case prompt(String)
        case thinking(String)
        case reply(String)
        case toolCall(name: String, arguments: String)
        case toolResult(name: String, isError: Bool, text: String, images: [ExecutionImage])
    }

    let id: String
    let kind: Kind
}

/// Full-screen execution trace for the current/last turn: assistant thinking,
/// tool calls and tool results (including tool-result images). Opened by tapping the
/// running activity card below the assistant.
struct ExecutionDetailView: View {
    @ObservedObject var vm: SessionViewModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var imageLoader: ImageLoader
    @Environment(\.appScale) private var scale
    @State private var initialAnchor: UnitPoint = .bottom

    var body: some View {
        let currentSteps = steps
        DSSheetScaffold(
            title: settings.t("activity.detail.title"),
            cancelTitle: settings.t("common.close"),
            cancelIdentifier: "activity.detail.close"
        ) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DSSpacing.lg) {
                    if vm.sessionInfo.busy {
                        runningHeader
                    }
                    if currentSteps.isEmpty {
                        EmptyStateView(
                            icon: .terminal,
                            title: settings.t("execution.empty"),
                            message: settings.t("execution.empty.message")
                        )
                        .padding(.top, DSSpacing.xxl)
                    } else {
                        ForEach(Array(currentSteps.enumerated()), id: \.element.id) { index, step in
                            stepView(step, index: index)
                        }
                    }
                }
                .padding(.horizontal, DSSpacing.gutter)
                .padding(.vertical, DSSpacing.md)
                .frame(maxWidth: PiLayout.regularMaxContentWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .defaultScrollAnchor(initialAnchor)
            .onAppear {
                initialAnchor = (vm.sessionInfo.busy && !currentSteps.isEmpty) ? .bottom : .top
            }
            .accessibilityIdentifier("execution.detail")
        }
    }

    private var runningHeader: some View {
        HStack(alignment: .top, spacing: DSSpacing.sm) {
            DSIconView(icon: .cpu, size: .small)
                .foregroundStyle(Color.piAccent)
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                Text(settings.t("execution.running"))
                    .font(piFont(12, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                let runningDetail = vm.sessionInfo.activity.isEmpty
                    ? (vm.sessionInfo.liveText ?? "")
                    : vm.sessionInfo.activity
                if !runningDetail.isEmpty {
                    Text(runningDetail)
                        .font(piFont(12, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if let start = vm.busySinceMs, start > 0 {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let nowMs = Int(context.date.timeIntervalSince1970 * 1000)
                    Text(TimeFormatting.elapsed(milliseconds: max(0, nowMs - start)))
                        .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                        .monospacedDigit()
                        .foregroundStyle(Color.piTextSecondary)
                }
            }
        }
        .padding(DSSpacing.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.field)
        .accessibilityIdentifier("execution.running")
    }

    private var steps: [ExecutionStep] {
        let messages = vm.messages
        guard !messages.isEmpty else { return [] }
        var start = 0
        if let userIndex = messages.lastIndex(where: { $0.role == .user }) {
            start = userIndex
        }
        var out: [ExecutionStep] = []
        for message in messages[start...] {
            switch message.role {
            case .user:
                let text = message.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    out.append(ExecutionStep(id: "prompt-\(message.id)", kind: .prompt(text)))
                }
            case .assistant:
                for (index, block) in message.blocks.enumerated() {
                    switch block {
                    case .thinking(let text):
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            out.append(ExecutionStep(id: "think-\(message.id)-\(index)", kind: .thinking(trimmed)))
                        }
                    case .toolCall(let name, let arguments):
                        out.append(ExecutionStep(
                            id: "call-\(message.id)-\(index)",
                            kind: .toolCall(name: name, arguments: arguments)
                        ))
                    case .text(let text):
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            out.append(ExecutionStep(id: "reply-\(message.id)-\(index)", kind: .reply(trimmed)))
                        }
                    case .image, .unknown:
                        break
                    }
                }
            case .tool:
                let text = message.blocks.compactMap { block -> String? in
                    if case .text(let value) = block { return value }
                    return nil
                }.joined(separator: "\n")
                var images: [ExecutionImage] = []
                for (index, block) in message.blocks.enumerated() {
                    if case .image(let mime, let url) = block {
                        images.append(ExecutionImage(
                            id: "\(message.id)-\(index)",
                            entryId: message.id,
                            blockIndex: index,
                            mime: mime,
                            url: url
                        ))
                    }
                }
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty {
                    out.append(ExecutionStep(
                        id: "result-\(message.id)",
                        kind: .toolResult(
                            name: message.name ?? "",
                            isError: message.isError,
                            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                            images: images
                        )
                    ))
                }
            default:
                break
            }
        }
        return out
    }

    @ViewBuilder
    private func stepView(_ step: ExecutionStep, index: Int) -> some View {
        switch step.kind {
        case .prompt(let text):
            stepCard(icon: .personFill, title: settings.t("execution.prompt"), identifier: "execution.step.prompt", index: index) {
                Text(text)
                    .font(piFont(14, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .textSelection(.enabled)
            }
        case .thinking(let text):
            stepCard(icon: .sparkle, title: settings.t("execution.thinking"), identifier: "execution.step.thinking.\(step.id)", index: index) {
                Text(clipped(text, limit: 6000))
                    .font(piFont(13, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .textSelection(.enabled)
            }
        case .reply(let text):
            stepCard(icon: .textBubble, title: settings.t("execution.reply"), identifier: "execution.step.reply.\(step.id)", index: index) {
                MarkdownTextView(text: clipped(text, limit: 6000), scale: scale)
            }
        case .toolCall(let name, let arguments):
            stepCard(icon: .terminal, title: settings.t("execution.toolCall"), identifier: "execution.step.toolCall.\(step.id)", index: index) {
                VStack(alignment: .leading, spacing: DSSpacing.xs) {
                    Text(name.isEmpty ? settings.t("execution.toolCall") : name)
                        .font(piFont(12, weight: .semibold, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piAccent)
                    if !arguments.isEmpty {
                        Text(clipped(arguments, limit: 6000))
                            .font(piFont(12, design: .monospaced, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .textSelection(.enabled)
                            .padding(DSSpacing.md)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .dsSurface(Color.piElevated, cornerRadius: DSRadius.sm)
                    }
                }
            }
        case .toolResult(let name, let isError, let text, let images):
            stepCard(
                icon: .terminal,
                title: settings.t("execution.toolResult"),
                identifier: "execution.step.toolResult.\(step.id)",
                index: index,
                badge: isError ? settings.t("execution.error") : nil
            ) {
                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                    if !name.isEmpty {
                        Text(name)
                            .font(piFont(12, weight: .semibold, design: .monospaced, scale: scale))
                            .foregroundStyle(isError ? Color.piDanger : Color.piAccent)
                    }
                    if !text.isEmpty {
                        Text(clipped(text, limit: 6000))
                            .font(piFont(12, design: .monospaced, scale: scale))
                            .foregroundStyle(isError ? Color.piDanger : Color.piTextSecondary)
                            .textSelection(.enabled)
                            .padding(DSSpacing.md)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .dsSurface(Color.piElevated, cornerRadius: DSRadius.sm)
                    }
                    ForEach(images) { image in
                        AttachmentImageView(
                            sessionId: vm.sessionId,
                            entryId: image.entryId,
                            blockIndex: image.blockIndex,
                            mime: image.mime,
                            url: image.url,
                            scale: scale
                        )
                    }
                }
            }
        }
    }

    private func stepCard<Content: View>(
        icon: DSIcon,
        title: String,
        identifier: String,
        index: Int,
        badge: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            HStack(spacing: DSSpacing.xs) {
                DSIconView(icon: icon, size: .tiny)
                    .foregroundStyle(Color.piTextSecondary)
                Text(title)
                    .font(piFont(11, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                if let badge {
                    StatusBadge(text: badge, color: .piDanger)
                }
                Spacer(minLength: 0)
                Text(String(format: "%02d", index + 1))
                    .font(piFont(10, weight: .medium, design: .monospaced, scale: scale))
                    .monospacedDigit()
                    .foregroundStyle(Color.piTextSecondary)
                    .accessibilityHidden(true)
            }
            content()
        }
        .padding(DSSpacing.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.field)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }

    private func clipped(_ text: String, limit: Int) -> String {
        let prefix = text.prefix(limit)
        return prefix.endIndex == text.endIndex ? String(prefix) : String(prefix) + "…"
    }
}
