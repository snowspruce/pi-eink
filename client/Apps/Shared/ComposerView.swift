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
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var attachments: [PendingImage] = []
    @State private var processingImageCount = 0
    @State private var imageError: String?
    @State private var suggestions: [Suggestion] = []
    @State private var suggestTask: Task<Void, Never>?
    @State private var selectedSkill: SkillOption?
    @State private var isSkillPickerPresented = false
    @State private var historyItems: [String] = []
    @State private var isLoadingHistory = false
    @State private var isPhotoPickerPresented = false
    @State private var isCameraPresented = false
    @State private var isFileImporterPresented = false
    @State private var isDropTargeted = false
    @State private var ingestGeneration = 0
    /// While the agent is busy the reader can choose between the editable follow-up
    /// queue (default) and an immediate steer injected after the current turn.
    @State private var steerNext = false
    @FocusState private var editorFocused: Bool

    var body: some View {
        VStack(spacing: DSSpacing.sm) {
            if !suggestions.isEmpty {
                suggestionList
            }
            if !attachments.isEmpty || isProcessingImage {
                attachmentStrip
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
            // Save synchronously on every edit: a debounce window can lose a short draft
            // when the reader leaves immediately or the app is killed while suspended.
            ComposerDraftStore.save(newValue, sessionId: vm.sessionId)
        }
        .onChange(of: vm.sessionInfo.busy) { _, busy in
            if !busy { steerNext = false }
        }
        .onAppear {
            restoreDraft()
            #if DEBUG
            seedDebugAttachmentsIfNeeded()
            let env = ProcessInfo.processInfo.environment
            if env["PI_E2E_OPEN_SHEET"] == "skillPicker" {
                isSkillPickerPresented = true
            }
            if env["PI_E2E_AUTO_SEND"] == "1" {
                Task {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    await send()
                }
            }
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            // Leaving the foreground may precede a suspension/kill: flush current text.
            guard phase != .active else { return }
            ComposerDraftStore.save(text, sessionId: vm.sessionId)
        }
        .onChange(of: pickerItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            let items = newItems
            pickerItems = []
            Task { await loadPickedItems(items) }
        }
        .onDisappear {
            suggestTask?.cancel()
            ComposerDraftStore.save(text, sessionId: vm.sessionId)
        }
        .overlay { dropOverlay }
        .onDrop(of: [UTType.image.identifier, UTType.fileURL.identifier], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [.image],
            allowsMultipleSelection: true
        ) { result in
            handleFileImport(result)
        }
        .photosPicker(
            isPresented: $isPhotoPickerPresented,
            selection: $pickerItems,
            maxSelectionCount: max(1, OutgoingImage.maxCount - attachments.count),
            matching: .images
        )
        .sheet(isPresented: $isCameraPresented) {
            cameraSheet
        }
        .sheet(isPresented: $isSkillPickerPresented) {
            SkillPickerSheet(vm: vm, selectedSkill: selectedSkill) { skill in
                selectSkill(skill)
            }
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
        canSteer && (!trimmedText.isEmpty || !attachments.isEmpty || selectedSkill != nil)
            && !stopMode && selectedSkill == nil && !trimmedText.hasPrefix("/")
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
        VStack(alignment: .leading, spacing: .zero) {
            if let skill = selectedSkill {
                skillChip(skill)
            }
            HStack(alignment: .bottom, spacing: DSSpacing.xxs) {
                moreMenu
                editor
                sendButton
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.pill)
    }

    private func skillChip(_ skill: SkillOption) -> some View {
        HStack(spacing: .zero) {
            Button {
                isSkillPickerPresented = true
            } label: {
                HStack(spacing: DSSpacing.xs) {
                    DSIconView(icon: .sparkle, size: .small)
                    Text(skill.name)
                        .font(piFont(12, weight: .semibold, design: .monospaced, scale: scale))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(Color.piAccent)
                .padding(.leading, DSSpacing.sm)
                .frame(minWidth: DSHitTarget.minimum, minHeight: DSHitTarget.minimum,
                       alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(settings.t("composer.skill.selected")) \(skill.name)")
            .accessibilityHint(settings.t("composer.skill.changeHint"))
            .accessibilityIdentifier("composer.skillChip")

            Button {
                clearSelectedSkill()
            } label: {
                DSIconView(icon: .close, size: .small, weight: .semibold)
                    .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.piTextSecondary)
            .accessibilityLabel(settings.t("composer.skill.remove"))
            .accessibilityIdentifier("composer.skillChip.remove")
        }
        .padding(.trailing, DSSpacing.xxs)
        .dsSurface(Color.piElevated, cornerRadius: DSRadius.sm)
        .padding(.leading, DSSpacing.xs)
        .padding(.top, DSSpacing.xxs)
    }

    /// One compact "+" menu replaces the row of separate history/photo/attach buttons,
    /// matching the mobile Web composer's footprint.
    private var moreMenu: some View {
        Menu {
            Button {
                isSkillPickerPresented = true
            } label: {
                DSMenuLabel(title: settings.t("composer.skill"), icon: .sparkle)
            }
            .disabled(!canPickSkill)
            .accessibilityHint(settings.t("composer.skill.hint"))
            .accessibilityIdentifier("composer.skill")

            Divider()

            Button {
                isPhotoPickerPresented = true
            } label: {
                DSMenuLabel(title: settings.t("composer.photo"), icon: .photoOnRectangle)
            }
            .disabled(isProcessingImage || vm.sending || app.isReadOnly || selectedSkill != nil)
            .accessibilityIdentifier("composer.photo")

            Button {
                isFileImporterPresented = true
            } label: {
                DSMenuLabel(title: settings.t("composer.files"), icon: .folder)
            }
            .disabled(isProcessingImage || vm.sending || app.isReadOnly || selectedSkill != nil)
            .accessibilityIdentifier("composer.files")

            if cameraAvailable {
                Button {
                    isCameraPresented = true
                } label: {
                    DSMenuLabel(title: settings.t("composer.camera"), icon: .camera)
                }
                .disabled(isProcessingImage || vm.sending || app.isReadOnly || selectedSkill != nil)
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
            && attachments.count < OutgoingImage.maxCount
    }

    private var canPickSkill: Bool {
        app.canWrite && !vm.sending && !isProcessingImage
            && attachments.isEmpty && vm.sessionInfo.live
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

    private var editorPlaceholder: String {
        if let skill = selectedSkill {
            return String(format: settings.t("composer.placeholder.skill"), skill.name)
        }
        return settings.t("composer.placeholder")
    }

    private var editor: some View {
        TextField(editorPlaceholder, text: $text, axis: .vertical)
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
            && attachments.isEmpty && !isProcessingImage && selectedSkill == nil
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

    private var isProcessingImage: Bool { processingImageCount > 0 }

    @ViewBuilder
    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DSSpacing.sm) {
                ForEach(Array(attachments.enumerated()), id: \.element.id) { index, item in
                    attachmentTile(item, index: index)
                }
                if isProcessingImage {
                    HStack(spacing: DSSpacing.xs) {
                        ProgressView()
                            .controlSize(.small)
                        Text(settings.t("composer.image.processing"))
                            .font(piFont(11, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                    }
                    .padding(.horizontal, DSSpacing.sm)
                    .frame(height: 72)
                }
                if !attachments.isEmpty {
                    Text("\(attachments.count)/\(OutgoingImage.maxCount)")
                        .font(piFont(10, weight: .medium, design: .monospaced, scale: scale))
                        .monospacedDigit()
                        .foregroundStyle(Color.piTextSecondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, DSSpacing.gutter)
            .padding(.vertical, DSSpacing.xs)
        }
        .accessibilityIdentifier("composer.attachments")
    }

    private func attachmentTile(_ item: PendingImage, index: Int) -> some View {
        ZStack(alignment: .topTrailing) {
            ImageDataPreview(data: item.data)
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: DSRadius.cardCompact, style: .continuous))
                .accessibilityLabel(settings.t("composer.image.preview"))
                .accessibilityValue(item.info)
                .accessibilityIdentifier("composer.image.tile.\(index)")
            Button {
                removeAttachment(item.id)
            } label: {
                DSIconView(icon: .closeCircleFill, size: .regular)
                    .foregroundStyle(Color.piTextPrimary)
                    .frame(width: 30, height: 30)
                    .background(Color.piSurface)
                    .clipShape(Circle())
                    .frame(width: DSHitTarget.minimum, height: DSHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: DSSpacing.sm, y: -DSSpacing.sm)
            .accessibilityLabel(settings.t("composer.image.remove"))
            .accessibilityIdentifier("composer.image.remove.\(index)")
        }
        .frame(width: 72, height: 72)
        .help(item.info)
        .accessibilityElement(children: .contain)
    }

    // MARK: - State helpers

    private var sessionWillQueue: Bool {
        guard !(steerNext && canSteer) else { return false }
        return vm.sessionInfo.busy || vm.sessionInfo.pending || vm.sessionInfo.queued > 0
    }

    private var canSend: Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return app.canWrite && (!trimmed.isEmpty || !attachments.isEmpty || selectedSkill != nil)
            && !isProcessingImage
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
        guard selectedSkill == nil else {
            if !suggestions.isEmpty { suggestions = [] }
            return
        }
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

    private func ingestRawImage(_ raw: Data, generation: Int) {
        guard generation == ingestGeneration else { return }
        guard selectedSkill == nil else {
            imageError = settings.t("composer.skill.imageConflict")
            PlatformHaptics.play(.warning, tag: "attach.error")
            return
        }
        guard attachments.count < OutgoingImage.maxCount else {
            imageError = settings.t("composer.image.limit")
            PlatformHaptics.play(.warning, tag: "attach.error")
            return
        }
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
        let sizeText = "\(Int(output.pixelSize.width))×\(Int(output.pixelSize.height))"
        let bytesText = ByteCountFormatter.string(fromByteCount: Int64(output.data.count), countStyle: .file)
        attachments.append(PendingImage(data: output.data, info: "\(sizeText) · \(bytesText)"))
        imageError = nil
        PlatformHaptics.play(.light, tag: "attach")
    }

    private func ingestExternalImage(_ raw: Data) {
        let generation = ingestGeneration
        processingImageCount += 1
        ingestRawImage(raw, generation: generation)
        if generation == ingestGeneration {
            processingImageCount = max(0, processingImageCount - 1)
        }
    }

    private func loadPickedItems(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        let generation = ingestGeneration
        processingImageCount += 1
        imageError = nil
        defer {
            if generation == ingestGeneration {
                processingImageCount = max(0, processingImageCount - 1)
            }
        }
        for item in items {
            if generation != ingestGeneration || attachments.count >= OutgoingImage.maxCount { break }
            do {
                guard let raw = try await item.loadTransferable(type: Data.self) else {
                    if generation == ingestGeneration {
                        imageError = settings.t("composer.image.loadFailed")
                    }
                    continue
                }
                ingestRawImage(raw, generation: generation)
            } catch {
                if generation == ingestGeneration {
                    imageError = settings.t("composer.image.loadFailed")
                }
            }
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            Task { await ingestFileURLs(urls) }
        case .failure(let error):
            if (error as? CocoaError)?.code == .userCancelled { return }
            imageError = settings.t("composer.image.loadFailed")
        }
    }

    private func ingestFileURLs(_ urls: [URL]) async {
        let generation = ingestGeneration
        processingImageCount += 1
        imageError = nil
        defer {
            if generation == ingestGeneration {
                processingImageCount = max(0, processingImageCount - 1)
            }
        }
        for url in urls {
            if generation != ingestGeneration || attachments.count >= OutgoingImage.maxCount { break }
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
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard app.canWrite, !isProcessingImage, !vm.sending, !providers.isEmpty else {
            return false
        }
        let generation = ingestGeneration
        processingImageCount += 1
        imageError = nil
        Task {
            defer {
                if generation == ingestGeneration {
                    processingImageCount = max(0, processingImageCount - 1)
                }
            }
            for provider in providers {
                if generation != ingestGeneration || attachments.count >= OutgoingImage.maxCount { break }
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                   let data = await loadProviderData(provider, typeIdentifier: UTType.image.identifier) {
                    ingestRawImage(data, generation: generation)
                    continue
                }
                if let url = await loadProviderFileURL(provider) {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer {
                        if accessed { url.stopAccessingSecurityScopedResource() }
                    }
                    if let raw = try? Data(contentsOf: url) {
                        ingestRawImage(raw, generation: generation)
                        continue
                    }
                }
                if generation == ingestGeneration {
                    imageError = settings.t("composer.image.loadFailed")
                }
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

    private func removeAttachment(_ id: UUID) {
        attachments.removeAll { $0.id == id }
        imageError = nil
        PlatformHaptics.play(.light, tag: "attach.remove")
    }

    private func clearAttachments() {
        ingestGeneration += 1
        processingImageCount = 0
        attachments = []
        imageError = nil
    }

    #if DEBUG
    /// DEBUG-only fixture hook: comma-separated base64 images seeded on appear so the
    /// multi-image composer layout/send can be exercised by XCUITest without Photos UI.
    private func seedDebugAttachmentsIfNeeded() {
        guard attachments.isEmpty,
              let raw = ProcessInfo.processInfo.environment["PI_E2E_ATTACH_IMAGES"],
              !raw.isEmpty else { return }
        if selectedSkill != nil {
            selectedSkill = nil
            ComposerDraftStore.clearSkill(sessionId: vm.sessionId)
        }
        let generation = ingestGeneration
        for part in raw.split(separator: ",") {
            guard let data = Data(base64Encoded: String(part)) else { continue }
            ingestRawImage(data, generation: generation)
        }
    }
    #endif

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
        if selectedSkill == nil {
            let savedSkill = ComposerDraftStore.loadSkill(sessionId: vm.sessionId)
            if !savedSkill.isEmpty {
                selectedSkill = SkillOption(name: savedSkill)
            }
        }
    }

    private func selectSkill(_ skill: SkillOption) {
        selectedSkill = skill
        steerNext = false
        suggestions = []
        suggestTask?.cancel()
        ComposerDraftStore.saveSkill(skill.name, sessionId: vm.sessionId)
        editorFocused = true
    }

    private func clearSelectedSkill() {
        selectedSkill = nil
        ComposerDraftStore.clearSkill(sessionId: vm.sessionId)
        PlatformHaptics.play(.light, tag: "composer.skill.remove")
    }

    private func send() async {
        guard !vm.sending, !isProcessingImage else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasImages = !attachments.isEmpty
        guard selectedSkill == nil || !hasImages else {
            PlatformHaptics.play(.warning, tag: "composer.validation")
            vm.showToast(settings.t("composer.skill.imageConflict"), style: .error)
            return
        }
        guard !trimmed.isEmpty || hasImages || selectedSkill != nil else { return }
        let outgoingText: String
        if let skill = selectedSkill {
            outgoingText = trimmed.isEmpty ? "/skill:\(skill.name)" : "/skill:\(skill.name) \(trimmed)"
        } else {
            outgoingText = trimmed
        }
        guard outgoingText.count <= Self.maxTextLength else {
            PlatformHaptics.play(.warning, tag: "composer.validation")
            vm.showToast(settings.t("composer.maxLengthHint"), style: .error)
            return
        }
        guard attachments.count <= OutgoingImage.maxCount else {
            vm.showToast(settings.t("composer.image.limit"), style: .error)
            return
        }
        var outgoing: [OutgoingImage] = []
        for item in attachments {
            guard item.data.count <= ImageProcessing.maxBytes else {
                vm.showToast(settings.t("composer.image.tooBig"), style: .error)
                return
            }
            outgoing.append(OutgoingImage(data: item.data.base64EncodedString(), mime: "image/jpeg"))
        }
        let deliverAs: String? = (steerNext && vm.sessionInfo.busy && vm.sessionInfo.live
            && selectedSkill == nil && !outgoingText.hasPrefix("/")) ? "steer" : nil
        let ok = await vm.send(text: outgoingText, images: outgoing, deliverAs: deliverAs)
        if ok {
            PlatformHaptics.play(.success, tag: "send")
            text = ""
            selectedSkill = nil
            steerNext = false
            ComposerDraftStore.clear(sessionId: vm.sessionId)
            clearAttachments()
            imageError = nil
            suggestions = []
            suggestTask?.cancel()
        } else {
            PlatformHaptics.play(.error, tag: "send.error")
        }
    }
}

private struct PendingImage: Identifiable {
    let id = UUID()
    let data: Data
    let info: String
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
