import SwiftUI
import PiKit

struct ModelOption: Identifiable, Equatable {
    let id: String
    let provider: String
    let isCurrent: Bool
}

/// Tap-to-switch model picker opened from the model name in the session status bar.
/// Reads the bridge's `/suggest?q=/model ` pool (the only place the model registry lives);
/// selecting a row sends the real `/model provider/id` command and dismisses immediately.
struct ModelPickerSheet: View {
    @ObservedObject var vm: SessionViewModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appScale) private var scale

    @State private var options: [ModelOption] = []
    @State private var notes: [String] = []
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var error: String?
    @State private var hasMore = false
    @State private var nextOffset = 0
    @State private var isLoadingMore = false
    @State private var loadMoreError: String?

    var body: some View {
        DSSheetScaffold(
            title: settings.t("session.model.title"),
            doneTitle: settings.t("common.done"),
            doneIdentifier: "model.done"
        ) {
            content
                .task {
                    if !hasLoaded { await load() }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && options.isEmpty {
            LoadingStateView(text: settings.t("session.model.loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.piBackground.ignoresSafeArea())
        } else if let error, options.isEmpty {
            ErrorStateView(message: error, retryTitle: settings.t("common.retry")) {
                Task { await load() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.piBackground.ignoresSafeArea())
        } else if options.isEmpty {
            EmptyStateView(
                icon: .cpu,
                title: settings.t("session.model.empty"),
                message: ""
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.piBackground.ignoresSafeArea())
        } else {
            List {
                Section {
                    ForEach(options) { option in
                        optionRow(option)
                            .listRowBackground(Color.piBackground)
                            .listRowSeparatorTint(Color.piSeparator)
                    }
                }
                if hasMore || loadMoreError != nil {
                    Section {
                        if hasMore {
                            Button {
                                Task { await loadMore() }
                            } label: {
                                DSListRow(
                                    title: isLoadingMore
                                        ? settings.t("common.loading")
                                        : settings.t("session.model.loadMore"),
                                    icon: .chevronDown,
                                    iconColor: .piAccent
                                ) {
                                    if isLoadingMore {
                                        ProgressView()
                                            .controlSize(.small)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(isLoadingMore)
                            .listRowBackground(Color.piBackground)
                            .listRowSeparatorTint(Color.piSeparator)
                            .accessibilityLabel(isLoadingMore
                                                 ? settings.t("common.loading")
                                                 : settings.t("session.model.loadMore"))
                            .accessibilityIdentifier("model.loadMore")
                        }
                        if let loadMoreError {
                            Text(loadMoreError)
                                .font(.caption)
                                .foregroundStyle(Color.piDanger)
                                .listRowBackground(Color.piBackground)
                                .listRowSeparator(.hidden)
                                .accessibilityIdentifier("model.loadMore.error")
                        }
                    }
                }
                if !notes.isEmpty {
                    Section {
                        ForEach(notes, id: \.self) { note in
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(Color.piTextSecondary)
                                .listRowBackground(Color.piBackground)
                                .listRowSeparator(.hidden)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.piBackground.ignoresSafeArea())
        }
    }

    private func optionRow(_ option: ModelOption) -> some View {
        Button {
            guard !option.isCurrent else {
                dismiss()
                return
            }
            PlatformHaptics.play(.light, tag: "session.model.select")
            let label = option.id
            dismiss()
            Task { @MainActor in
                await vm.switchModel(label)
            }
        } label: {
            DSListRow(
                title: option.id,
                subtitle: option.provider.isEmpty ? nil : option.provider,
                trailing: {
                    if option.isCurrent {
                        DSIconView(icon: .checkmark, size: .regular, weight: .semibold)
                            .foregroundStyle(Color.piAccent)
                    }
                }
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.isCurrent
                            ? "\(option.id), \(settings.t("session.model.current"))"
                            : option.id)
        .accessibilityIdentifier("model.option.\(option.id)")
    }

    private func load() async {
        isLoading = true
        error = nil
        loadMoreError = nil
        defer { isLoading = false }
        do {
            let page = try await vm.api.suggestPage(
                sessionId: vm.sessionId,
                q: "/model ",
                offset: 0,
                limit: 20
            )
            apply(page, reset: true)
            hasLoaded = true
        } catch let err {
            if APIErrorMessage.isCancellation(err) { return }
            error = APIErrorMessage.describe(err, settings: settings)
        }
    }

    private func loadMore() async {
        guard hasMore, !isLoadingMore else { return }
        isLoadingMore = true
        loadMoreError = nil
        defer { isLoadingMore = false }
        do {
            let page = try await vm.api.suggestPage(
                sessionId: vm.sessionId,
                q: "/model ",
                offset: nextOffset,
                limit: 20
            )
            apply(page, reset: false)
        } catch let err {
            if APIErrorMessage.isCancellation(err) { return }
            loadMoreError = APIErrorMessage.describe(err, settings: settings)
        }
    }

    private func apply(_ page: SuggestionPage, reset: Bool) {
        var parsed: [ModelOption] = []
        var seen = reset ? Set<String>() : Set(options.map(\.id))
        var more: [String] = []
        var pageCount = 0
        for item in page.items {
            let raw = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty {
                let note = item.desc.trimmingCharacters(in: .whitespacesAndNewlines)
                if !note.isEmpty && !page.hasMore { more.append(note) }
                continue
            }
            if raw == "/model" { continue }
            pageCount += 1
            let label: String
            if raw.hasPrefix("/model ") {
                label = String(raw.dropFirst("/model ".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                label = raw
            }
            guard !label.isEmpty, seen.insert(label).inserted else { continue }
            let providerParts = item.desc
                .split(separator: "·", maxSplits: 1)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let provider = providerParts.last ?? item.desc
            parsed.append(ModelOption(id: label, provider: provider, isCurrent: item.current))
        }
        if reset {
            options = parsed
            notes = page.hasMore ? [] : more
            nextOffset = (page.offset ?? 0) + pageCount
        } else {
            options.append(contentsOf: parsed)
            if !page.hasMore { notes = more }
            nextOffset = (page.offset ?? nextOffset) + pageCount
        }
        hasMore = page.hasMore
    }
}
