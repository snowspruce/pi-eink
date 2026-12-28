import SwiftUI
import PiKit

struct QueueSheet: View {
    @ObservedObject var vm: SessionViewModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appScale) private var scale

    @State private var newText = ""
    @State private var editTarget: QueueItem?
    @State private var editText = ""
    @State private var isSavingEdit = false

    var body: some View {
        DSSheetScaffold(
            title: settings.t("queue.title"),
            doneTitle: settings.t("common.done"),
            doneIdentifier: "queue.done"
        ) {
            content
                .task {
                    if vm.sessionInfo.live {
                        await vm.refreshQueue()
                    }
                }
        }
        .overlay {
            if editTarget != nil {
                editOverlay
            }
        }
        .toastOverlay($vm.toast)
    }

    @ViewBuilder
    private var content: some View {
        VStack(spacing: 0) {
            if vm.sessionInfo.pending {
                DSBanner(
                    icon: .infoCircleFill,
                    text: settings.t("queue.desktopPending"),
                    color: .piInfo,
                    identifier: "queue.desktopPending",
                    accessibilityLabel: settings.t("queue.desktopPending")
                )
                .padding(.horizontal, DSSpacing.gutter)
                .padding(.top, DSSpacing.sm)
            }
            if vm.queue.isEmpty {
                EmptyStateView(
                    icon: .tray,
                    title: settings.t("queue.empty.title"),
                    message: settings.t("queue.empty.message")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Section {
                        ForEach(Array(vm.queue.enumerated()), id: \.element.id) { item in
                            queueRow(item.element, listIndex: item.offset)
                                .listRowBackground(Color.piBackground)
                                .listRowSeparatorTint(Color.piSeparator)
                        }
                    } header: {
                        DSSectionHeader(title: String(format: settings.t("queue.count"), vm.queue.count))
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
            Divider()
            footerBar
        }
        .background(Color.piBackground.ignoresSafeArea())
    }

    private func queueRow(_ item: QueueItem, listIndex: Int) -> some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            HStack(alignment: .top, spacing: DSSpacing.sm) {
                Text("#\(item.i)")
                    .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                    .monospacedDigit()
                    .foregroundStyle(Color.piTextSecondary)
                    .padding(.top, DSSpacing.xxs)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.text.isEmpty ? settings.t("queue.emptyText") : item.text)
                        .font(piFont(15, scale: scale))
                        .lineLimit(4)
                    HStack(spacing: DSSpacing.md) {
                        if item.image {
                            DSLabel(title: settings.t("queue.image"), icon: .photo)
                                .font(piFont(11, scale: scale))
                                .foregroundStyle(Color.piTextSecondary)
                        }
                        if item.at > 0 {
                            Text(AppFormatting.sessionTime(String(Int(item.at)), language: settings.effectiveLanguage))
                                .font(piFont(11, scale: scale))
                                .foregroundStyle(Color.piTextSecondary)
                        }
                    }
                    .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: DSSpacing.xs) {
                Button {
                    Task { await vm.moveQueueItem(index: item.i, delta: -1) }
                } label: {
                    DSIconView(icon: .arrowUp, size: .small)
                }
                .buttonStyle(DSQuietButtonStyle(tint: .piTextSecondary, scale: scale, size: .inline))
                .disabled(listIndex == 0 || vm.busyAction != nil || app.isReadOnly)
                .accessibilityLabel(settings.t("queue.moveUp"))

                Button {
                    Task { await vm.moveQueueItem(index: item.i, delta: 1) }
                } label: {
                    DSIconView(icon: .arrowDown, size: .small)
                }
                .buttonStyle(DSQuietButtonStyle(tint: .piTextSecondary, scale: scale, size: .inline))
                .disabled(listIndex >= vm.queue.count - 1 || vm.busyAction != nil || app.isReadOnly)
                .accessibilityLabel(settings.t("queue.moveDown"))

                Spacer(minLength: 0)

                Button {
                    openEdit(item)
                } label: {
                    DSLabel(title: settings.t("queue.edit"), icon: .pencil)
                }
                .buttonStyle(DSQuietButtonStyle(tint: .piAccent, scale: scale, size: .inline))
                .disabled(vm.busyAction != nil || app.isReadOnly)
                .accessibilityLabel(settings.t("queue.edit"))
                .accessibilityIdentifier("queue.edit.\(item.i)")

                Button(role: .destructive) {
                    Task { await vm.deleteQueueItem(index: item.i) }
                } label: {
                    DSLabel(title: settings.t("queue.delete"), icon: .trash)
                }
                .buttonStyle(DSQuietButtonStyle(tint: .piDanger, scale: scale, size: .inline))
                .disabled(vm.busyAction != nil || app.isReadOnly)
                .accessibilityLabel(settings.t("queue.delete"))
            }
        }
        .padding(.vertical, DSSpacing.xxs)
    }

    private var editOverlay: some View {
        ZStack {
            DSOverlay.scrim
                .ignoresSafeArea()
                .onTapGesture { cancelEdit() }
            VStack(alignment: .leading, spacing: DSSpacing.lg) {
                Text(settings.t("queue.edit.title"))
                    .font(piFont(17, weight: .semibold, scale: scale))
                TextEditor(text: $editText)
                    .font(piFont(14, scale: scale))
                    .frame(minHeight: 110)
                    .dsField(minHeight: 110, horizontalPadding: 6)
                    .accessibilityIdentifier("queue.edit.text")
                HStack(spacing: DSSpacing.cardInset) {
                    Button(settings.t("queue.edit.cancel")) {
                        cancelEdit()
                    }
                    .buttonStyle(DSSecondaryButtonStyle(scale: scale, size: .compact))
                    .disabled(isSavingEdit)
                    .accessibilityLabel(settings.t("queue.edit.cancel"))
                    .accessibilityIdentifier("queue.edit.cancel")

                    Spacer(minLength: 0)

                    Button {
                        Task { await saveEdit() }
                    } label: {
                        HStack(spacing: DSSpacing.sm) {
                            if isSavingEdit {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(settings.t("queue.edit.save"))
                        }
                    }
                    .buttonStyle(DSFilledButtonStyle(
                        tint: .piAccent,
                        onTint: .piOnAccent,
                        scale: scale,
                        size: .compact
                    ))
                    .disabled(
                        isSavingEdit
                            || vm.busyAction != nil || app.isReadOnly
                            || app.isReadOnly
                            || (editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                && !(editTarget?.image ?? false))
                    )
                    .accessibilityLabel(settings.t("queue.edit.save"))
                    .accessibilityIdentifier("queue.edit.save")
                }
            }
            .padding(DSSpacing.gutter)
            .frame(maxWidth: 420)
            .background(Color.piBackground)
            .clipShape(RoundedRectangle(cornerRadius: DSRadius.sheet, style: .continuous))
            .dsShadow(DSShadow.modal)
            .padding(DSSpacing.xxl)
        }
    }

    private func openEdit(_ item: QueueItem) {
        editText = item.text
        editTarget = item
    }

    private func cancelEdit() {
        editTarget = nil
        editText = ""
    }

    private func saveEdit() async {
        guard let target = editTarget, !isSavingEdit else { return }
        let trimmed = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSavingEdit = true
        defer { isSavingEdit = false }
        let ok = await vm.editQueueItem(index: target.i, text: trimmed)
        if ok {
            editTarget = nil
            editText = ""
        }
    }

    private var footerBar: some View {
        VStack(spacing: DSSpacing.md) {
            HStack(spacing: DSSpacing.md) {
                DSInputField(
                    text: $newText,
                    placeholder: settings.t("queue.add.placeholder"),
                    accessibilityLabel: settings.t("queue.add.placeholder"),
                    clearAccessibilityLabel: settings.t("common.clear")
                )
                Button {
                    let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    Task {
                        let ok = await vm.addQueueItem(text: trimmed)
                        if ok { newText = "" }
                    }
                } label: {
                    Text(settings.t("queue.add"))
                }
                .buttonStyle(DSFilledButtonStyle(
                    tint: .piAccent,
                    onTint: .piOnAccent,
                    scale: scale,
                    size: .compact
                ))
                .disabled(
                    newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || vm.busyAction != nil || app.isReadOnly
                        || !vm.sessionInfo.live
                )
            }
            HStack(spacing: DSSpacing.cardInset) {
                Button {
                    Task { await vm.runQueue() }
                } label: {
                    DSLabel(title: settings.t("queue.run"), icon: .playFill)
                }
                .buttonStyle(DSFilledButtonStyle(
                    tint: .piAccent,
                    onTint: .piOnAccent,
                    scale: scale,
                    size: .compact,
                    fillsWidth: true
                ))
                .disabled(vm.queue.isEmpty || vm.busyAction != nil || app.isReadOnly || !vm.sessionInfo.live)
                .accessibilityLabel(settings.t("queue.run"))

                Button(role: .destructive) {
                    Task { await vm.clearQueue() }
                } label: {
                    DSLabel(title: settings.t("queue.clear"), icon: .trash)
                }
                .buttonStyle(DSSecondaryButtonStyle(
                    scale: scale,
                    size: .compact,
                    fillsWidth: true,
                    foreground: .piDanger
                ))
                .disabled(vm.queue.isEmpty || vm.busyAction != nil || app.isReadOnly || !vm.sessionInfo.live)
                .accessibilityLabel(settings.t("queue.clear"))
            }
            if !vm.sessionInfo.live {
                Text(settings.t("action.offlineHint"))
                    .font(piFont(11, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
            }
        }
        .padding(DSSpacing.lg)
        .background(Color.piBackground)
    }
}
