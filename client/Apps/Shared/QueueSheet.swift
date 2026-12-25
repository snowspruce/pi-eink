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
        NavigationStack {
            content
                .navigationTitle(settings.t("queue.title"))
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(settings.t("common.done")) { dismiss() }
                            .accessibilityIdentifier("queue.done")
                    }
                }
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
            if vm.queue.isEmpty {
                EmptyStateView(
                    icon: "tray",
                    title: settings.t("queue.empty.title"),
                    message: settings.t("queue.empty.message")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Section {
                        ForEach(Array(vm.queue.enumerated()), id: \.element.id) { item in
                            queueRow(item.element, listIndex: item.offset)
                        }
                    } header: {
                        Text(String(format: settings.t("queue.count"), vm.queue.count))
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
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Text("#\(item.i)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.text.isEmpty ? settings.t("queue.emptyText") : item.text)
                        .font(piFont(14, scale: scale))
                        .lineLimit(4)
                    HStack(spacing: 8) {
                        if item.image {
                            Label(settings.t("queue.image"), systemImage: "photo")
                                .font(.caption2)
                                .foregroundStyle(Color.piTextSecondary)
                        }
                        if item.at > 0 {
                            Text(AppFormatting.sessionTime(String(Int(item.at)), language: settings.effectiveLanguage))
                                .font(.caption2)
                                .foregroundStyle(Color.piTextSecondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 4) {
                Button {
                    Task { await vm.moveQueueItem(index: item.i, delta: -1) }
                } label: {
                    Image(systemName: "arrow.up")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(listIndex == 0 || vm.busyAction != nil || app.isReadOnly)
                .accessibilityLabel(settings.t("queue.moveUp"))

                Button {
                    Task { await vm.moveQueueItem(index: item.i, delta: 1) }
                } label: {
                    Image(systemName: "arrow.down")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(listIndex >= vm.queue.count - 1 || vm.busyAction != nil || app.isReadOnly)
                .accessibilityLabel(settings.t("queue.moveDown"))

                Spacer(minLength: 0)

                Button {
                    openEdit(item)
                } label: {
                    Label(settings.t("queue.edit"), systemImage: "pencil")
                        .font(.caption)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.bordered)
                .disabled(vm.busyAction != nil || app.isReadOnly)
                .accessibilityLabel(settings.t("queue.edit"))
                .accessibilityIdentifier("queue.edit.\(item.i)")

                Button(role: .destructive) {
                    Task { await vm.deleteQueueItem(index: item.i) }
                } label: {
                    Label(settings.t("queue.delete"), systemImage: "trash")
                        .font(.caption)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.bordered)
                .disabled(vm.busyAction != nil || app.isReadOnly)
                .accessibilityLabel(settings.t("queue.delete"))
            }
        }
        .padding(.vertical, 2)
    }

    private var editOverlay: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture { cancelEdit() }
            VStack(alignment: .leading, spacing: 12) {
                Text(settings.t("queue.edit.title"))
                    .font(piFont(16, weight: .semibold, scale: scale))
                TextEditor(text: $editText)
                    .font(piFont(14, scale: scale))
                    .frame(minHeight: 110)
                    .padding(6)
                    .background(Color.piSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.piSeparator.opacity(0.7), lineWidth: 1)
                    )
                    .accessibilityIdentifier("queue.edit.text")
                HStack(spacing: 10) {
                    Button(settings.t("queue.edit.cancel")) {
                        cancelEdit()
                    }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
                    .disabled(isSavingEdit)
                    .accessibilityLabel(settings.t("queue.edit.cancel"))
                    .accessibilityIdentifier("queue.edit.cancel")

                    Spacer(minLength: 0)

                    Button {
                        Task { await saveEdit() }
                    } label: {
                        HStack(spacing: 6) {
                            if isSavingEdit {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(settings.t("queue.edit.save"))
                        }
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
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
            .padding(16)
            .frame(maxWidth: 420)
            .background(Color.piBackground)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(radius: 12)
            .padding(24)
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
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField(settings.t("queue.add.placeholder"), text: $newText)
                    .textFieldStyle(.plain)
                    .font(piFont(14, scale: scale))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(Color.piSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.piSeparator.opacity(0.7), lineWidth: 1)
                    )
                    .accessibilityLabel(settings.t("queue.add.placeholder"))
                Button {
                    let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    Task {
                        let ok = await vm.addQueueItem(text: trimmed)
                        if ok { newText = "" }
                    }
                } label: {
                    Text(settings.t("queue.add"))
                        .font(piFont(14, weight: .semibold, scale: scale))
                        .frame(minHeight: 44)
                        .padding(.horizontal, 10)
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || vm.busyAction != nil || app.isReadOnly
                        || !vm.sessionInfo.live
                )
            }
            HStack(spacing: 10) {
                Button {
                    Task { await vm.runQueue() }
                } label: {
                    Label(settings.t("queue.run"), systemImage: "play.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(vm.queue.isEmpty || vm.busyAction != nil || app.isReadOnly || !vm.sessionInfo.live)
                .accessibilityLabel(settings.t("queue.run"))

                Button(role: .destructive) {
                    Task { await vm.clearQueue() }
                } label: {
                    Label(settings.t("queue.clear"), systemImage: "trash")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(vm.queue.isEmpty || vm.busyAction != nil || app.isReadOnly || !vm.sessionInfo.live)
                .accessibilityLabel(settings.t("queue.clear"))
            }
            if !vm.sessionInfo.live {
                Text(settings.t("action.offlineHint"))
                    .font(.caption2)
                    .foregroundStyle(Color.piTextSecondary)
            }
        }
        .padding(12)
        .background(Color.piBackground)
    }
}
