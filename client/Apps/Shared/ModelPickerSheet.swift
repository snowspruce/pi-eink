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

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(settings.t("session.model.title"))
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(settings.t("common.done")) { dismiss() }
                            .accessibilityIdentifier("model.done")
                    }
                }
                .task {
                    if !hasLoaded { await load() }
                }
        }
        .background(Color.piBackground.ignoresSafeArea())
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
                icon: "cpu",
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
                    }
                }
                if !notes.isEmpty {
                    Section {
                        ForEach(notes, id: \.self) { note in
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(Color.piTextSecondary)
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
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.id)
                        .font(piFont(15, weight: option.isCurrent ? .semibold : .regular, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .lineLimit(2)
                    if !option.provider.isEmpty {
                        Text(option.provider)
                            .font(.caption)
                            .foregroundStyle(Color.piTextSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if option.isCurrent {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14 * scale, weight: .semibold))
                        .foregroundStyle(Color.piAccent)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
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
        defer { isLoading = false }
        do {
            let items = try await vm.api.suggest(sessionId: vm.sessionId, q: "/model ")
            var parsed: [ModelOption] = []
            var seen = Set<String>()
            var more: [String] = []
            for item in items {
                let raw = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.isEmpty {
                    let note = item.desc.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !note.isEmpty { more.append(note) }
                    continue
                }
                if raw == "/model" { continue }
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
            options = parsed
            notes = more
            hasLoaded = true
        } catch let err {
            if APIErrorMessage.isCancellation(err) { return }
            error = APIErrorMessage.describe(err, settings: settings)
        }
    }
}
