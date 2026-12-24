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
        .environment(\.openURL, OpenURLAction { url in
            guard PlatformURL.isExternal(url) else { return .systemAction }
            #if DEBUG
            if ExternalLinkProbe.enabled {
                ExternalLinkProbe.shared.record(url)
                return .handled
            }
            #endif
            return PlatformURL.openExternal(url) ? .handled : .discarded
        })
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
        let parsed: AttributedString
        if let attributed = try? AttributedString(markdown: markdown, options: options) {
            parsed = attributed
        } else {
            parsed = AttributedString(markdown)
        }
        return linkifyBareURLs(parsed)
    }

    /// Turns bare `http(s)://` URLs inside plain runs into links so any URL opens in
    /// the system browser, matching the Web mobile renderer's autolinking.
    private static func linkifyBareURLs(_ input: AttributedString) -> AttributedString {
        let plain = String(input.characters)
        guard plain.contains("http://") || plain.contains("https://") else { return input }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return input
        }
        let matches = detector.matches(in: plain, options: [], range: NSRange(plain.startIndex..., in: plain))
        guard !matches.isEmpty else { return input }
        var output = input
        for match in matches {
            guard let url = match.url,
                  let stringRange = Range(match.range, in: plain),
                  let lower = AttributedString.Index(stringRange.lowerBound, within: output),
                  let upper = AttributedString.Index(stringRange.upperBound, within: output)
            else { continue }
            let range = lower..<upper
            if output[range].runs.contains(where: { $0.link != nil }) { continue }
            output[range].link = url
            output[range].foregroundColor = .accentColor
        }
        return output
    }
}

extension MarkdownTextView {
    static func attributedForTesting(_ markdown: String) -> AttributedString {
        attributed(markdown)
    }
}

// MARK: - Syntax highlighting

enum CodeTokenKind: String, CaseIterable, Hashable {
    case plain
    case keyword
    case string
    case comment
    case number
    case type
    case function
    case attribute
    case punctuation
}

struct CodeToken: Equatable {
    let kind: CodeTokenKind
    let text: String
}

/// Small self-contained lexical highlighter for fenced code blocks. It never alters
/// the underlying code text (copy/share still uses the raw string) and degrades to
/// generic highlighting for unknown languages.
enum CodeHighlighter {
    static func normalizedLanguage(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch value {
        case "py", "python3": return "python"
        case "js", "javascript", "jsx", "mjs", "cjs": return "javascript"
        case "ts", "typescript", "tsx": return "typescript"
        case "sh", "shell", "zsh", "console", "shellscript": return "bash"
        case "c++", "cc", "cxx", "h", "hpp": return "cpp"
        case "c#", "cs", "csharp": return "csharp"
        case "yml": return "yaml"
        case "xml", "svg", "xhtml": return "html"
        case "jsonc", "json5": return "json"
        case "": return ""
        default: return value
        }
    }

    private static let keywords: Set<String> = [
        "as", "async", "await", "break", "case", "catch", "class", "const", "continue",
        "cursor", "def", "defer", "del", "do", "elif", "else", "enum", "except", "export",
        "extension", "fallthrough", "false", "final", "finally", "fn", "for", "from",
        "func", "function", "guard", "if", "import", "in", "init", "interface", "internal",
        "is", "lambda", "let", "loop", "match", "mod", "mut", "new", "nil", "none", "None",
        "null", "of", "open", "operator", "override", "package", "pass", "private",
        "protected", "protocol", "pub", "public", "raise", "repeat", "require", "return",
        "self", "Self", "static", "struct", "super", "switch", "throw", "throws", "trait",
        "true", "True", "False", "try", "type", "typealias", "typeof", "use", "var", "void",
        "where", "while", "with", "yield", "and", "or", "not", "elif", "and", "else",
        "select", "insert", "update", "delete", "create", "drop", "table", "where", "join",
        "on", "group", "by", "order", "limit", "offset", "values", "into", "set", "from",
    ]

    private static let types: Set<String> = [
        "Any", "AnyObject", "Array", "Bool", "Boolean", "CGFloat", "Character", "Data",
        "Date", "Dictionary", "Double", "Error", "Float", "Int", "Int32", "Int64",
        "List", "Map", "NSObject", "Optional", "Result", "Set", "String", "Text", "Tuple",
        "URL", "UInt", "Void", "View", "str", "int", "float", "bool", "list", "dict",
        "tuple", "bytes", "object", "number", "string", "boolean", "usize", "u32", "i32",
        "u64", "i64", "f32", "f64", "byte", "rune", "uint", "size_t", "vec", "Vec",
    ]

    private static let hashCommentLanguages: Set<String> = [
        "python", "bash", "yaml", "ruby", "perl", "r", "dockerfile", "makefile", "diff", "toml",
    ]

    private static let slasheCommentLanguages: Set<String> = [
        "", "swift", "javascript", "typescript", "java", "kotlin", "go", "rust", "c", "cpp",
        "csharp", "sql", "php", "scala", "dart", "css",
    ]

    private static let blockCommentLanguages: Set<String> = [
        "swift", "javascript", "typescript", "java", "kotlin", "go", "rust", "c", "cpp",
        "csharp", "sql", "css", "php",
    ]

    private static let backtickLanguages: Set<String> = [
        "javascript", "typescript", "go", "sql", "bash",
    ]

    static func tokenize(_ code: String, language: String) -> [CodeToken] {
        guard !code.isEmpty else { return [] }
        let lang = normalizedLanguage(language)
        let chars = Array(code)
        let count = chars.count
        var tokens: [CodeToken] = []
        var plain = ""

        func flushPlain() {
            if !plain.isEmpty {
                tokens.append(CodeToken(kind: .plain, text: plain))
                plain.removeAll(keepingCapacity: true)
            }
        }

        func append(_ kind: CodeTokenKind, _ text: String) {
            guard !text.isEmpty else { return }
            if kind == .plain {
                plain += text
                return
            }
            flushPlain()
            if let last = tokens.last, last.kind == kind {
                tokens[tokens.count - 1] = CodeToken(kind: kind, text: last.text + text)
            } else {
                tokens.append(CodeToken(kind: kind, text: text))
            }
        }

        let supportsHash = hashCommentLanguages.contains(lang)
        let supportsSlash = slasheCommentLanguages.contains(lang)
        let supportsBlock = blockCommentLanguages.contains(lang)
        let supportsBacktick = backtickLanguages.contains(lang)
        let supportsSingleQuote = !["json"].contains(lang)

        var i = 0
        while i < count {
            let c = chars[i]
            let next: Character? = i + 1 < count ? chars[i + 1] : nil
            let prev: Character? = i > 0 ? chars[i - 1] : nil

            if supportsSlash, c == "/", next == "/" {
                var end = i + 2
                while end < count, chars[end] != "\n" { end += 1 }
                append(.comment, String(chars[i..<end]))
                i = end
                continue
            }
            if supportsHash, c == "#", prev == nil || prev == " " || prev == "\t" || prev == "\n" {
                var end = i + 1
                while end < count, chars[end] != "\n" { end += 1 }
                append(.comment, String(chars[i..<end]))
                i = end
                continue
            }
            if supportsBlock, c == "/", next == "*" {
                var end = i + 2
                while end < count {
                    if chars[end] == "*", end + 1 < count, chars[end + 1] == "/" {
                        end += 2
                        break
                    }
                    end += 1
                }
                append(.comment, String(chars[i..<min(end, count)]))
                i = end
                continue
            }
            if c == "\"", i + 2 < count, chars[i + 1] == "\"", chars[i + 2] == "\"" {
                var end = i + 3
                while end + 2 < count {
                    if chars[end] == "\"", chars[end + 1] == "\"", chars[end + 2] == "\"" {
                        end += 3
                        break
                    }
                    end += 1
                }
                append(.string, String(chars[i..<min(end, count)]))
                i = end
                continue
            }
            let isSingle = c == "'" && supportsSingleQuote
            let isBacktick = c == "`" && supportsBacktick
            if c == "\"" || isSingle || isBacktick {
                let quote = c
                var end = i + 1
                while end < count {
                    let ch = chars[end]
                    if ch == "\\", end + 1 < count {
                        end += 2
                        continue
                    }
                    if ch == quote {
                        end += 1
                        break
                    }
                    if ch == "\n" && quote != "`" {
                        break
                    }
                    end += 1
                }
                append(.string, String(chars[i..<min(end, count)]))
                i = end
                continue
            }
            if c == "@", i + 1 < count, chars[i + 1].isLetter || chars[i + 1] == "_" {
                var end = i + 1
                while end < count, chars[end].isLetter || chars[end].isNumber || chars[end] == "_" {
                    end += 1
                }
                append(.attribute, String(chars[i..<end]))
                i = end
                continue
            }
            if c.isNumber {
                var end = i + 1
                while end < count {
                    let ch = chars[end]
                    if ch.isNumber || ch == "_" || ch == "." && end + 1 < count && chars[end + 1].isNumber {
                        end += 1
                        continue
                    }
                    if (ch == "x" || ch == "X") && end == i + 1 && chars[i] == "0" {
                        end += 1
                        continue
                    }
                    if (ch >= "a" && ch <= "f" || ch >= "A" && ch <= "F") && end > i + 1 && (chars[i] == "0" && (chars[i + 1] == "x" || chars[i + 1] == "X")) {
                        end += 1
                        continue
                    }
                    break
                }
                append(.number, String(chars[i..<end]))
                i = end
                continue
            }
            if c.isLetter || c == "_" || c == "$" {
                var end = i + 1
                while end < count {
                    let ch = chars[end]
                    if ch.isLetter || ch.isNumber || ch == "_" || ch == "$" {
                        end += 1
                    } else {
                        break
                    }
                }
                let ident = String(chars[i..<end])
                var lookahead = end
                while lookahead < count, chars[lookahead] == " " || chars[lookahead] == "\t" {
                    lookahead += 1
                }
                let followedByParen = lookahead < count && chars[lookahead] == "("
                let kind: CodeTokenKind
                if keywords.contains(ident) {
                    kind = .keyword
                } else if types.contains(ident) {
                    kind = .type
                } else if followedByParen {
                    kind = .function
                } else {
                    kind = .plain
                }
                append(kind, ident)
                i = end
                continue
            }
            if "(){}[];,.:=+-*/<>!&|?%".contains(c) {
                append(.punctuation, String(c))
                i += 1
                continue
            }
            plain.append(c)
            i += 1
        }
        flushPlain()
        return tokens
    }

    static func highlight(_ code: String, language: String, colorScheme: ColorScheme) -> AttributedString {
        let palette = palette(for: colorScheme)
        var result = AttributedString()
        for token in tokenize(code, language: language) {
            var piece = AttributedString(token.text)
            if let color = palette[token.kind] {
                piece.foregroundColor = color
            }
            result.append(piece)
        }
        return result
    }

    static func palette(for colorScheme: ColorScheme) -> [CodeTokenKind: Color] {
        let dark = colorScheme == .dark
        let keyword = dark
            ? Color(red: 0.99, green: 0.42, blue: 0.72)
            : Color(red: 0.64, green: 0.08, blue: 0.55)
        let string = dark
            ? Color(red: 0.98, green: 0.48, blue: 0.42)
            : Color(red: 0.72, green: 0.14, blue: 0.12)
        let number = dark
            ? Color(red: 0.96, green: 0.78, blue: 0.42)
            : Color(red: 0.12, green: 0.20, blue: 0.72)
        let type = dark
            ? Color(red: 0.45, green: 0.86, blue: 0.92)
            : Color(red: 0.02, green: 0.40, blue: 0.49)
        let function = dark
            ? Color(red: 0.48, green: 0.72, blue: 1.0)
            : Color(red: 0.02, green: 0.32, blue: 0.72)
        let attribute = dark
            ? Color(red: 0.92, green: 0.72, blue: 0.48)
            : Color(red: 0.55, green: 0.32, blue: 0.02)
        return [
            .plain: .primary,
            .keyword: keyword,
            .string: string,
            .comment: .secondary,
            .number: number,
            .type: type,
            .function: function,
            .attribute: attribute,
            .punctuation: .secondary,
        ]
    }

    /// Deterministic probe summary (`PI_E2E_HIGHLIGHT_PROBE=1`) used by XCUITests to
    /// prove tokens were classified without inspecting rendered pixels.
    static func probeSummary(code: String, language: String) -> String {
        let lang = normalizedLanguage(language)
        let tokens = tokenize(code, language: language)
        var counts: [CodeTokenKind: Int] = [:]
        for token in tokens where token.kind != .plain && token.kind != .punctuation {
            counts[token.kind, default: 0] += 1
        }
        let order: [CodeTokenKind] = [.keyword, .string, .comment, .number, .type, .function, .attribute]
        let parts = order.compactMap { kind -> String? in
            guard let value = counts[kind], value > 0 else { return nil }
            return "\(kind.rawValue)=\(value)"
        }
        return ([lang.isEmpty ? "plain" : lang] + parts).joined(separator: " ")
    }
}

struct CodeBlockView: View {
    let language: String
    let code: String
    let scale: CGFloat
    var shareId: String = "code.share"

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @State private var copied = false

    private var highlighted: AttributedString {
        CodeHighlighter.highlight(code, language: language, colorScheme: colorScheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language.isEmpty ? "code" : language)
                    .font(.caption2.monospaced())
                    .foregroundStyle(Color.piTextSecondary)
                #if DEBUG
                if ProcessInfo.processInfo.environment["PI_E2E_HIGHLIGHT_PROBE"] == "1" {
                    Text(CodeHighlighter.probeSummary(code: code, language: language))
                        .font(.system(size: 8))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                        .accessibilityLabel(CodeHighlighter.probeSummary(code: code, language: language))
                        .accessibilityIdentifier("code.highlight.probe.\(CodeHighlighter.normalizedLanguage(language).isEmpty ? "plain" : CodeHighlighter.normalizedLanguage(language))")
                }
                #endif
                Spacer(minLength: 0)
                Button {
                    PlatformPasteboard.copy(code)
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
                .accessibilityLabel(settings.t("common.copy"))

                ShareLink(item: code) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.caption2)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.piTextSecondary)
                .accessibilityLabel(settings.t("common.share"))
                .accessibilityIdentifier(shareId)
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .padding(.top, 2)

            Divider()

            ScrollView(.horizontal, showsIndicators: true) {
                Text(highlighted)
                    .font(.system(size: PiFontMetrics.fontSize(base: 12.5, scale: scale, design: .monospaced), design: .monospaced))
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
