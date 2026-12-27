import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import PiKit
#if os(iOS)
import UIKit
#endif

struct ComposerView: View {
    static let maxTextLength = 20000

    @ObservedObject var vm: SessionViewModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var app: AppModel
    @Environment(\.appScale) private var scale
    @Environment(\.verticalSizeClass) private var vSize
    @Environment(\.scenePhase) private var scenePhase

    @State private var text: String = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var imageData: Data?
    @State private var imagePreview: PlatformImage?
    @State private var imageInfo: String = ""
    @State private var isProcessingImage = false
    @State private var imageError: String?
    @State private var suggestions: [Suggestion] = []
    @State private var suggestTask: Task<Void, Never>?
    @State private var historyItems: [String] = []
    @State private var isLoadingHistory = false
    @State private var isPhotoPickerPresented = false
    @State private var isCameraPresented = false
    @State private var isFileImporterPresented = false
    @State private var isDropTargeted = false
    @State private var ingestGeneration = 0
    @State private var draftSaveTask: Task<Void, Never>?
    /// While the agent is busy the reader can choose between the editable follow-up
    /// queue (default) and an immediate steer injected after the current turn.
    @State private var steerNext = false
    @FocusState private var editorFocused: Bool

    var body: some View {
        VStack(spacing: DSSpacing.sm) {
            if !suggestions.isEmpty {
                suggestionList
            }
            if let preview = imagePreview {
                attachmentChip(preview: preview)
            }
            if isProcessingImage {
                HStack(spacing: DSSpacing.sm) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(settings.t("composer.image.processing"))
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, DSSpacing.lg)
            }
            if let imageError {
                HStack(spacing: DSSpacing.sm) {
                    DSIconView(icon: .warningFill, size: .small)
                    Text(imageError)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(piFont(12, scale: scale))
                .foregroundStyle(Color.piDanger)
                .padding(.horizontal, DSSpacing.lg)
                .accessibilityElement(children: .combine)
            }
            if app.isReadOnly {
                HStack(spacing: DSSpacing.sm) {
                    DSIconView(icon: .lock, size: .small)
                    Text(settings.t("composer.readonly"))
                        .font(piFont(11, scale: scale))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.piWarning)
                .padding(.horizontal, DSSpacing.lg)
                .accessibilityIdentifier("composer.readonly")
            }
            if showDeliveryModeToggle {
                deliveryModeRow
            }
            inputRow
        }
        .padding(.horizontal, DSSpacing.gutter)
        .padding(.top, DSSpacing.xs)
        .padding(.bottom, DSSpacing.md)
        .onChange(of: text) { _, newValue in
            scheduleSuggestions(for: newValue)
            scheduleDraftSave(newValue)
        }
        .onChange(of: vm.sessionInfo.busy) { _, busy in
            if !busy { steerNext = false }
        }
        .onAppear { restoreDraft() }
        .onChange(of: scenePhase) { _, phase in
            // Leaving the foreground may precede a suspension/kill: flush the debounced
            // draft right away so the last keystrokes survive.
            guard phase != .active else { return }
            draftSaveTask?.cancel()
            ComposerDraftStore.save(text, sessionId: vm.sessionId)
        }
        .onChange(of: pickerItem) { _, newItem in
            guard let newItem else { return }
            Task { await loadPickedItem(newItem) }
        }
        .onDisappear {
            suggestTask?.cancel()
            draftSaveTask?.cancel()
            ComposerDraftStore.save(text, sessionId: vm.sessionId)
        }
        .overlay { dropOverlay }
        .onDrop(of: [UTType.image.identifier, UTType.fileURL.identifier], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .photosPicker(
            isPresented: $isPhotoPickerPresented,
            selection: $pickerItem,
            matching: .images
        )
        .sheet(isPresented: $isCameraPresented) {
            cameraSheet
        }
        .macComposerFocusedCommands(macComposerActions)
    }

    // MARK: - Subviews

    /// Unified pill composer (ChatGPT / Telegram / iMessage pattern): the attachment
    /// menu, text editor and send button share one light input surface instead of a row
    /// of separate controls — keeps the bottom area minimal.
    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSteer: Bool {
        vm.sessionInfo.busy && vm.sessionInfo.live && app.canWrite
    }

    private var showDeliveryModeToggle: Bool {
        canSteer && (!trimmedText.isEmpty || imageData != nil) && !stopMode
    }

    /// Compact mode switch shown only while busy with something typed: follow-up
    /// queue (editable after the run settles) vs steer (delivered after the current
    /// assistant turn, before the next model call).
    private var deliveryModeRow: some View {
        HStack(spacing: DSSpacing.xs) {
            Spacer(minLength: 0)
            Button {
                steerNext.toggle()
                PlatformHaptics.play(.selection, tag: "composer.deliveryMode")
            } label: {
                DSLabel(
                    title: steerNext ? settings.t("composer.delivery.steer") : settings.t("composer.delivery.queue"),
                    icon: steerNext ? .arrowUpCircleFill : .textAppend
                )
            }
            .buttonStyle(DSQuietButtonStyle(tint: steerNext ? .piAccent : .piTextSecondary, scale: scale, size: .inline))
            .accessibilityLabel(steerNext ? settings.t("composer.delivery.steer") : settings.t("composer.delivery.queue"))
            .accessibilityHint(settings.t("composer.delivery.hint"))
            .accessibilityIdentifier("composer.deliveryMode")
        }
        .padding(.horizontal, DSSpacing.xs)
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: DSSpacing.xxs) {
            moreMenu
            editor
            sendButton
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.pill)
    }

    /// One compact "+" menu replaces the row of separate history/photo/attach buttons,
    /// matching the mobile Web composer's footprint.
    private var moreMenu: some View {
        Menu {
            Button {
                isPhotoPickerPresented = true
            } label: {
                DSMenuLabel(title: settings.t("composer.photo"), icon: .photoOnRectangle)
            }
            .disabled(isProcessingImage || vm.sending || app.isReadOnly)
            .accessibilityIdentifier("composer.photo")

            Button {
                isFileImporterPresented = true
            } label: {
                DSMenuLabel(title: settings.t("composer.files"), icon: .folder)
            }
            .disabled(isProcessingImage || vm.sending || app.isReadOnly)
            .accessibilityIdentifier("composer.files")

            if cameraAvailable {
                Button {
                    isCameraPresented = true
                } label: {
                    DSMenuLabel(title: settings.t("composer.camera"), icon: .camera)
                }
                .disabled(isProcessingImage || vm.sending || app.isReadOnly)
                .accessibilityIdentifier("composer.camera")
            }

            Divider()

            Button {
                Task { await recallHistory() }
            } label: {
                DSMenuLabel(title: settings.t("composer.history"), icon: .arrowUp)
            }
            .disabled(!canRecallHistory || isLoadingHistory)
            .accessibilityIdentifier("composer.history")
        } label: {
            Group {
                if isLoadingHistory {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    DSIconView(icon: .plus, size: .large, weight: .semibold)
                }
            }
            .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(canWriteAttachments ? Color.piTextSecondary : Color.piTextSecondary.opacity(0.35))
        .disabled(!canWriteAttachments)
        .accessibilityLabel(settings.t("composer.attach"))
        .accessibilityHint(settings.t("a11y.composer.attach.hint"))
        .accessibilityIdentifier("composer.attach")
    }

    private var canWriteAttachments: Bool {
        !isProcessingImage && !vm.sending && !app.isReadOnly
    }

    private var cameraAvailable: Bool {
        #if os(iOS)
        return UIImagePickerController.isSourceTypeAvailable(.camera)
        #else
        return false
        #endif
    }

    @ViewBuilder
    private var cameraSheet: some View {
        #if os(iOS)
        CameraPicker { data in
            ingestExternalImage(data)
        }
        .ignoresSafeArea()
        #else
        EmptyView()
        #endif
    }

    @ViewBuilder
    private var dropOverlay: some View {
        if isDropTargeted {
            ZStack {
                RoundedRectangle(cornerRadius: DSRadius.sheet, style: .continuous)
                    .fill(Color.piSurface)
                DSMenuLabel(title: settings.t("composer.dropHint"), icon: .arrowDownDoc)
                    .font(piFont(12, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piAccent)
            }
            .padding(DSSpacing.xs)
            .allowsHitTesting(false)
            .accessibilityIdentifier("composer.dropHint")
        }
    }

    private var editor: some View {
        TextField(settings.t("composer.placeholder"), text: $text, axis: .vertical)
            .font(piFont(15, scale: scale))
            .textFieldStyle(.plain)
            .lineLimit(editorLineLimit)
            .focused($editorFocused)
            .padding(.horizontal, DSSpacing.xs)
            .padding(.vertical, DSSpacing.cardInset)
            .frame(minHeight: DSHitTarget.minimum, alignment: .leading)
            .disabled(app.isReadOnly)
            .accessibilityLabel(settings.t("composer.placeholder"))
            .accessibilityHint(settings.t("a11y.composer.editor.hint"))
            .accessibilityIdentifier("composer.editor")
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var editorLineLimit: ClosedRange<Int> {
        vSize == .compact ? 1...3 : 1...6
    }

    /// One button plays both roles (ChatGPT/Telegram pattern): while the agent is busy
    /// and the composer is empty it is the Stop control; once the user types/attaches it
    /// turns back into Send (queue) so the queue feature stays reachable without a
    /// separate stop button.
    private var stopMode: Bool {
        vm.sessionInfo.busy && vm.sessionInfo.live && app.canWrite && !vm.sending
            && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && imageData == nil && !isProcessingImage
    }

    private var sendButton: some View {
        Button {
            if stopMode {
                PlatformHaptics.play(.medium, tag: "action.stop")
                Task { await vm.performAction("stop") }
            } else {
                Task { await send() }
            }
        } label: {
            Group {
                if vm.sending {
                    ProgressView()
                        .controlSize(.small)
                } else if stopMode {
                    DSIconView(icon: .stopFill, size: .large, weight: .bold)
                } else {
                    DSIconView(icon: sessionWillQueue ? .textAppend : .arrowUpCircleFill, size: .title)
                }
            }
            .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(
            stopMode ? Color.piDanger : (canSend ? Color.piAccent : Color.piTextSecondary.opacity(0.45))
        )
        .disabled(stopMode ? (vm.busyAction != nil || app.isReadOnly) : (!canSend || vm.sending || app.isReadOnly))
        .accessibilityLabel(
            stopMode ? settings.t("action.stop")
                : (sessionWillQueue ? settings.t("composer.sendQueued") : settings.t("composer.send"))
        )
        .accessibilityHint(stopMode ? settings.t("a11y.action.stop.hint") : settings.t("a11y.composer.send.hint"))
        .accessibilityIdentifier(stopMode ? "composer.stop" : "composer.send")
    }

    private var suggestionList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(suggestions.enumerated()), id: \.offset) { item in
                    if showsSuggestionGroupHeader(at: item.offset) {
                        Text(suggestionGroupTitle(item.element.group ?? ""))
                            .font(piFont(11, weight: .semibold, scale: scale))
                            .tracking(0.4)
                            .foregroundStyle(Color.piTextSecondary)
                            .padding(.horizontal, DSSpacing.cardInset)
                            .padding(.top, DSSpacing.xs)
                            .padding(.bottom, DSSpacing.xxs)
                            .accessibilityIdentifier("composer.suggestion.group.\(item.element.group ?? "")")
                    }
                    suggestionRow(item.element)
                }
            }
        }
        .frame(maxHeight: 176)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.cardCompact)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(settings.t("composer.suggestions"))
    }

    private func showsSuggestionGroupHeader(at index: Int) -> Bool {
        let group = suggestions[index].group ?? ""
        guard !group.isEmpty else { return false }
        if index == 0 { return true }
        return (suggestions[index - 1].group ?? "") != group
    }

    private func suggestionGroupTitle(_ group: String) -> String {
        switch group {
        case "builtin": return settings.t("composer.group.builtin")
        case "extension": return settings.t("composer.group.extension")
        case "prompt": return settings.t("composer.group.prompt")
        case "skill": return settings.t("composer.group.skill")
        case "model": return settings.t("composer.group.model")
        default: return group
        }
    }

    private func suggestionRow(_ suggestion: Suggestion) -> some View {
        Button {
            applySuggestion(suggestion)
        } label: {
            HStack(spacing: DSSpacing.md) {
                Text(suggestion.text)
                    .font(piFont(13, weight: .semibold, design: .monospaced, scale: scale))
                if suggestion.current {
                    StatusBadge(text: settings.t("composer.suggestion.current"), color: .piSuccess)
                }
                if !suggestion.desc.isEmpty {
                    Text(suggestion.desc)
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DSSpacing.cardInset)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(suggestion.text)
    }

    private func attachmentChip(preview: PlatformImage) -> some View {
        HStack(spacing: DSSpacing.cardInset) {
            Image(platformImage: preview)
                .resizable()
                .scaledToFill()
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
                .accessibilityLabel(settings.t("composer.image.preview"))
            VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                Text(settings.t("composer.image.preview"))
                    .font(piFont(12, weight: .medium, scale: scale))
                Text(imageInfo)
                    .font(piFont(11, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
            }
            Spacer(minLength: 0)
            Button {
                clearImage()
            } label: {
                DSIconView(icon: .closeCircleFill, size: .title)
                    .foregroundStyle(Color.piTextSecondary)
                    .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(settings.t("composer.image.remove"))
        }
        .padding(.leading, DSSpacing.cardInset)
        .padding(.trailing, DSSpacing.xs)
        .padding(.vertical, DSSpacing.xs)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.cardCompact)
    }

    // MARK: - State helpers

    private var sessionWillQueue: Bool {
        guard !(steerNext && canSteer) else { return false }
        return vm.sessionInfo.busy || vm.sessionInfo.pending || vm.sessionInfo.queued > 0
    }

    private var canSend: Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return app.canWrite && (!trimmed.isEmpty || imageData != nil) && !isProcessingImage
    }

    /// macOS: publishes the composer's send command to the Session menu (⌘↩). Routed
    /// through the focused scene value so the menu item only drives the key window's
    /// composer. Disabled for read-only caps / in-flight sends, matching the send
    /// button; `stopMode` semantics are untouched.
    private var macComposerActions: MacComposerCommandActions {
        #if os(macOS)
        return MacComposerCommandActions(
            canSend: canSend && !vm.sending && !app.isReadOnly,
            send: { Task { await send() } }
        )
        #else
        return MacComposerCommandActions()
        #endif
    }

    private var canRecallHistory: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !vm.sending
    }

    // MARK: - Actions

    private func applySuggestion(_ suggestion: Suggestion) {
        suggestTask?.cancel()
        suggestions = []
        if suggestion.text.hasPrefix("/") {
            text = suggestion.text + " "
        } else {
            text = suggestion.text
        }
        editorFocused = true
    }

    private func scheduleSuggestions(for value: String) {
        suggestTask?.cancel()
        let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSlash = query.hasPrefix("/")
            && !query.contains(" ")
            && !query.contains("\n")
            && query.count <= 48
        guard isSlash else {
            if !suggestions.isEmpty {
                suggestions = []
            }
            return
        }
        let sessionId = vm.sessionId
        let api = vm.api
        suggestTask = Task {
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
            } catch {
                return
            }
            if Task.isCancelled { return }
            do {
                let items = try await api.suggest(sessionId: sessionId, q: query)
                if Task.isCancelled { return }
                if text.trimmingCharacters(in: .whitespacesAndNewlines) == query {
                    suggestions = items
                }
            } catch {
                if !Task.isCancelled {
                    suggestions = []
                }
            }
        }
    }

    private func beginImageIngest() -> Int {
        ingestGeneration += 1
        isProcessingImage = true
        imageError = nil
        return ingestGeneration
    }

    private func finishImageIngest(generation: Int) {
        if generation == ingestGeneration {
            isProcessingImage = false
        }
    }

    private func ingestRawImage(_ raw: Data, generation: Int) {
        guard generation == ingestGeneration else { return }
        guard raw.count <= ImageProcessing.maxBytes else {
            imageError = settings.t("composer.image.tooBig")
            PlatformHaptics.play(.warning, tag: "attach.error")
            return
        }
        guard let output = ImageProcessing.compressForUpload(data: raw) else {
            imageError = settings.t("composer.image.tooBig")
            PlatformHaptics.play(.warning, tag: "attach.error")
            return
        }
        guard output.data.count <= ImageProcessing.maxBytes,
              output.base64Count <= ImageProcessing.maxBase64Count
        else {
            imageError = settings.t("composer.image.tooBig")
            PlatformHaptics.play(.warning, tag: "attach.error")
            return
        }
        imageData = output.data
        imagePreview = PlatformImage(data: output.data)
        let sizeText = "\(Int(output.pixelSize.width))×\(Int(output.pixelSize.height))"
        let bytesText = ByteCountFormatter.string(fromByteCount: Int64(output.data.count), countStyle: .file)
        imageInfo = "\(sizeText) · \(bytesText)"
        imageError = nil
        PlatformHaptics.play(.light, tag: "attach")
    }

    private func ingestExternalImage(_ raw: Data) {
        let generation = beginImageIngest()
        ingestRawImage(raw, generation: generation)
        finishImageIngest(generation: generation)
    }

    private func loadPickedItem(_ item: PhotosPickerItem) async {
        let generation = beginImageIngest()
        defer {
            pickerItem = nil
            finishImageIngest(generation: generation)
        }
        do {
            guard let raw = try await item.loadTransferable(type: Data.self) else {
                if generation == ingestGeneration {
                    imageError = settings.t("composer.image.loadFailed")
                }
                return
            }
            ingestRawImage(raw, generation: generation)
        } catch {
            if generation == ingestGeneration {
                imageError = settings.t("composer.image.loadFailed")
            }
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            Task { await ingestFileURL(url) }
        case .failure(let error):
            if (error as? CocoaError)?.code == .userCancelled { return }
            imageError = settings.t("composer.image.loadFailed")
        }
    }

    private func ingestFileURL(_ url: URL) async {
        let generation = beginImageIngest()
        defer { finishImageIngest(generation: generation) }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let raw = try Data(contentsOf: url)
            ingestRawImage(raw, generation: generation)
        } catch {
            if generation == ingestGeneration {
                imageError = settings.t("composer.image.loadFailed")
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard app.canWrite, !isProcessingImage, !vm.sending, let provider = providers.first else {
            return false
        }
        let generation = beginImageIngest()
        Task {
            defer { finishImageIngest(generation: generation) }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
               let data = await loadProviderData(provider, typeIdentifier: UTType.image.identifier) {
                ingestRawImage(data, generation: generation)
                return
            }
            if let url = await loadProviderFileURL(provider) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed { url.stopAccessingSecurityScopedResource() }
                }
                if let raw = try? Data(contentsOf: url) {
                    ingestRawImage(raw, generation: generation)
                    return
                }
            }
            if generation == ingestGeneration {
                imageError = settings.t("composer.image.loadFailed")
            }
        }
        return true
    }

    private func loadProviderData(_ provider: NSItemProvider, typeIdentifier: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    private func loadProviderFileURL(_ provider: NSItemProvider) async -> URL? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return nil }
        return await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var resolved: URL?
                if let url = item as? URL {
                    resolved = url
                } else if let url = item as? NSURL {
                    resolved = url as URL
                } else if let string = item as? String {
                    resolved = URL(string: string)
                } else if let data = item as? Data {
                    resolved = URL(dataRepresentation: data, relativeTo: nil)
                }
                continuation.resume(returning: resolved)
            }
        }
    }

    private func clearImage() {
        ingestGeneration += 1
        isProcessingImage = false
        imageData = nil
        imagePreview = nil
        imageInfo = ""
        imageError = nil
    }

    private func recallHistory() async {
        guard !isLoadingHistory else { return }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        if historyItems.isEmpty {
            do {
                let history = try await vm.api.history(sessionId: vm.sessionId)
                historyItems = history.items.filter {
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
            } catch {
                if APIErrorMessage.isCancellation(error) { return }
                vm.showToast(APIErrorMessage.describe(error, settings: settings), style: .error)
                return
            }
        }
        guard let recent = historyItems.first else {
            vm.showToast(settings.t("composer.history.empty"), style: .info)
            return
        }
        text = recent
        suggestions = []
        editorFocused = true
    }

    /// Restores an unsent draft after a view refresh or app relaunch (per session).
    private func restoreDraft() {
        guard text.isEmpty else { return }
        let saved = ComposerDraftStore.load(sessionId: vm.sessionId)
        if !saved.isEmpty { text = saved }
    }

    private func scheduleDraftSave(_ value: String) {
        draftSaveTask?.cancel()
        draftSaveTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            ComposerDraftStore.save(value, sessionId: vm.sessionId)
        }
    }

    private func send() async {
        guard !vm.sending, !isProcessingImage else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasImage = imageData != nil
        guard !trimmed.isEmpty || hasImage else { return }
        guard text.count <= Self.maxTextLength else {
            PlatformHaptics.play(.warning, tag: "composer.validation")
            vm.showToast(settings.t("composer.maxLengthHint"), style: .error)
            return
        }
        var base64: String?
        var mime: String?
        if let data = imageData {
            guard data.count <= ImageProcessing.maxBytes else {
                vm.showToast(settings.t("composer.image.tooBig"), style: .error)
                return
            }
            base64 = data.base64EncodedString()
            mime = "image/jpeg"
        }
        let deliverAs: String? = (steerNext && vm.sessionInfo.busy && vm.sessionInfo.live) ? "steer" : nil
        let ok = await vm.send(text: trimmed, imageBase64: base64, mime: mime, deliverAs: deliverAs)
        if ok {
            PlatformHaptics.play(.success, tag: "send")
            text = ""
            steerNext = false
            draftSaveTask?.cancel()
            ComposerDraftStore.clear(sessionId: vm.sessionId)
            clearImage()
            suggestions = []
            suggestTask?.cancel()
        } else {
            PlatformHaptics.play(.error, tag: "send.error")
        }
    }
}

#if os(iOS)
/// UIKit camera capture wrapper for the composer. Uses `UIImagePickerController`
/// so no extra capability/entitlement is required beyond `NSCameraUsageDescription`.
private struct CameraPicker: UIViewControllerRepresentable {
    let onImageData: (Data) -> Void

    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = ["public.image"]
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: CameraPicker

        init(_ parent: CameraPicker) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage,
               let data = image.jpegData(compressionQuality: 0.95) {
                parent.onImageData(data)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
#endif
