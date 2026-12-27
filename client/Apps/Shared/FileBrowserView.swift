import SwiftUI
import PiKit

/// Project file browser opened from a session's file toolbar button / right-edge swipe
/// or a project sessions page header. Lists the working directory over
/// `GET /api/v1/files` (dirs first, `.git` skipped) and pushes into subdirectories;
/// files open in `FileContentView` (`GET /api/v1/file`).
struct FileBrowserView: View {
    let api: APIClient
    let projectPath: String
    let title: String

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.dismiss) private var dismiss

    @State private var path = ""
    @State private var listing: FileListing?
    @State private var isLoading = false
    @State private var error: String?
    @State private var openEntry: FileEntry?

    private var parentPath: String {
        let parts = path.split(separator: "/").map(String.init)
        return parts.dropLast().joined(separator: "/")
    }

    private var currentName: String {
        if !path.isEmpty { return path.split(separator: "/").last.map(String.init) ?? path }
        if let root = listing?.root, !root.isEmpty { return (root as NSString).lastPathComponent }
        return (projectPath as NSString).lastPathComponent
    }

    var body: some View {
        browserChrome
            .task(id: path) { await load() }
            .sheet(item: $openEntry) { entry in
                FileContentView(api: api, projectPath: projectPath, entry: entry)
                    .environmentObject(settings)
                    .sheetSizing(minWidth: 460, minHeight: 560)
            }
    }

    @ViewBuilder
    private var browserChrome: some View {
        #if os(iOS)
        VStack(spacing: .zero) {
            filesHeader
            VStack(spacing: DSSpacing.xxs) {
                pathBar
                content
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.piBackground.ignoresSafeArea())
        }
        .background(Color.piBackground.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .edgeSwipeBack()
        #else
        DSSheetScaffold(
            title: title.isEmpty ? settings.t("files.title") : title,
            doneTitle: settings.t("common.done"),
            doneIdentifier: "files.done"
        ) {
            VStack(spacing: DSSpacing.xxs) {
                pathBar
                content
            }
            .background(Color.piBackground.ignoresSafeArea())
        }
        #endif
    }

    private var filesHeader: some View {
        HStack(spacing: DSSpacing.xs) {
            Button {
                dismiss()
            } label: {
                DSIconView(icon: .chevronLeft, size: .control)
                    .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.piTextPrimary)
            .accessibilityLabel(settings.t("common.back"))
            .accessibilityIdentifier("files.back")
            Text(title.isEmpty ? settings.t("files.title") : title)
                .font(piFont(17, weight: .semibold, scale: scale))
                .foregroundStyle(Color.piTextPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DSSpacing.sm)
        .frame(minHeight: DSHitTarget.minimum)
        .background(Color.piBackground)
    }

    private var pathBar: some View {
        HStack(spacing: DSSpacing.xs) {
            if !path.isEmpty {
                Button {
                    path = parentPath
                } label: {
                    DSIconView(icon: .chevronLeft, size: .small, weight: .semibold)
                        .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.piTextPrimary)
                .accessibilityLabel(settings.t("files.up"))
                .accessibilityIdentifier("files.up")
            }
            Text(path.isEmpty ? currentName : path)
                .font(piFont(12, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .lineLimit(1)
                .truncationMode(.head)
                .accessibilityIdentifier("files.path")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DSSpacing.gutter)
        .frame(minHeight: DSHitTarget.minimum)
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && listing == nil {
            LoadingStateView(text: settings.t("files.loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error, listing == nil {
            ErrorStateView(message: error, retryTitle: settings.t("common.retry")) {
                Task { await load() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let listing, listing.entries.isEmpty {
            EmptyStateView(
                icon: .folder,
                title: settings.t("files.empty.title"),
                message: settings.t("files.empty.message")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            list
        }
    }

    private var list: some View {
        List {
            if let error {
                Section {
                    DSBanner(icon: .warning, text: error, color: .piWarning, identifier: "files.error")
                        .listRowBackground(Color.piBackground)
                        .listRowSeparator(.hidden)
                }
            }
            Section {
                ForEach(listing?.entries ?? []) { entry in
                    entryRow(entry)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparatorTint(Color.piSeparator)
                }
            } footer: {
                if listing?.truncated == true {
                    Text(settings.t("files.truncated"))
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .accessibilityIdentifier("files.truncated")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.piBackground.ignoresSafeArea())
        .accessibilityIdentifier("files.list")
    }

    private func entryRow(_ entry: FileEntry) -> some View {
        Button {
            if entry.isDirectory {
                path = entry.path
            } else {
                openEntry = entry
            }
        } label: {
            DSListRow(
                title: entry.name,
                subtitle: entry.isDirectory ? nil : Self.sizeText(entry.size),
                icon: entry.isDirectory ? .folder : .file,
                iconColor: entry.isDirectory ? .piAccent : .piTextSecondary,
                showsChevron: entry.isDirectory
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("files.entry.\(entry.path)")
    }

    private func load() async {
        isLoading = true
        error = nil
        do {
            let result = try await api.files(project: projectPath, path: path)
            listing = result
            isLoading = false
        } catch {
            if APIErrorMessage.isCancellation(error) {
                isLoading = false
                return
            }
            // A failed directory switch must not keep showing the previous directory's
            // rows under the new path.
            listing = nil
            self.error = APIErrorMessage.describe(error, settings: settings)
            isLoading = false
        }
    }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    static func sizeText(_ size: Int) -> String {
        byteFormatter.string(fromByteCount: Int64(max(0, size)))
    }
}

/// One project file: Markdown renders through `MarkdownTextView`, other text through
/// `CodeBlockView` (highlighted, copyable, horizontally scrollable), images load via
/// `GET /file?raw=1`, and binary files show a metadata notice.
struct FileContentView: View {
    let api: APIClient
    let projectPath: String
    let entry: FileEntry

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    @State private var meta: FileContent?
    @State private var image: PlatformImage?
    @State private var isLoading = true
    @State private var error: String?

    /// Above this, Markdown/syntax highlighting would stall the main thread on a
    /// 512 KiB log; show plain monospaced text instead.
    private let highlightLimit = 64 * 1024

    var body: some View {
        DSSheetScaffold(
            title: entry.name,
            doneTitle: settings.t("common.done"),
            doneIdentifier: "file.done"
        ) {
            Group {
                if isLoading {
                    LoadingStateView(text: settings.t("files.loading"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error {
                    ErrorStateView(message: error, retryTitle: settings.t("common.retry")) {
                        Task { await load() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let meta {
                    fileBody(meta)
                }
            }
            .background(Color.piBackground.ignoresSafeArea())
        }
        .task { await load() }
    }

    @ViewBuilder
    private func fileBody(_ meta: FileContent) -> some View {
        switch meta.kind {
        case "text":
            ScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.md) {
                    let text = meta.content ?? ""
                    let tooLarge = text.utf8.count > highlightLimit
                    if tooLarge {
                        plainText(text)
                            .padding(.horizontal, DSSpacing.gutter)
                    } else if meta.language == "markdown" {
                        MarkdownTextView(text: text, scale: scale)
                            .padding(.horizontal, DSSpacing.gutter)
                    } else {
                        CodeBlockView(
                            language: meta.language ?? "",
                            code: text,
                            scale: scale
                        )
                        .padding(.horizontal, DSSpacing.gutter)
                    }
                    if meta.truncated {
                        Text(settings.t("files.truncated"))
                            .font(piFont(12, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .padding(.horizontal, DSSpacing.gutter)
                            .accessibilityIdentifier("file.truncated")
                    }
                }
                .padding(.vertical, DSSpacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("file.text")
        case "image":
            ScrollView([.horizontal, .vertical]) {
                if let image {
                    platformImage(image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .padding(DSSpacing.gutter)
                        .accessibilityIdentifier("file.image")
                } else {
                    LoadingStateView(text: settings.t("files.loading"))
                        .padding(.top, DSSpacing.xxl)
                }
            }
        default:
            EmptyStateView(
                icon: .file,
                title: settings.t("files.binary.title"),
                message: String(format: settings.t("files.binary.message"), entry.name)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("file.binary")
        }
    }

    /// Plain monospaced fallback for files too large to highlight or parse as Markdown.
    private func plainText(_ text: String) -> some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Text(text)
                .font(.system(
                    size: PiFontMetrics.fontSize(base: 13, scale: scale, design: .monospaced),
                    design: .monospaced
                ))
                .foregroundStyle(Color.piTextPrimary)
                .textSelection(.enabled)
                .padding(DSSpacing.lg)
                .fixedSize(horizontal: true, vertical: false)
        }
        .background(Color.piCodeBackground)
        .clipShape(RoundedRectangle(cornerRadius: DSRadius.code, style: .continuous))
        .accessibilityIdentifier("file.plain")
    }

    private func platformImage(_ image: PlatformImage) -> Image {
        #if os(iOS)
        return Image(uiImage: image)
        #else
        return Image(nsImage: image)
        #endif
    }

    private func load() async {
        isLoading = true
        error = nil
        do {
            let content = try await api.file(project: projectPath, path: entry.path)
            if content.kind == "image" {
                let raw = try await api.fileRaw(project: projectPath, path: entry.path)
                image = PlatformImage(data: raw.data)
                if image == nil {
                    self.error = settings.t("files.image.failed")
                    isLoading = false
                    return
                }
            }
            meta = content
            isLoading = false
        } catch {
            if APIErrorMessage.isCancellation(error) {
                isLoading = false
                return
            }
            self.error = APIErrorMessage.describe(error, settings: settings)
            isLoading = false
        }
    }
}
