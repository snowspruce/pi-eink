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
    @State private var isCameraPresented = false
    @State private var isFileImporterPresented = false
    @State private var isDropTargeted = false
    @State private var ingestGeneration = 0
    @FocusState private var editorFocused: Bool

    var body: some View {
        VStack(spacing: 6) {
            if !suggestions.isEmpty {
                suggestionList
            }
            if let preview = imagePreview {
                attachmentChip(preview: preview)
            }
            if isProcessingImage {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(settings.t("composer.image.processing"))
                        .font(.caption)
                        .foregroundStyle(Color.piTextSecondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
            }
            if let imageError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(imageError)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(Color.piDanger)
                .padding(.horizontal, 12)
                .accessibilityElement(children: .combine)
            }
            if app.isReadOnly {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                    Text(settings.t("composer.readonly"))
                        .font(.caption2)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.piWarning)
                .padding(.horizontal, 12)
                .accessibilityIdentifier("composer.readonly")
            }
            if sessionWillQueue && !app.isReadOnly {
                busyHint
            }
            inputRow
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .onChange(of: text) { _, newValue in
            scheduleSuggestions(for: newValue)
        }
        .onChange(of: pickerItem) { _, newItem in
            guard let newItem else { return }
            Task { await loadPickedItem(newItem) }
        }
        .onDisappear {
            suggestTask?.cancel()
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
        .sheet(isPresented: $isCameraPresented) {
            cameraSheet
        }
    }

    // MARK: - Subviews

    private var busyHint: some View {
        HStack(spacing: 6) {
            Image(systemName: "tray.and.arrow.down")
                .font(.caption2)
            Text(settings.t("composer.busyHint"))
                .font(.caption2)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color.piTextSecondary)
        .padding(.horizontal, 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(settings.t("composer.busyHint"))
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 4) {
            historyButton
            photoPicker
            attachMenu
            editor
            sendButton
        }
    }

    private var historyButton: some View {
        Button {
            Task { await recallHistory() }
        } label: {
            Group {
                if isLoadingHistory {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15 * scale, weight: .semibold))
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(canRecallHistory ? Color.accentColor : Color.piTextSecondary.opacity(0.5))
        .disabled(!canRecallHistory || isLoadingHistory)
        .accessibilityLabel(settings.t("composer.history"))
        .accessibilityHint(settings.t("a11y.composer.history.hint"))
    }

    private var photoPicker: some View {
        PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
            Group {
                if isProcessingImage {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 15 * scale))
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .disabled(isProcessingImage || vm.sending || app.isReadOnly)
        .accessibilityLabel(settings.t("composer.photo"))
        .accessibilityHint(settings.t("a11y.composer.photo.hint"))
        .accessibilityIdentifier("composer.photo")
    }

    private var attachMenu: some View {
        Menu {
            Button {
                isFileImporterPresented = true
            } label: {
                Label(settings.t("composer.files"), systemImage: "folder")
            }
            .accessibilityIdentifier("composer.files")
            if cameraAvailable {
                Button {
                    isCameraPresented = true
                } label: {
                    Label(settings.t("composer.camera"), systemImage: "camera")
                }
                .accessibilityIdentifier("composer.camera")
            }
        } label: {
            Image(systemName: "paperclip")
                .font(.system(size: 15 * scale))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .disabled(isProcessingImage || vm.sending || app.isReadOnly)
        .accessibilityLabel(settings.t("composer.attach"))
        .accessibilityHint(settings.t("a11y.composer.attach.hint"))
        .accessibilityIdentifier("composer.attach")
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
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(Color.accentColor.opacity(0.08))
                Label(settings.t("composer.dropHint"), systemImage: "arrow.down.doc")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(4)
            .allowsHitTesting(false)
            .accessibilityIdentifier("composer.dropHint")
        }
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(settings.t("composer.placeholder"))
                    .font(piFont(15, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 11)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            TextEditor(text: $text)
                .font(piFont(15, scale: scale))
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .focused($editorFocused)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .frame(height: editorHeight)
                .disabled(app.isReadOnly)
                .accessibilityLabel(settings.t("composer.placeholder"))
                .accessibilityHint(settings.t("a11y.composer.editor.hint"))
                .accessibilityIdentifier("composer.editor")
        }
        .background(Color.piSurface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.piSeparator.opacity(0.7), lineWidth: 1)
        )
    }

    private var sendButton: some View {
        Button {
            Task { await send() }
        } label: {
            Group {
                if vm.sending {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: sessionWillQueue ? "text.append" : "arrow.up.circle.fill")
                        .font(.system(size: 25 * scale))
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(canSend ? Color.accentColor : Color.piTextSecondary.opacity(0.45))
        .disabled(!canSend || vm.sending || app.isReadOnly)
        .accessibilityLabel(sessionWillQueue ? settings.t("composer.sendQueued") : settings.t("composer.send"))
        .accessibilityHint(settings.t("a11y.composer.send.hint"))
        .accessibilityIdentifier("composer.send")
    }

    private var suggestionList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(suggestions.enumerated()), id: \.offset) { item in
                    suggestionRow(item.element)
                    if item.offset < suggestions.count - 1 {
                        Divider()
                    }
                }
            }
        }
        .frame(maxHeight: 176)
        .background(Color.piSurface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.piSeparator.opacity(0.6), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(settings.t("composer.suggestions"))
    }

    private func suggestionRow(_ suggestion: Suggestion) -> some View {
        Button {
            applySuggestion(suggestion)
        } label: {
            HStack(spacing: 8) {
                Text(suggestion.text)
                    .font(.system(size: 13 * scale, weight: .semibold, design: .monospaced))
                if suggestion.current {
                    StatusBadge(text: settings.t("composer.suggestion.current"), color: .green)
                }
                if !suggestion.desc.isEmpty {
                    Text(suggestion.desc)
                        .font(.caption)
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(suggestion.text)
    }

    private func attachmentChip(preview: PlatformImage) -> some View {
        HStack(spacing: 10) {
            Image(platformImage: preview)
                .resizable()
                .scaledToFill()
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityLabel(settings.t("composer.image.preview"))
            VStack(alignment: .leading, spacing: 2) {
                Text(settings.t("composer.image.preview"))
                    .font(.caption.weight(.medium))
                Text(imageInfo)
                    .font(.caption2)
                    .foregroundStyle(Color.piTextSecondary)
            }
            Spacer(minLength: 0)
            Button {
                clearImage()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.piTextSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(settings.t("composer.image.remove"))
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(Color.piSurface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - State helpers

    private var sessionWillQueue: Bool {
        vm.sessionInfo.busy || vm.sessionInfo.pending || vm.sessionInfo.queued > 0
    }

    private var canSend: Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return app.canWrite && (!trimmed.isEmpty || imageData != nil) && !isProcessingImage
    }

    private var canRecallHistory: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !vm.sending
    }

    private var editorHeight: CGFloat {
        let lines = text.components(separatedBy: "\n").count
        let wrapped = max(lines, Int(ceil(Double(text.count) / 40.0)))
        let raw = CGFloat(wrapped) * 20 * scale + 18
        return min(PiLayout.editorMaxHeight(verticalSizeClass: vSize), max(44, raw))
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
        let ok = await vm.send(text: trimmed, imageBase64: base64, mime: mime)
        if ok {
            PlatformHaptics.play(.success, tag: "send")
            text = ""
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
