import SwiftUI
import PiKit

/// A pi skill command exposed as `/skill:<name>`. The sheet strips the command prefix
/// for display; sending still goes through the bridge's normal slash-template path.
struct SkillOption: Identifiable, Hashable {
    let name: String
    let description: String

    var id: String { name }

    init(name: String, description: String = "") {
        self.name = name
        self.description = description
    }

    init?(suggestion: Suggestion) {
        let raw = suggestion.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "/skill:"
        guard raw.lowercased().hasPrefix(prefix) else { return nil }
        if let group = suggestion.group, !group.isEmpty, group != "skill" { return nil }
        let name = String(raw.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        self.name = name
        self.description = suggestion.desc.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Locally remembered recent skills (device-wide, newest first, bounded).
enum SkillRecentStore {
    static let key = "pi.skillRecent"
    static let limit = 5

    static func load(defaults: UserDefaults = .standard) -> [String] {
        let names = defaults.stringArray(forKey: key) ?? []
        var seen = Set<String>()
        var out: [String] = []
        for raw in names {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(name).inserted else { continue }
            out.append(name)
            if out.count >= limit { break }
        }
        return out
    }

    static func record(_ name: String, defaults: UserDefaults = .standard) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var names = load(defaults: defaults).filter { $0 != trimmed }
        names.insert(trimmed, at: 0)
        defaults.set(Array(names.prefix(limit)), forKey: key)
    }
}

/// Skill catalog picker launched from the composer "+" menu. Reuses the model picker's
/// sheet/search/list pattern and loads the session's `/skill:` commands with paging so
/// the full catalog can be filtered locally by name or description.
struct SkillPickerSheet: View {
    @ObservedObject var vm: SessionViewModel
    let selectedSkill: SkillOption?
    let onSelect: (SkillOption) -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appScale) private var scale

    @State private var skills: [SkillOption] = []
    @State private var query = ""
    @State private var recent: [String] = SkillRecentStore.load()
    @State private var isLoading = false
    @State private var error: String?
    @State private var hasLoaded = false

    private let pageSize = 50
    private let maxPages = 20

    var body: some View {
        DSSheetScaffold(
            title: settings.t("skillPicker.title"),
            cancelTitle: settings.t("common.cancel"),
            cancelIdentifier: "skillPicker.cancel"
        ) {
            VStack(spacing: .zero) {
                if vm.sessionInfo.trusted == false {
                    DSBanner(
                        icon: .warningFill,
                        text: settings.t("skillPicker.untrusted"),
                        color: .piWarning,
                        identifier: "skillPicker.untrusted",
                        accessibilityLabel: settings.t("skillPicker.untrusted")
                    )
                    .padding(.horizontal, DSSpacing.gutter)
                    .padding(.top, DSSpacing.sm)
                }
                searchBar
                content
            }
            .background(Color.piBackground.ignoresSafeArea())
            .task {
                if !hasLoaded { await load() }
            }
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var recentSkills: [SkillOption] {
        guard trimmedQuery.isEmpty else { return [] }
        return recent.compactMap { name in
            skills.first { $0.name == name }
        }
    }

    private var filteredSkills: [SkillOption] {
        let q = trimmedQuery
        guard !q.isEmpty else { return skills }
        return skills.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.description.localizedCaseInsensitiveContains(q)
        }
    }

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            DSInputField(
                text: $query,
                placeholder: settings.t("skillPicker.search"),
                icon: .search,
                identifier: "skillPicker.search",
                accessibilityLabel: settings.t("skillPicker.search"),
                clearAccessibilityLabel: settings.t("common.clear")
            )
            if !skills.isEmpty && !isLoading && error == nil {
                Text(String(format: settings.t("skillPicker.count"), filteredSkills.count))
                    .font(piFont(11, scale: scale))
                    .monospacedDigit()
                    .foregroundStyle(Color.piTextSecondary)
                    .padding(.horizontal, DSSpacing.xs)
                    .accessibilityIdentifier("skillPicker.count")
            }
        }
        .padding(.horizontal, DSSpacing.gutter)
        .padding(.top, DSSpacing.sm)
        .padding(.bottom, DSSpacing.xs)
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && skills.isEmpty {
            LoadingStateView(text: settings.t("skillPicker.loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error, skills.isEmpty {
            ErrorStateView(message: error, retryTitle: settings.t("common.retry")) {
                Task { await load() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if skills.isEmpty {
            EmptyStateView(
                icon: .sparkle,
                title: settings.t("skillPicker.empty"),
                message: settings.t("skillPicker.emptyHint")
            )
            .accessibilityIdentifier("skillPicker.empty")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if filteredSkills.isEmpty {
            EmptyStateView(
                icon: .search,
                title: settings.t("skillPicker.noMatch"),
                message: settings.t("skillPicker.noMatchHint")
            )
            .accessibilityIdentifier("skillPicker.noMatch")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            skillList
        }
    }

    private var skillList: some View {
        List {
            if !recentSkills.isEmpty {
                Section {
                    ForEach(recentSkills) { skill in
                        skillRow(skill)
                            .listRowBackground(Color.piBackground)
                            .listRowSeparatorTint(Color.piSeparator)
                    }
                } header: {
                    DSSectionHeader(title: settings.t("skillPicker.recent"))
                }
            }
            Section {
                ForEach(filteredSkills) { skill in
                    skillRow(skill)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparatorTint(Color.piSeparator)
                }
            } header: {
                DSSectionHeader(title: trimmedQuery.isEmpty
                                ? settings.t("skillPicker.all")
                                : settings.t("skillPicker.results"))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Color.piBackground.ignoresSafeArea())
    }

    private func skillRow(_ skill: SkillOption) -> some View {
        Button {
            select(skill)
        } label: {
            HStack(alignment: .top, spacing: DSSpacing.md) {
                VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                    HStack(spacing: DSSpacing.xs) {
                        Text(skill.name)
                            .font(piFont(14, weight: .semibold, design: .monospaced, scale: scale))
                            .foregroundStyle(Color.piTextPrimary)
                        if selectedSkill?.name == skill.name {
                            DSIconView(icon: .checkmark, size: .small, weight: .semibold)
                                .foregroundStyle(Color.piAccent)
                        }
                    }
                    if !skill.description.isEmpty {
                        Text(skill.description)
                            .font(piFont(12, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, DSSpacing.xs)
            .frame(minHeight: DSHitTarget.minimum)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(skill.description.isEmpty
                            ? skill.name
                            : "\(skill.name), \(skill.description)")
        .accessibilityValue(selectedSkill?.name == skill.name
                            ? settings.t("composer.suggestion.current")
                            : "")
        .accessibilityAddTraits(selectedSkill?.name == skill.name ? [.isSelected] : [])
        .accessibilityIdentifier("skillPicker.row.\(skill.name)")
    }

    private func select(_ skill: SkillOption) {
        PlatformHaptics.play(.selection, tag: "composer.skill.select")
        SkillRecentStore.record(skill.name)
        onSelect(skill)
        dismiss()
    }

    private func load() async {
        isLoading = true
        error = nil
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            var collected: [SkillOption] = []
            var seen = Set<String>()
            var offset = 0
            for _ in 0..<maxPages {
                let page = try await vm.api.suggestPage(
                    sessionId: vm.sessionId,
                    q: "/skill:",
                    offset: offset,
                    limit: pageSize
                )
                var pageCount = 0
                for item in page.items {
                    guard let option = SkillOption(suggestion: item) else { continue }
                    pageCount += 1
                    if seen.insert(option.name).inserted {
                        collected.append(option)
                    }
                }
                guard page.hasMore, pageCount > 0 else { break }
                offset += pageCount
                if let total = page.total, offset >= total { break }
            }
            skills = collected.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            recent = SkillRecentStore.load()
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            if skills.isEmpty {
                self.error = APIErrorMessage.describe(error, settings: settings)
            }
        }
    }
}
