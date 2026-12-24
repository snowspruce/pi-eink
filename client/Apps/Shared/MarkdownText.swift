import SwiftUI
import Foundation

enum MarkdownSegment: Equatable {
    case markdown(String)
    case code(language: String, code: String)
}

/// Lightweight markdown splitter: fenced code blocks become monospaced, horizontally
/// scrollable views; everything else is rendered through AttributedString markdown.
enum MarkdownParser {
    static func parse(_ text: String) -> [MarkdownSegment] {
        guard !text.isEmpty else { return [] }
        var segments: [MarkdownSegment] = []
        var buffer: [String] = []
        var codeLines: [String] = []
        var language = ""
        var inCode = false

        func flushMarkdown() {
            let joined = buffer.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                segments.append(.markdown(joined))
            }
            buffer.removeAll(keepingCapacity: true)
        }

        func flushCode() {
            segments.append(.code(language: language, code: codeLines.joined(separator: "\n")))
            codeLines.removeAll(keepingCapacity: true)
            language = ""
        }

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    flushCode()
                    inCode = false
                } else {
                    flushMarkdown()
                    inCode = true
                    language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
                continue
            }
            if inCode {
                codeLines.append(line)
            } else {
                buffer.append(line)
            }
        }
        if inCode {
            // Unterminated fence while streaming: still render as code for stability.
            flushCode()
        } else {
            flushMarkdown()
        }
        return segments
    }
}

struct MarkdownTextView: View {
    let text: String
    let scale: CGFloat
    var idPrefix: String = ""

    private var segments: [MarkdownSegment] {
        MarkdownParser.parse(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(segments.enumerated()), id: \.offset) { item in
                segmentView(item.element, index: item.offset)
            }
        }
    }

    @ViewBuilder
    private func segmentView(_ segment: MarkdownSegment, index: Int) -> some View {
        switch segment {
        case .markdown(let markdown):
            Text(Self.attributed(markdown))
                .font(piFont(15, scale: scale))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .code(let language, let code):
            CodeBlockView(language: language, code: code, scale: scale,
                          shareId: idPrefix.isEmpty ? "code.share.\(index)" : "code.share.\(idPrefix).\(index)")
        }
    }

    static func attributed(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attributed = try? AttributedString(markdown: markdown, options: options) {
            return attributed
        }
        return AttributedString(markdown)
    }
}

struct CodeBlockView: View {
    let language: String
    let code: String
    let scale: CGFloat
    var shareId: String = "code.share"

    @EnvironmentObject private var settings: AppSettings
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language.isEmpty ? "code" : language)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button {
                    PlatformPasteboard.copy(code)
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
                .accessibilityLabel(settings.t("common.copy"))

                ShareLink(item: code) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.caption2)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(settings.t("common.share"))
                .accessibilityIdentifier(shareId)
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .padding(.top, 2)

            Divider()

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(size: 12.5 * scale, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .background(Color.piCodeBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.piSeparator.opacity(0.5), lineWidth: 1)
        )
    }
}
