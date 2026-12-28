import SwiftUI
import Foundation

enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case code(language: String, code: String)
    case bulletList([String])
    case numberedList([String])
    case quote([String])
    case rule
    case table(headers: [String], rows: [[String]])
}

/// Web-mobile markdown subset (`viewer/server.py:md`): fenced code, tables, headings,
/// lists, quotes, rules, bold/italic/strike/inline code/links. Keeping the block parser
/// in Swift means headings/lists/tables no longer leak raw `##`/`-`/`|` into the phone UI.
enum MarkdownParser {
    private static let ansi = try! NSRegularExpression(pattern: "\u{001B}\\[[0-9;?]*[ -/]*[@-~]")
    private static let inlineFence = try! NSRegularExpression(pattern: "```([^`\\n]{1,400}?)```")
    private static let heading = try! NSRegularExpression(pattern: #"^(#{1,6})[ \t]+(.+?)[ \t#]*$"#)
    private static let listItem = try! NSRegularExpression(pattern: #"^[ \t]*([-*+]|\d+[.)])[ \t]+(.+)$"#)
    private static let tableSep = try! NSRegularExpression(
        pattern: #"^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$"#
    )

    static func parse(_ text: String) -> [MarkdownBlock] {
        let raw = stripANSI(text)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let prepared = replaceInlineFences(raw)
        let lines = prepared.components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var inCode = false
        var codeLanguage = ""
        var codeLines: [String] = []
        var i = 0

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let joined = paragraph.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(.paragraph(joined))
            }
            paragraph.removeAll(keepingCapacity: true)
        }

        func flushCode() {
            blocks.append(.code(language: codeLanguage, code: codeLines.joined(separator: "\n")))
            codeLines.removeAll(keepingCapacity: true)
            codeLanguage = ""
            inCode = false
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if inCode {
                if trimmed.hasPrefix("```") {
                    flushCode()
                } else {
                    codeLines.append(line)
                }
                i += 1
                continue
            }

            if trimmed.hasPrefix("```") {
                flushParagraph()
                inCode = true
                codeLanguage = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                codeLines = []
                i += 1
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            // table: header row followed by a |---| separator
            if trimmed.hasPrefix("|"), i + 1 < lines.count,
               matches(tableSep, lines[i + 1]) {
                flushParagraph()
                let start = i
                let header = tableCells(line)
                i += 2
                var rows: [[String]] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(tableCells(lines[i]))
                    i += 1
                }
                let ragged = rows.contains { $0.count != header.count }
                    || !(1...6).contains(header.count)
                if ragged {
                    let rawBlock = lines[start..<i].joined(separator: "\n")
                    blocks.append(.code(language: "", code: rawBlock))
                } else {
                    blocks.append(.table(headers: header, rows: rows))
                }
                continue
            }

            if let match = firstMatch(heading, in: trimmed) {
                flushParagraph()
                let hashes = group(match, 1, in: trimmed)
                let title = group(match, 2, in: trimmed)
                blocks.append(.heading(level: min(hashes.count, 3), text: title))
                i += 1
                continue
            }

            if isRule(trimmed) {
                flushParagraph()
                blocks.append(.rule)
                i += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quote: [String] = []
                while i < lines.count {
                    let q = lines[i].trimmingCharacters(in: .whitespaces)
                    guard q.hasPrefix(">") else { break }
                    let body = String(q.dropFirst()).drop(while: { $0 == " " || $0 == "\t" })
                    quote.append(String(body))
                    i += 1
                }
                blocks.append(.quote(quote))
                continue
            }

            if let item = listItem(line) {
                flushParagraph()
                var items: [String] = []
                let ordered = item.ordered
                while i < lines.count, let next = listItem(lines[i]), next.ordered == ordered {
                    items.append(next.text)
                    i += 1
                }
                blocks.append(ordered ? .numberedList(items) : .bulletList(items))
                continue
            }

            paragraph.append(line)
            i += 1
        }

        if inCode {
            // Unterminated fence while streaming: still render as code for stability.
            flushCode()
        } else {
            flushParagraph()
        }
        return blocks
    }

    private static func stripANSI(_ text: String) -> String {
        let ns = text as NSString
        return ansi.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: ""
        )
    }

    private static func replaceInlineFences(_ text: String) -> String {
        let ns = text as NSString
        return inlineFence.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: "```\n$1\n```"
        )
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        firstMatch(regex, in: text) != nil
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String {
        let ns = text as NSString
        guard index < match.numberOfRanges else { return "" }
        let range = match.range(at: index)
        guard range.location != NSNotFound else { return "" }
        return ns.substring(with: range)
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { $0 != " " && $0 != "\t" }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else {
            return false
        }
        return compact.allSatisfy { $0 == first }
    }

    private static func listItem(_ line: String) -> (ordered: Bool, text: String)? {
        guard let match = firstMatch(listItem, in: line) else { return nil }
        let marker = group(match, 1, in: line)
        let item = group(match, 2, in: line)
        guard !item.isEmpty else { return nil }
        let ordered = marker.first?.isNumber == true
        return (ordered, item)
    }

    /// Split a table row on real pipes only: escaped `\|` and pipes inside code spans
    /// stay part of the cell (same rule as the Web renderer).
    static func tableCells(_ line: String) -> [String] {
        let row = line.trimmingCharacters(in: .whitespaces)
        var cells: [String] = []
        var current = ""
        var index = row.startIndex
        var inCode = false
        while index < row.endIndex {
            let ch = row[index]
            if ch == "\\" {
                let next = row.index(after: index)
                if next < row.endIndex, row[next] == "|" {
                    current.append("|")
                    index = row.index(after: next)
                    continue
                }
            }
            if ch == "`" {
                inCode.toggle()
            } else if ch == "|" && !inCode {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                index = row.index(after: index)
                continue
            }
            current.append(ch)
            index = row.index(after: index)
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        if let first = cells.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            cells.removeFirst()
        }
        if let last = cells.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            cells.removeLast()
        }
        return cells
    }
}

/// Render caches for transcript markdown.
///
/// Parsing blocks, inline `AttributedString` markdown and code-syntax tokens are pure
/// functions of the text (plus scale/language/color scheme), yet SwiftUI re-evaluates
/// the row body on every parent update and `LazyVStack` recreates rows when they scroll
/// back into view. Caching keeps scrolling a long transcript from re-parsing
/// unchanged messages. `NSCache` is thread-safe and evicts under memory pressure.
enum MarkdownRenderCache {
    private final class BlocksBox {
        let value: [MarkdownBlock]
        init(_ value: [MarkdownBlock]) { self.value = value }
    }

    private final class AttributedBox {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private static let blocksCache: NSCache<NSString, BlocksBox> = {
        let cache = NSCache<NSString, BlocksBox>()
        cache.countLimit = 300
        return cache
    }()

    private static let inlineCache: NSCache<NSString, AttributedBox> = {
        let cache = NSCache<NSString, AttributedBox>()
        cache.countLimit = 2_000
        return cache
    }()

    private static let codeCache: NSCache<NSString, AttributedBox> = {
        let cache = NSCache<NSString, AttributedBox>()
        cache.countLimit = 200
        return cache
    }()

    static func blocks(for text: String) -> [MarkdownBlock] {
        let key = text as NSString
        if let hit = blocksCache.object(forKey: key) {
            #if DEBUG
            bump(\.blockHits)
            #endif
            return hit.value
        }
        #if DEBUG
        bump(\.blockMisses)
        #endif
        let parsed = MarkdownParser.parse(text)
        blocksCache.setObject(BlocksBox(parsed), forKey: key)
        return parsed
    }

    static func attributed(_ markdown: String, scale: CGFloat) -> AttributedString {
        let key = "\(scale)|\(markdown)" as NSString
        if let hit = inlineCache.object(forKey: key) {
            #if DEBUG
            bump(\.inlineHits)
            #endif
            return hit.value
        }
        #if DEBUG
        bump(\.inlineMisses)
        #endif
        let value = MarkdownTextView.attributed(markdown, scale: scale)
        inlineCache.setObject(AttributedBox(value), forKey: key)
        return value
    }

    static func highlighted(code: String, language: String, colorScheme: ColorScheme) -> AttributedString {
        let key = "\(colorScheme == .dark ? "d" : "l")|\(language)|\(code)" as NSString
        if let hit = codeCache.object(forKey: key) {
            #if DEBUG
            bump(\.codeHits)
            #endif
            return hit.value
        }
        #if DEBUG
        bump(\.codeMisses)
        #endif
        let value = CodeHighlighter.highlight(code, language: language, colorScheme: colorScheme)
        codeCache.setObject(AttributedBox(value), forKey: key)
        return value
    }

    #if DEBUG
    /// Cache hit/miss counters exposed to the hidden `debug.markdownCache` probe
    /// (`PI_E2E_MARKDOWN_CACHE_PROBE=1`) so G3 can prove re-renders reuse parsed blocks
    /// instead of re-parsing markdown.
    struct DebugStats {
        var blockHits = 0
        var blockMisses = 0
        var inlineHits = 0
        var inlineMisses = 0
        var codeHits = 0
        var codeMisses = 0
    }

    private static let statsLock = NSLock()
    private static var stats = DebugStats()

    private static func bump(_ keyPath: WritableKeyPath<DebugStats, Int>) {
        statsLock.lock()
        stats[keyPath: keyPath] += 1
        statsLock.unlock()
    }

    static func debugSummary() -> String {
        statsLock.lock()
        defer { statsLock.unlock() }
        return "bh=\(stats.blockHits),bm=\(stats.blockMisses),ih=\(stats.inlineHits),im=\(stats.inlineMisses),ch=\(stats.codeHits),cm=\(stats.codeMisses)"
    }

    static func resetForTesting() {
        blocksCache.removeAllObjects()
        inlineCache.removeAllObjects()
        codeCache.removeAllObjects()
        statsLock.lock()
        stats = DebugStats()
        statsLock.unlock()
    }
    #endif
}

struct MarkdownTextView: View {
    let text: String
    let scale: CGFloat

    private var blocks: [MarkdownBlock] {
        MarkdownRenderCache.blocks(for: text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.blockGap) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { item in
                blockView(item.element)
            }
        }
        .foregroundStyle(Color.piTextPrimary)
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

    /// Font-relative measurements (Textual / MarkdownUI best practice): spacing derives
    /// from the effective body point size so Dynamic Type scales the whole rhythm.
    private struct Metrics {
        let body: CGFloat
        // Chinese-first reading rhythm: 17pt body, ~1.65 line-height (lineSpacing 0.42×),
        // generous paragraph gap (0.85×) and slight positive tracking for CJK glyphs.
        var lineSpacing: CGFloat { body * 0.42 }
        var blockGap: CGFloat { body * 0.85 }
        var listGap: CGFloat { body * 0.45 }
        var headingTop: CGFloat { body * 0.2 }
    }

    private var metrics: Metrics {
        Metrics(body: PiFontMetrics.fontSize(base: 17, scale: scale))
    }

    private var bodyFont: Font {
        .system(size: metrics.body)
    }

    /// Heading ladder aligned with Web mobile `h2/h3/h4` (~1.5x / 1.2x / ~1.07x body).
    private func headingFont(level: Int) -> Font {
        let base: CGFloat = level <= 1 ? 26 : (level == 2 ? 22 : 19)
        return .system(size: PiFontMetrics.fontSize(base: base, scale: scale), weight: .bold)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .paragraph(let markdown):
            Text(MarkdownRenderCache.attributed(markdown, scale: scale))
                .font(bodyFont)
                .foregroundStyle(Color.piTextPrimary)
                .textSelection(.enabled)
                .lineSpacing(metrics.lineSpacing)
                .tracking(0.25)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .heading(let level, let title):
            Text(MarkdownRenderCache.attributed(title, scale: scale))
                .font(headingFont(level: level))
                .foregroundStyle(Color.piTextPrimary)
                .textSelection(.enabled)
                .lineSpacing(max(2, metrics.lineSpacing * 0.5))
                .tracking(0.3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, metrics.headingTop)

        case .code(let language, let code):
            CodeBlockView(language: language, code: code, scale: scale)

        case .bulletList(let items):
            VStack(alignment: .leading, spacing: metrics.listGap) {
                ForEach(Array(items.enumerated()), id: \.offset) { item in
                    HStack(alignment: .firstTextBaseline, spacing: DSSpacing.md) {
                        Text("•")
                            .font(bodyFont)
                            .foregroundStyle(Color.piTextSecondary)
                            .frame(minWidth: metrics.body * 0.55, alignment: .leading)
                        Text(MarkdownRenderCache.attributed(item.element, scale: scale))
                            .font(bodyFont)
                            .foregroundStyle(Color.piTextPrimary)
                            .textSelection(.enabled)
                            .lineSpacing(metrics.lineSpacing)
                            .tracking(0.25)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.leading, DSSpacing.xxs)

        case .numberedList(let items):
            VStack(alignment: .leading, spacing: metrics.listGap) {
                ForEach(Array(items.enumerated()), id: \.offset) { item in
                    HStack(alignment: .firstTextBaseline, spacing: DSSpacing.md) {
                        Text("\(item.offset + 1).")
                            .font(.system(size: PiFontMetrics.fontSize(base: 13.5, scale: scale, design: .monospaced), design: .monospaced))
                            .foregroundStyle(Color.piTextSecondary)
                            .frame(minWidth: metrics.body * 1.45, alignment: .trailing)
                        Text(MarkdownRenderCache.attributed(item.element, scale: scale))
                            .font(bodyFont)
                            .foregroundStyle(Color.piTextPrimary)
                            .textSelection(.enabled)
                            .lineSpacing(metrics.lineSpacing)
                            .tracking(0.25)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.leading, DSSpacing.xxs)

        case .quote(let lines):
            HStack(alignment: .top, spacing: DSSpacing.cardInset) {
                RoundedRectangle(cornerRadius: DSRadius.hairline, style: .continuous)
                    .fill(Color.piSeparator)
                    .frame(width: 3)
                Text(MarkdownRenderCache.attributed(lines.joined(separator: "\n"), scale: scale))
                    .font(bodyFont)
                    .foregroundStyle(Color.piTextSecondary)
                    .textSelection(.enabled)
                    .lineSpacing(metrics.lineSpacing)
                    .tracking(0.25)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, metrics.body * 0.25)
            .padding(.trailing, DSSpacing.xs)

        case .rule:
            Rectangle()
                .fill(Color.piSeparator)
                .frame(height: 1)
                .padding(.vertical, DSSpacing.sm)

        case .table(let headers, let rows):
            MarkdownTableView(headers: headers, rows: rows, scale: scale)
        }
    }

    static func attributed(_ markdown: String, scale: CGFloat = 1) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        let parsed: AttributedString
        if let attributed = try? AttributedString(markdown: markdown, options: options) {
            parsed = attributed
        } else {
            parsed = AttributedString(markdown)
        }
        var output = linkifyBareURLs(parsed)
        for run in Array(output.runs) {
            let range = run.range
            if run.inlinePresentationIntent?.contains(.code) == true {
                output[range].font = .system(
                    size: PiFontMetrics.fontSize(base: 15, scale: scale, design: .monospaced),
                    design: .monospaced
                )
                output[range].foregroundColor = Color.piTextPrimary
                output[range].backgroundColor = Color.piInlineCodeBackground
            }
            if run.link != nil {
                output[range].foregroundColor = Color.piAccent
            }
        }
        return output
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
            output[range].foregroundColor = Color.piAccent
        }
        return output
    }
}

extension MarkdownTextView {
    static func attributedForTesting(_ markdown: String) -> AttributedString {
        attributed(markdown)
    }

    /// Plain readable text for clipboard actions across all markdown blocks.
    /// `Text` selection cannot cross separate SwiftUI Text views, so copies of
    /// multi-paragraph/list replies need one flattened representation.
    static func plainText(_ markdown: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        func inline(_ raw: String) -> String {
            if let parsed = try? AttributedString(markdown: raw, options: options) {
                return String(parsed.characters)
            }
            return raw
        }
        let blocks = MarkdownParser.parse(markdown)
        let parts: [String] = blocks.compactMap { block in
            switch block {
            case .paragraph(let text):
                return inline(text)
            case .heading(_, let text):
                return inline(text)
            case .code(_, let code):
                return code
            case .bulletList(let items):
                return items.map { "• " + inline($0) }.joined(separator: "\n")
            case .numberedList(let items):
                return items.enumerated().map { "\($0.offset + 1). " + inline($0.element) }.joined(separator: "\n")
            case .quote(let lines):
                return lines.map(inline).joined(separator: "\n")
            case .table(let headers, let rows):
                return ([headers] + rows)
                    .map { $0.map(inline).joined(separator: "\t") }
                    .joined(separator: "\n")
            case .rule:
                return nil
            }
        }
        return parts.joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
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
/// the underlying code text (copy still uses the raw string) and degrades to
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

    /// Syntax palette as plain sRGB components: the single source for both the
    /// rendered colors and the contrast check. Every token color clears >= 7:1 against
    /// the code inset (`piCodeBackground`: light #ECECF0 / dark #1E1E1E) so
    /// anti-aliased small monospaced glyphs stay comfortably above WCAG AA. G3
    /// `testNativeE2EAdaptiveA11y` asserts `CodeHighlighter.minimumContrast` >= 7 for
    /// both modes; keep it that way when editing.
    struct RGB {
        let r: Double
        let g: Double
        let b: Double
    }

    private static let paletteRGB: [CodeTokenKind: (light: RGB, dark: RGB)] = [
        .keyword: (RGB(r: 0.544, g: 0.067, b: 0.467), RGB(r: 0.990, g: 0.514, b: 0.767)),
        .string: (RGB(r: 0.579, g: 0.113, b: 0.098), RGB(r: 0.983, g: 0.552, b: 0.501)),
        .comment: (RGB(r: 0.297, g: 0.297, b: 0.306), RGB(r: 0.672, g: 0.672, b: 0.672)),
        .number: (RGB(r: 0.122, g: 0.200, b: 0.722), RGB(r: 0.960, g: 0.780, b: 0.420)),
        .type: (RGB(r: 0.016, g: 0.326, b: 0.400), RGB(r: 0.450, g: 0.860, b: 0.920)),
        .function: (RGB(r: 0.017, g: 0.281, b: 0.632), RGB(r: 0.478, g: 0.722, b: 1.000)),
        .attribute: (RGB(r: 0.436, g: 0.256, b: 0.016), RGB(r: 0.922, g: 0.722, b: 0.478)),
    ]
    private static let codeBackgroundRGB: (light: RGB, dark: RGB) = (
        RGB(r: 0xEC / 255.0, g: 0xEC / 255.0, b: 0xF0 / 255.0),
        RGB(r: 0x1E / 255.0, g: 0x1E / 255.0, b: 0x1E / 255.0)
    )

    static func palette(for colorScheme: ColorScheme) -> [CodeTokenKind: Color] {
        let dark = colorScheme == .dark
        var out: [CodeTokenKind: Color] = [
            .plain: Color.piTextPrimary,
            .punctuation: Color.piTextPrimary,
        ]
        for (kind, pair) in paletteRGB {
            let c = dark ? pair.dark : pair.light
            out[kind] = Color(red: c.r, green: c.g, blue: c.b)
        }
        return out
    }

    /// WCAG 2.1 contrast ratio of an RGB triple against another.
    static func contrastRatio(_ a: RGB, _ b: RGB) -> Double {
        func lum(_ c: RGB) -> Double {
            func channel(_ v: Double) -> Double {
                v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
        }
        let la = lum(a)
        let lb = lum(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// Minimum contrast among all syntax token colors (plus `.plain`/`.punctuation`
    /// which use `piTextPrimary` tokens) against the code inset for the given mode.
    static func minimumContrast(dark: Bool) -> Double {
        let bg = dark ? codeBackgroundRGB.dark : codeBackgroundRGB.light
        var worst = Double.greatestFiniteMagnitude
        for (_, pair) in paletteRGB {
            let c = dark ? pair.dark : pair.light
            worst = min(worst, contrastRatio(c, bg))
        }
        // plain/punctuation use piTextPrimary (#1C1C1E light / #ECECEC dark).
        let primary = dark
            ? RGB(r: 0xEC / 255.0, g: 0xEC / 255.0, b: 0xEC / 255.0)
            : RGB(r: 0x1C / 255.0, g: 0x1C / 255.0, b: 0x1E / 255.0)
        worst = min(worst, contrastRatio(primary, bg))
        return worst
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

private struct MarkdownTableMetrics {
    let scale: CGFloat
    var body: CGFloat { PiFontMetrics.fontSize(base: 17, scale: scale) }
    var tableFont: CGFloat { PiFontMetrics.fontSize(base: 15, scale: scale) }
    var cellPaddingH: CGFloat { body * 0.62 }
    var cellPaddingV: CGFloat { body * 0.55 }
    var cellLineSpacing: CGFloat { tableFont * 0.35 }
    var minColumnWidth: CGFloat { max(60, body * 4.2) }
    var maxColumnWidth: CGFloat { max(140, body * 10) }
}

/// Mobile Markdown table: up to 4 columns always fit the transcript width (weighted
/// columns, top-aligned cells, horizontal row separators only); wider tables scroll
/// horizontally with content-sized columns. No vertical lines / outer border.
private struct MarkdownTableView: View {
    let headers: [String]
    let rows: [[String]]
    let scale: CGFloat

    private var metrics: MarkdownTableMetrics { MarkdownTableMetrics(scale: scale) }
    private var columnCount: Int {
        max(headers.count, rows.map(\.count).max() ?? 0, 1)
    }

    private func header(_ col: Int) -> String {
        col < headers.count ? headers[col] : ""
    }

    private func row(_ index: Int, _ col: Int) -> String {
        let cells = rows[index]
        return col < cells.count ? cells[col] : ""
    }

    private func weight(_ text: String) -> CGFloat {
        var width: CGFloat = 0
        for scalar in text.unicodeScalars {
            // Markdown emphasis/code markers take no visual space; CJK/full-width glyphs
            // take roughly two Latin cells.
            let value = scalar.value
            if value == 0x60 || value == 0x2A || value == 0x5F { continue } // ` * _
            if value >= 0x2E80 { width += 2 } else { width += 1 }
        }
        return max(2, min(30, width))
    }

    private var weights: [CGFloat] {
        (0..<columnCount).map { col in
            var best = weight(header(col))
            for index in rows.indices {
                best = max(best, weight(row(index, col)))
            }
            return best
        }
    }

    var body: some View {
        let cols = columnCount
        let m = metrics
        let layout = MarkdownTableLayout(
            columns: cols,
            weights: weights,
            fitToWidth: cols <= 4,
            metrics: m
        ) {
            ForEach(0..<cols, id: \.self) { col in
                // Header has its own `piElevated` fill: no rule under it (a rule there read
                // like a stray top-line on the first data row).
                cell(header(col), header: true, showBottomLine: false)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { item in
                ForEach(0..<cols, id: \.self) { col in
                    // Bottom rule on every data row, including the last (table ends on its
                    // own rule instead of floating without a baseline).
                    cell(
                        row(item.offset, col),
                        header: false,
                        showBottomLine: true
                    )
                }
            }
        }
        Group {
            if cols > 4 {
                ScrollView(.horizontal) { layout }
            } else {
                layout
            }
        }
    }

    private func cell(_ text: String, header: Bool, showBottomLine: Bool) -> some View {
        let m = metrics
        return Text(MarkdownTextView.attributed(text, scale: scale))
            .font(.system(
                size: m.tableFont,
                weight: header ? .semibold : .regular
            ))
            .foregroundStyle(Color.piTextPrimary)
            .tracking(0.15)
            .lineSpacing(m.cellLineSpacing)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, m.cellPaddingH)
            .padding(.vertical, m.cellPaddingV)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(header ? Color.piElevated : Color.clear)
            .overlay(alignment: .bottom) {
                if showBottomLine {
                    Rectangle()
                        .fill(Color.piTableSeparator)
                        .frame(height: 0.75)
                }
            }
    }
}

private struct MarkdownTableLayout: Layout {
    let columns: Int
    let weights: [CGFloat]
    let fitToWidth: Bool
    let metrics: MarkdownTableMetrics

    private func columnWidths(available: CGFloat?) -> [CGFloat] {
        let cols = max(1, columns)
        let totalWeight = max(1, weights.reduce(0, +))
        if fitToWidth, let available, available.isFinite, available > 0 {
            let minWidth = metrics.minColumnWidth
            let base = min(minWidth, available / CGFloat(cols) * 0.7)
            let extra = max(0, available - base * CGFloat(cols))
            return weights.map { base + extra * ($0 / totalWeight) }
        }
        return weights.map { w in
            let desired = w * metrics.tableFont * 0.62 + 2 * metrics.cellPaddingH
            return min(metrics.maxColumnWidth, max(metrics.minColumnWidth, desired))
        }
    }

    private func rowHeights(widths: [CGFloat], subviews: Subviews) -> [CGFloat] {
        guard columns > 0 else { return [] }
        let rowCount = (subviews.count + columns - 1) / columns
        var heights = [CGFloat](repeating: 0, count: rowCount)
        for row in 0..<rowCount {
            var height: CGFloat = 0
            for col in 0..<columns {
                let index = row * columns + col
                guard index < subviews.count else { continue }
                let size = subviews[index].sizeThatFits(
                    ProposedViewSize(width: widths[col], height: nil)
                )
                height = max(height, size.height)
            }
            heights[row] = height
        }
        return heights
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let widths = columnWidths(available: proposal.width)
        let heights = rowHeights(widths: widths, subviews: subviews)
        return CGSize(
            width: widths.reduce(0, +),
            height: heights.reduce(0, +)
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard columns > 0 else { return }
        let widths = columnWidths(available: bounds.width)
        let heights = rowHeights(widths: widths, subviews: subviews)
        var y = bounds.minY
        for row in 0..<heights.count {
            var x = bounds.minX
            for col in 0..<columns {
                let index = row * columns + col
                if index < subviews.count {
                    subviews[index].place(
                        at: CGPoint(x: x, y: y),
                        anchor: .topLeading,
                        proposal: ProposedViewSize(width: widths[col], height: heights[row])
                    )
                }
                x += widths[col]
            }
            y += heights[row]
        }
    }
}

struct CodeBlockView: View {
    let language: String
    let code: String
    let scale: CGFloat

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @State private var copied = false

    private var highlighted: AttributedString {
        MarkdownRenderCache.highlighted(code: code, language: language, colorScheme: colorScheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DSSpacing.md) {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(
                        size: PiFontMetrics.fontSize(base: 11, scale: scale, design: .monospaced),
                        weight: .medium,
                        design: .monospaced
                    ))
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
                    DSIconView(icon: copied ? .checkmark : .docOnDoc, size: .small, weight: .medium)
                        .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(copied ? Color.piSuccess : Color.piTextSecondary)
                .accessibilityLabel(copied ? settings.t("common.copied") : settings.t("common.copy"))

            }
            .padding(.leading, DSSpacing.cardInset)
            .padding(.trailing, DSSpacing.xs)
            .padding(.top, DSSpacing.xxs)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(highlighted)
                    .font(.system(size: PiFontMetrics.fontSize(base: 14, scale: scale, design: .monospaced), design: .monospaced))
                    .foregroundStyle(Color.piTextPrimary)
                    .lineSpacing(max(3, PiFontMetrics.fontSize(base: 14, scale: scale, design: .monospaced) * 0.3))
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, DSSpacing.lg)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .background(Color.piCodeBackground)
        .clipShape(RoundedRectangle(cornerRadius: DSRadius.code, style: .continuous))
    }
}
