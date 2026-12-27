import SwiftUI
import PiKit

@MainActor
final class WorkbenchViewModel: ObservableObject {
    let api: APIClient

    @Published private(set) var attention: [SessionSummary] = []
    @Published private(set) var focus: SessionSummary?
    @Published private(set) var recent: [SessionSummary] = []
    @Published private(set) var isLoading = false
    @Published private(set) var error: Error?
    @Published private(set) var hasLoaded = false
    @Published private(set) var pinnedFocusId = ""

    private static let focusDefaultsKey = "pi.workbench.focusSessionId"
    private var loadGeneration = 0

    init(api: APIClient) {
        self.api = api
        #if DEBUG
        if ProcessInfo.processInfo.environment["PI_E2E_RESET_WORKBENCH_FOCUS"] == "1" {
            UserDefaults.standard.removeObject(forKey: Self.focusDefaultsKey)
        }
        #endif
        self.pinnedFocusId = UserDefaults.standard.string(forKey: Self.focusDefaultsKey) ?? ""
    }

    /// Pin a session as the workbench focus; an empty/nil id restores auto focus.
    func setPinnedFocus(_ id: String?) async {
        let clean = (id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.focusDefaultsKey)
        } else {
            UserDefaults.standard.set(clean, forKey: Self.focusDefaultsKey)
        }
        pinnedFocusId = clean
        await load()
    }

    func loadIfNeeded() async {
        guard !hasLoaded else { return }
        await load()
    }

    func load(silent: Bool = false) async {
        loadGeneration += 1
        let generation = loadGeneration
        if !silent { isLoading = true }
        defer {
            if generation == loadGeneration {
                isLoading = false
            }
        }
        do {
            let focusQuery = pinnedFocusId.isEmpty ? nil : pinnedFocusId
            let workbench = try await api.workbench(focus: focusQuery)
            guard generation == loadGeneration else { return }
            attention = workbench.attention
            focus = workbench.focus
            recent = workbench.recent
            error = nil
            hasLoaded = true
        } catch {
            guard generation == loadGeneration else { return }
            if APIErrorMessage.isCancellation(error) { return }
            if !silent || !hasLoaded {
                self.error = error
            }
        }
    }
}

/// Home workbench content: needs-you items, current focus, recent sessions and the
/// secondary projects entry. Kept on `List` so pull-to-refresh and row separators stay
/// native; cards live inside list rows.
struct WorkbenchHomeView: View {
    @ObservedObject var vm: WorkbenchViewModel
    let onOpenSession: (SessionSummary) -> Void
    let onOpenProjects: () -> Void
    var showsProjectsEntry: Bool = true

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.piReduceMotion) private var reduceMotion
    @State private var expandedAttention = false
    @State private var showFocusPicker = false

    private let rowInsets = EdgeInsets(
        top: DSSpacing.xs,
        leading: DSSpacing.gutter,
        bottom: DSSpacing.xs,
        trailing: DSSpacing.gutter
    )

    var body: some View {
        content
            .sheet(isPresented: $showFocusPicker) {
                FocusPickerSheet(vm: vm) { id in
                    showFocusPicker = false
                    Task { await vm.setPinnedFocus(id) }
                }
                .environmentObject(settings)
                .sheetSizing(minWidth: 320, minHeight: 360)
            }
    }

    private var content: some View {
        Group {
            if !vm.hasLoaded && vm.error == nil {
                LoadingStateView(text: settings.t("home.workbench.loading"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.piBackground.ignoresSafeArea())
            } else if let error = vm.error, !vm.hasLoaded {
                ErrorStateView(
                    message: APIErrorMessage.describe(error, settings: settings),
                    retryTitle: settings.t("common.retry")
                ) {
                    Task { await vm.load() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.piBackground.ignoresSafeArea())
            } else {
                workbenchList
            }
        }
    }

    private var workbenchList: some View {
        List {
            if let error = vm.error, vm.hasLoaded {
                DSBanner(
                    icon: .warning,
                    text: APIErrorMessage.describe(error, settings: settings),
                    color: .piWarning,
                    identifier: "home.workbench.error"
                )
                .listRowBackground(Color.piBackground)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: DSSpacing.xs, leading: DSSpacing.gutter,
                                          bottom: DSSpacing.xs, trailing: DSSpacing.gutter))
            }

            if !vm.attention.isEmpty {
                Section {
                    let shownAttention = expandedAttention
                        ? vm.attention
                        : Array(vm.attention.prefix(3))
                    ForEach(Array(shownAttention.enumerated()), id: \.element.id) { item in
                        Button {
                            onOpenSession(item.element)
                        } label: {
                            WorkbenchAttentionCard(session: item.element)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparator(.hidden)
                        .listRowInsets(rowInsets)
                        .accessibilityIdentifier("home.attention.\(item.element.id)")
                    }
                    if vm.attention.count > 3 {
                        Button {
                            withAnimation(reduceMotion ? nil : DSMotion.standard) {
                                expandedAttention.toggle()
                            }
                        } label: {
                            HStack(spacing: DSSpacing.sm) {
                                Text(expandedAttention
                                     ? settings.t("home.workbench.lessAttention")
                                     : String(format: settings.t("home.workbench.moreAttention"),
                                              vm.attention.count - 3))
                                    .font(piFont(12, weight: .medium, scale: scale))
                                    .foregroundStyle(Color.piAccent)
                                Spacer(minLength: 0)
                                DSIconView(icon: expandedAttention ? .chevronUp : .chevronDown,
                                           size: .tiny)
                                    .foregroundStyle(Color.piAccent)
                            }
                            .frame(minHeight: DSHitTarget.minimum)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparator(.hidden)
                        .listRowInsets(rowInsets)
                        .accessibilityIdentifier("home.attention.more")
                    }
                } header: {
                    DSSectionHeader(title: settings.t("home.workbench.attention"))
                }
            }

            if let focus = vm.focus {
                Section {
                    Button {
                        onOpenSession(focus)
                    } label: {
                        WorkbenchFocusCard(session: focus)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.piBackground)
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets)
                    .accessibilityIdentifier("home.focus")
                } header: {
                    HStack(spacing: DSSpacing.sm) {
                        DSSectionHeader(title: settings.t("home.workbench.focus"))
                        Spacer(minLength: 0)
                        Button {
                            showFocusPicker = true
                        } label: {
                            HStack(spacing: DSSpacing.xxs) {
                                Text(settings.t("home.workbench.switchFocus"))
                                    .font(piFont(11, weight: .semibold, scale: scale))
                                DSIconView(icon: .chevronDown, size: .micro, weight: .semibold)
                            }
                            .foregroundStyle(Color.piAccent)
                            .frame(minHeight: DSHitTarget.minimum)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(settings.t("home.workbench.switchFocus"))
                        .accessibilityIdentifier("home.focus.switch")
                    }
                }
            }

            if !vm.recent.isEmpty {
                Section {
                    ForEach(Array(vm.recent.enumerated()), id: \.element.id) { item in
                        Button {
                            onOpenSession(item.element)
                        } label: {
                            WorkbenchRecentRow(session: item.element)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.piBackground)
                        .listRowSeparatorTint(Color.piSeparator)
                        .listRowInsets(rowInsets)
                        .accessibilityIdentifier("home.recent.\(item.element.id)")
                    }
                } header: {
                    DSSectionHeader(title: settings.t("home.workbench.recent"))
                }
            }

            if vm.attention.isEmpty && vm.focus == nil && vm.recent.isEmpty {
                Section {
                    EmptyStateView(
                        icon: .bubbleLeftRight,
                        title: settings.t("home.workbench.empty.title"),
                        message: settings.t("home.workbench.empty.message")
                    )
                    .listRowBackground(Color.piBackground)
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets)
                }
            }

            if showsProjectsEntry {
                Section {
                    Button(action: onOpenProjects) {
                        DSListRow(
                            title: settings.t("home.allProjects"),
                            icon: .folder,
                            iconColor: .piAccent,
                            showsChevron: true
                        )
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.piBackground)
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets)
                    .accessibilityIdentifier("home.projects")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await vm.load() }
        .frame(maxWidth: PiLayout.regularMaxContentWidth)
        .frame(maxWidth: .infinity)
        .background(Color.piBackground.ignoresSafeArea())
    }
}

struct WorkbenchAttentionCard: View {
    let session: SessionSummary
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        HStack(alignment: .top, spacing: DSSpacing.md) {
            DSIconView(icon: waitIcon, size: .regular)
                .foregroundStyle(Color.piWarning)
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                HStack(spacing: DSSpacing.sm) {
                    LiveBadge(text: waitLabel, color: .piWarning)
                    Text(projectName)
                        .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(timeText)
                        .font(piFont(11, design: .monospaced, scale: scale))
                        .monospacedDigit()
                        .foregroundStyle(Color.piTextSecondary)
                }
                Text(title)
                    .font(piFont(15, weight: .medium, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
            }
            DSIconView(icon: .chevronRight, size: .tiny)
                .foregroundStyle(Color.piTextSecondary)
                .padding(.top, DSSpacing.xs)
        }
        .padding(DSSpacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsSurface(Color.piSurface, cornerRadius: DSRadius.card)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var waitLabel: String {
        let key = "session.waiting.\(session.waiting)"
        let value = settings.t(key)
        return value == key ? session.waiting : value
    }

    private var waitIcon: DSIcon {
        switch session.waiting {
        case "approval": return .shieldFill
        case "ask": return .questionBubbleFill
        default: return .clock
        }
    }

    private var projectName: String {
        WorkbenchFormatting.projectName(session)
    }

    private var title: String {
        session.title.isEmpty ? settings.t("project.untitled") : session.title
    }

    private var timeText: String {
        AppFormatting.sessionTime(session.updatedAt, language: settings.effectiveLanguage)
    }
}

struct WorkbenchFocusCard: View {
    let session: SessionSummary
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        DSCard(padding: DSSpacing.lg, cornerRadius: DSRadius.card) {
            VStack(alignment: .leading, spacing: DSSpacing.md) {
                HStack(spacing: DSSpacing.sm) {
                    Text(WorkbenchFormatting.projectName(session))
                        .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(timeText)
                        .font(piFont(11, design: .monospaced, scale: scale))
                        .monospacedDigit()
                        .foregroundStyle(Color.piTextSecondary)
                }
                Text(session.title.isEmpty ? settings.t("project.untitled") : session.title)
                    .font(piFont(17, weight: .semibold, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
                HStack(spacing: DSSpacing.sm) {
                    if session.live {
                        WorkbenchStatusBadge(session: session)
                    }
                    if session.messageCount > 0 {
                        Text(String(format: settings.t("project.messages"), session.messageCount))
                            .font(piFont(11, scale: scale))
                            .monospacedDigit()
                            .foregroundStyle(Color.piTextSecondary)
                    }
                    Spacer(minLength: 0)
                    DSLabel(title: settings.t("home.workbench.open"), icon: .chevronRight)
                        .font(piFont(12, weight: .semibold, scale: scale))
                        .foregroundStyle(Color.piAccent)
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var timeText: String {
        AppFormatting.sessionTime(session.updatedAt, language: settings.effectiveLanguage)
    }
}

struct WorkbenchRecentRow: View {
    let session: SessionSummary
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    var body: some View {
        HStack(alignment: .center, spacing: DSSpacing.sm) {
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                HStack(spacing: DSSpacing.sm) {
                    Text(WorkbenchFormatting.projectName(session))
                        .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                        .foregroundStyle(Color.piTextSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(timeText)
                        .font(piFont(11, design: .monospaced, scale: scale))
                        .monospacedDigit()
                        .foregroundStyle(Color.piTextSecondary)
                }
                Text(session.title.isEmpty ? settings.t("project.untitled") : session.title)
                    .font(piFont(15, weight: .medium, scale: scale))
                    .foregroundStyle(Color.piTextPrimary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                HStack(spacing: DSSpacing.sm) {
                    if session.live {
                        WorkbenchStatusBadge(session: session)
                    }
                    if session.messageCount > 0 {
                        Text(String(format: settings.t("project.messages"), session.messageCount))
                            .font(piFont(11, scale: scale))
                            .monospacedDigit()
                            .foregroundStyle(Color.piTextSecondary)
                    }
                    Spacer(minLength: 0)
                }
            }
            DSIconView(icon: .chevronRight, size: .tiny)
                .foregroundStyle(Color.piTextSecondary)
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var timeText: String {
        AppFormatting.sessionTime(session.updatedAt, language: settings.effectiveLanguage)
    }
}

struct WorkbenchStatusBadge: View {
    let session: SessionSummary
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        if !session.waiting.isEmpty {
            LiveBadge(text: waitLabel, color: .piWarning)
        } else if session.busy {
            LiveBadge(text: settings.t("project.session.running"), color: .piAccent, animated: true)
        } else {
            LiveBadge(text: settings.t("project.session.live"), color: .piSuccess)
        }
    }

    private var waitLabel: String {
        let key = "session.waiting.\(session.waiting)"
        let value = settings.t(key)
        return value == key ? session.waiting : value
    }
}

private struct FocusPickerSheet: View {
    @ObservedObject var vm: WorkbenchViewModel
    let onSelect: (String?) -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    private var candidates: [SessionSummary] {
        var out: [SessionSummary] = []
        var seen = Set<String>()
        let ordered = [vm.focus].compactMap { $0 } + vm.attention + vm.recent
        for session in ordered where seen.insert(session.id).inserted {
            out.append(session)
        }
        return out
    }

    private var pinnedEffective: String {
        candidates.contains(where: { $0.id == vm.pinnedFocusId }) ? vm.pinnedFocusId : ""
    }

    var body: some View {
        DSSheetScaffold(
            title: settings.t("home.workbench.focus.picker"),
            doneTitle: settings.t("common.done"),
            doneIdentifier: "focus.done"
        ) {
            List {
                Section {
                    Button {
                        choose(nil)
                    } label: {
                        DSListRow(
                            title: settings.t("home.workbench.focus.auto"),
                            subtitle: settings.t("home.workbench.focus.auto.subtitle"),
                            icon: .refreshCircle,
                            iconColor: .piAccent,
                            trailing: {
                                if pinnedEffective.isEmpty {
                                    DSIconView(icon: .checkmark, size: .regular, weight: .semibold)
                                        .foregroundStyle(Color.piAccent)
                                }
                            }
                        )
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.piBackground)
                    .listRowSeparatorTint(Color.piSeparator)
                    .accessibilityIdentifier("home.focus.option.auto")
                }
                if !candidates.isEmpty {
                    Section {
                        ForEach(candidates) { session in
                            Button {
                                choose(session.id)
                            } label: {
                                DSListRow(
                                    title: session.title.isEmpty
                                        ? settings.t("project.untitled")
                                        : session.title,
                                    subtitle: WorkbenchFormatting.projectName(session),
                                    trailing: {
                                        if pinnedEffective == session.id {
                                            DSIconView(icon: .checkmark, size: .regular, weight: .semibold)
                                                .foregroundStyle(Color.piAccent)
                                        }
                                    }
                                )
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.piBackground)
                            .listRowSeparatorTint(Color.piSeparator)
                            .accessibilityIdentifier("home.focus.option.\(session.id)")
                        }
                    } header: {
                        DSSectionHeader(title: settings.t("home.workbench.focus.sessions"))
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.piBackground.ignoresSafeArea())
        }
    }

    private func choose(_ id: String?) {
        onSelect(id)
    }
}

enum WorkbenchFormatting {
    static func projectName(_ session: SessionSummary) -> String {
        let name = session.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let cwd = session.cwd.isEmpty ? session.project : session.cwd
        let base = (cwd as NSString).lastPathComponent
        return base.isEmpty ? cwd : base
    }
}
