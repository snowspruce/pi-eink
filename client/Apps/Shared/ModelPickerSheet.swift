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
///
/// Long-list behavior: pinned search field (debounced server-side filtering), count in
/// the section header, list virtualization, and page loading both automatically when the
/// footer appears and via an explicit retry/load-more row. Older bridges without paging
/// metadata expose a legacy notice instead of a dead "more" text row.
struct ModelPickerSheet: View {
    @ObservedObject var vm: SessionViewModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appScale) private var scale

    @State private var options: [ModelOption] = []
    @State private var query = ""
    @State private var appliedQuery = ""
    @State private var totalModels: Int?
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var error: String?
    @State private var hasMore = false
    @State private var nextOffset = 0
    @State private var isLoadingMore = false
    @State private var loadMoreError: String?
    @State private var legacyBridge = false
    @State private var isReloadingBridge = false
    @State private var searchTask: Task<Void, Never>?
    @State private var loadGeneration = 0

    private let pageSize = 20
    /// pi thinking levels, rising order (pi-agent-core `ThinkingLevel`).
    static let thinkingLevels = ["off", "minimal", "low", "medium", "high", "xhigh", "max"]

    private var currentThinking: String {
        vm.sessionInfo.thinking.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var canSetThinking: Bool {
        vm.sessionInfo.live && vm.sessionInfo.canWrite
    }

    private func thinkingLabel(_ level: String) -> String {
        let key = "thinking.level.\(level)"
        let label = settings.t(key)
        return label == key ? level : label
    }

    var body: some View {
        DSSheetScaffold(
            title: settings.t("session.model.title"),
            doneTitle: settings.t("common.done"),
            doneIdentifier: "model.done"
        ) {
            VStack(spacing: 0) {
                thinkingRow
                searchBar
                content
            }
            .background(Color.piBackground.ignoresSafeArea())
            .task {
                if !hasLoaded { await load(query: "", reset: true) }
            }
            .onChange(of: query) { _, newValue in
                scheduleSearch(newValue)
            }
            .onDisappear { searchTask?.cancel() }
        }
    }

    /// pi's thinking strength (native `/thinking`). TUI-only command, but the bridge
    /// answers `/thinking <level>` via pi.setThinkingLevel and clamps to the model.
    /// Read-only/offline sessions still show the current level, just without the menu.
    private var thinkingRow: some View {
        Group {
            if canSetThinking {
                DSMenuRow(
                    title: settings.t("session.thinking.title"),
                    value: thinkingDisplay
                ) {
                    ForEach(Self.thinkingLevels, id: \.self) { level in
                        Button {
                            guard level != currentThinking else { return }
                            PlatformHaptics.play(.light, tag: "session.thinking.select")
                            Task { _ = await vm.setThinking(level) }
                        } label: {
                            Text(level == currentThinking
                                 ? "\(thinkingLabel(level)) \u{2713}"
                                 : thinkingLabel(level))
                        }
                    }
                }
            } else {
                DSFormRow(label: settings.t("session.thinking.title")) {
                    Text(thinkingDisplay)
                        .font(piFont(13, weight: .medium, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, DSSpacing.gutter)
        .frame(minHeight: DSHitTarget.minimum)
        .accessibilityIdentifier("thinking.menu")
        .accessibilityLabel(String(format: settings.t("session.thinking.label"), thinkingDisplay))
    }

    private var thinkingDisplay: String {
        currentThinking.isEmpty ? "\u{2014}" : thinkingLabel(currentThinking)
    }

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            DSInputField(
                text: $query,
                placeholder: settings.t("session.model.search"),
                icon: .search,
                identifier: "model.search",
                accessibilityLabel: settings.t("session.model.search"),
                clearAccessibilityLabel: settings.t("common.clear")
            )
            if !options.isEmpty && !isLoading && error == nil {
                Text(countTitle)
                    .font(piFont(11, scale: scale))
                    .monospacedDigit()
                    .foregroundStyle(Color.piTextSecondary)
                    .padding(.horizontal, DSSpacing.xs)
                    .accessibilityIdentifier("model.count")
            }
        }
        .padding(.horizontal, DSSpacing.gutter)
        .padding(.top, DSSpacing.sm)
        .padding(.bottom, DSSpacing.xs)
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && options.isEmpty {
            LoadingStateView(text: settings.t("session.model.loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error, options.isEmpty {
            ErrorStateView(message: error, retryTitle: settings.t("common.retry")) {
                Task { await load(query: trimmedQuery, reset: true) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if options.isEmpty {
            EmptyStateView(
                icon: trimmedQuery.isEmpty ? .cpu : .search,
                title: trimmedQuery.isEmpty
                    ? settings.t("session.model.empty")
                    : settings.t("session.model.noMatch"),
                message: ""
            )
            .accessibilityIdentifier(trimmedQuery.isEmpty ? "model.empty" : "model.search.empty")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            modelList
        }
    }

    private var modelList: some View {
        List {
            Section {
                ForEach(Array(options.enumerated()), id: \.element.id) { item in
                    optionRow(
                        item.element,
                        showProvider: item.offset == 0
                            || options[item.offset - 1].provider != item.element.provider
                    )
                    .listRowBackground(Color.piBackground)
                    .listRowSeparatorTint(Color.piSeparator)
                }
            }
            if hasMore || isLoadingMore || loadMoreError != nil {
                Section {
                    loadMoreRow
                        .listRowBackground(Color.piBackground)
                        .listRowSeparator(.hidden)
                }
            }
            if legacyBridge {
                Section {
                    VStack(alignment: .leading, spacing: DSSpacing.xs) {
                        Text(settings.t("session.model.legacyHint"))
                            .font(piFont(12, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("model.legacyHint")
                        Button {
                            Task { await reloadBridgeAndReloadModels() }
                        } label: {
                            HStack(spacing: DSSpacing.sm) {
                                DSIconView(icon: .refresh, size: .small)
                                Text(isReloadingBridge
                                     ? settings.t("session.model.reloading")
                                     : settings.t("session.model.reloadBridge"))
                                    .font(piFont(13, weight: .semibold, scale: scale))
                                if isReloadingBridge {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(Color.piAccent)
                            .frame(minHeight: DSHitTarget.minimum)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isReloadingBridge || vm.sessionInfo.busy || !vm.sessionInfo.canWrite)
                        .accessibilityLabel(settings.t("session.model.reloadBridge"))
                        .accessibilityIdentifier("model.reloadBridge")
                    }
                    .listRowBackground(Color.piBackground)
                    .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Color.piBackground.ignoresSafeArea())
    }

    @ViewBuilder
    private var loadMoreRow: some View {
        if isLoadingMore {
            HStack(spacing: DSSpacing.sm) {
                ProgressView()
                    .controlSize(.small)
                Text(settings.t("common.loading"))
                    .font(piFont(12, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: DSHitTarget.minimum)
            .accessibilityIdentifier("model.loadMore")
        } else {
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                Button {
                    Task { await loadMore() }
                } label: {
                    DSListRow(
                        title: loadMoreError == nil
                            ? settings.t("session.model.loadMore")
                            : settings.t("common.retry"),
                        icon: .chevronDown,
                        iconColor: .piAccent
                    )
                }
                .buttonStyle(.plain)
                .disabled(isLoadingMore)
                .accessibilityLabel(loadMoreError == nil
                                     ? settings.t("session.model.loadMore")
                                     : settings.t("common.retry"))
                .accessibilityIdentifier("model.loadMore")
                if let loadMoreError {
                    Text(loadMoreError)
                        .font(piFont(12, scale: scale))
                        .foregroundStyle(Color.piDanger)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("model.loadMore.error")
                }
            }
            .onAppear {
                guard hasMore, !isLoadingMore, loadMoreError == nil else { return }
                Task { await loadMore() }
            }
        }
    }

    private var countTitle: String {
        if let total = totalModels {
            if options.count < total {
                return String(format: settings.t("session.model.countPartial"), options.count, total)
            }
            return String(format: settings.t("session.model.count"), total)
        }
        return String(format: settings.t("session.model.count"), options.count)
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func modelQuery(_ value: String) -> String {
        value.isEmpty ? "/model " : "/model \(value)"
    }

    private func scheduleSearch(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != appliedQuery else { return }
        searchTask?.cancel()
        searchTask = Task {
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
            } catch {
                return
            }
            if Task.isCancelled { return }
            await load(query: trimmed, reset: true)
        }
    }

    private func optionRow(_ option: ModelOption, showProvider: Bool) -> some View {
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
                subtitle: showProvider && !option.provider.isEmpty ? option.provider : nil,
                titleSize: 14,
                titleDesign: .monospaced,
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

    private func reloadBridgeAndReloadModels() async {
        guard !isReloadingBridge else { return }
        isReloadingBridge = true
        defer { isReloadingBridge = false }
        guard await vm.reloadSession() else { return }
        for _ in 0..<6 {
            try? await Task.sleep(nanoseconds: 900_000_000)
            do {
                let page = try await vm.api.suggestPage(
                    sessionId: vm.sessionId,
                    q: modelQuery(appliedQuery),
                    offset: 0,
                    limit: pageSize
                )
                apply(page, reset: true)
                hasLoaded = true
                if !legacyBridge { break }
            } catch {
                continue
            }
        }
    }

    private func load(query rawQuery: String, reset: Bool) async {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        loadGeneration += 1
        let generation = loadGeneration
        isLoadingMore = false
        loadMoreError = nil
        hasMore = false
        legacyBridge = false
        nextOffset = 0
        totalModels = nil
        isLoading = true
        error = nil
        if reset {
            options = []
            appliedQuery = trimmed
        }
        do {
            let page = try await vm.api.suggestPage(
                sessionId: vm.sessionId,
                q: modelQuery(trimmed),
                offset: 0,
                limit: pageSize
            )
            guard generation == loadGeneration else { return }
            apply(page, reset: true)
            isLoading = false
            hasLoaded = true
        } catch let err {
            guard generation == loadGeneration else { return }
            if APIErrorMessage.isCancellation(err) {
                isLoading = false
                return
            }
            isLoading = false
            error = APIErrorMessage.describe(err, settings: settings)
        }
    }

    private func loadMore() async {
        guard hasMore, !isLoadingMore else { return }
        let generation = loadGeneration
        isLoadingMore = true
        loadMoreError = nil
        do {
            let page = try await vm.api.suggestPage(
                sessionId: vm.sessionId,
                q: modelQuery(appliedQuery),
                offset: nextOffset,
                limit: pageSize
            )
            guard generation == loadGeneration else { return }
            apply(page, reset: false)
            isLoadingMore = false
        } catch let err {
            guard generation == loadGeneration else { return }
            isLoadingMore = false
            if APIErrorMessage.isCancellation(err) { return }
            loadMoreError = APIErrorMessage.describe(err, settings: settings)
        }
    }

    private func apply(_ page: SuggestionPage, reset: Bool) {
        var parsed: [ModelOption] = []
        var seen = reset ? Set<String>() : Set(options.map(\.id))
        var sawSentinel = false
        var pageCount = 0
        for item in page.items {
            let raw = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty {
                if !item.desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    sawSentinel = true
                }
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
            nextOffset = pageCount
            if let total = page.total {
                totalModels = total
            } else if page.hasMore {
                totalModels = nil
            } else {
                totalModels = parsed.count
            }
            legacyBridge = sawSentinel && !page.hasMore && page.total == nil
        } else {
            options.append(contentsOf: parsed)
            nextOffset += pageCount
            if let total = page.total {
                totalModels = total
            }
            legacyBridge = legacyBridge || (sawSentinel && !page.hasMore && page.total == nil)
        }
        hasMore = page.hasMore
    }
}
