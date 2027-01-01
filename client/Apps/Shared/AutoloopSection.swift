import SwiftUI
import PiKit

/// agent-autoloop decision section for the home workbench (iOS + macOS).
///
/// Render priority (docs/AUTOLOOP_SPEC.md §6.2):
///   unavailable / disabled / ok == nil → hidden (parent checks `isVisible`)
///   ok == false → banner only
///   readonly (`canWrite == false`) → status line only
///   full caps → decision cards (+ status); with no open cards → status + recent
///
/// On iOS the section owns its `Section` so every part is a regular list row with
/// the same chrome as the neighbouring Home sections (header + monospaced count,
/// monospaced status meta, cards, `DSListRow` recent decisions with separators).
struct AutoloopSection: View {
    @ObservedObject var vm: WorkbenchViewModel
    let canWrite: Bool

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale

    /// Cards answered in this instance stay hidden until the snapshot catches up
    /// (ids are never reopened by the hub, so the set needs no cleanup).
    @State private var decidedLocal: Set<Int> = []
    @State private var pendingCardId: Int?
    @State private var textDrafts: [Int: String] = [:]
    @State private var actionError: String?

    /// Same insets as the Home cards/rows; banners keep the banner-row insets.
    fileprivate static let rowInsets = EdgeInsets(
        top: DSSpacing.sm,
        leading: DSSpacing.gutter,
        bottom: DSSpacing.sm,
        trailing: DSSpacing.gutter
    )
    fileprivate static let bannerInsets = EdgeInsets(
        top: DSSpacing.xs,
        leading: DSSpacing.gutter,
        bottom: DSSpacing.xs,
        trailing: DSSpacing.gutter
    )
    private static let recentLimit = 5

    static func isVisible(_ overview: AutoloopOverview?) -> Bool {
        guard let overview, overview.enabled else { return false }
        return overview.ok != nil
    }

    var body: some View {
        if let overview = vm.autoloop, overview.enabled, let ok = overview.ok {
            if !ok {
                DSBanner(
                    icon: .warning,
                    text: settings.t(bannerKey(overview.error)),
                    color: .piWarning,
                    identifier: "autoloop.banner"
                )
                .autoloopRow(insets: AutoloopSection.bannerInsets)
                .id("autoloop")
            } else {
                #if os(iOS)
                if let spec = headerSpec(overview) {
                    Section {
                        rows(overview)
                    } header: {
                        sectionHeader(spec)
                    }
                } else {
                    Section {
                        rows(overview)
                    }
                }
                #else
                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                    if let spec = headerSpec(overview) {
                        sectionHeader(spec)
                    }
                    rows(overview)
                }
                #endif
            }
        }
    }

    // MARK: - Rows

    /// Open cards → "等你拍板" + open count; idle → "最近决策" + shown count;
    /// readonly keeps the bare status line (no header, nothing to decide).
    private func headerSpec(_ overview: AutoloopOverview) -> (key: String, count: Int)? {
        guard canWrite else { return nil }
        let visible = visibleCards(overview)
        if !visible.isEmpty {
            return ("autoloop.section.title", visible.count)
        }
        let recent = recentItems(overview)
        if !recent.isEmpty {
            return ("autoloop.recent.title", recent.count)
        }
        return nil
    }

    private func sectionHeader(_ spec: (key: String, count: Int)) -> some View {
        WorkbenchSectionHeader(
            title: settings.t(spec.key),
            count: spec.count,
            countAccessibilityLabel: String(format: settings.t("home.workbench.count"), spec.count)
        )
    }

    @ViewBuilder
    private func rows(_ overview: AutoloopOverview) -> some View {
        // The status meta leads in every state, so it is also the scroll target of
        // `piapp://autoloop`.
        if let status = overview.status {
            statusLine(status)
                .autoloopRow()
                .id("autoloop")
        }
        if let actionError {
            DSBanner(
                icon: .warning,
                text: actionError,
                color: .piWarning,
                identifier: "autoloop.actionError"
            )
            .autoloopRow(insets: AutoloopSection.bannerInsets)
        }
        let visible = visibleCards(overview)
        if canWrite && !visible.isEmpty {
            ForEach(visible) { card in
                cardView(card)
                    .autoloopRow()
            }
        } else if canWrite {
            let recent = recentItems(overview)
            ForEach(Array(recent.enumerated()), id: \.element.id) { item in
                recentRow(item.element)
                    .autoloopRow(separator: item.offset == recent.count - 1 ? .hidden : .visible)
            }
        }
    }

    private func visibleCards(_ overview: AutoloopOverview) -> [AutoloopCard] {
        overview.cards.filter { !decidedLocal.contains($0.id) }
    }

    private func recentItems(_ overview: AutoloopOverview) -> [AutoloopRecentCard] {
        Array(overview.recent.prefix(Self.recentLimit))
    }

    // MARK: - Card

    private func cardView(_ card: AutoloopCard) -> some View {
        DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
            VStack(alignment: .leading, spacing: DSSpacing.md) {
                VStack(alignment: .leading, spacing: DSSpacing.xs) {
                    if !card.rule.isEmpty {
                        Text(card.rule)
                            .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                            .lineLimit(1)
                    }
                    Text(card.title.isEmpty ? settings.t("autoloop.section.title") : card.title)
                        .font(piFont(15, weight: .semibold, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !card.text.isEmpty {
                    MarkdownTextView(text: card.text, scale: scale)
                        .lineLimit(6)
                }
                if !card.options.isEmpty {
                    optionButtons(card)
                } else {
                    HStack(spacing: DSSpacing.sm) {
                        DSInputField(
                            text: draftBinding(card.id),
                            placeholder: settings.t("autoloop.answer.placeholder"),
                            showsClear: false,
                            identifier: "autoloop.input.\(card.id)"
                        )
                        Button(settings.t("autoloop.answer.send")) {
                            let text = (textDrafts[card.id] ?? "")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !text.isEmpty else { return }
                            answer(card, text: text)
                        }
                        .buttonStyle(DSFilledButtonStyle(
                            tint: .piAccent,
                            onTint: .piOnAccent,
                            scale: scale,
                            size: .compact
                        ))
                        .disabled(pendingCardId != nil
                            || (textDrafts[card.id] ?? "")
                                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("autoloop.send.\(card.id)")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("autoloop.card.\(card.id)")
    }

    /// Card actions stay auto-width compact buttons (DESIGN.md): one trailing row
    /// when the options fit, otherwise a leading-aligned stack so long labels never
    /// truncate.
    private func optionButtons(_ card: AutoloopCard) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DSSpacing.md) {
                ForEach(Array(card.options.enumerated()), id: \.offset) { index, option in
                    optionButton(card, index: index, option: option)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                ForEach(Array(card.options.enumerated()), id: \.offset) { index, option in
                    optionButton(card, index: index, option: option)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func optionButton(_ card: AutoloopCard, index: Int, option: String) -> some View {
        if card.recommend == index {
            optionAction(card, index: index, option: option)
                .buttonStyle(DSFilledButtonStyle(
                    tint: .piAccent, onTint: .piOnAccent, scale: scale, size: .compact))
        } else {
            optionAction(card, index: index, option: option)
                .buttonStyle(DSSecondaryButtonStyle(scale: scale, size: .compact))
        }
    }

    private func optionAction(_ card: AutoloopCard, index: Int, option: String) -> some View {
        Button {
            answer(card, choice: index)
        } label: {
            Text(option)
        }
        .disabled(pendingCardId != nil)
        .accessibilityIdentifier("autoloop.option.\(card.id).\(index)")
    }

    private func draftBinding(_ cardId: Int) -> Binding<String> {
        Binding(
            get: { textDrafts[cardId] ?? "" },
            set: { textDrafts[cardId] = $0 }
        )
    }

    private func answer(_ card: AutoloopCard, choice: Int? = nil, text: String? = nil) {
        guard canWrite, pendingCardId == nil else { return }
        pendingCardId = card.id
        actionError = nil
        Task { @MainActor in
            do {
                let response = try await vm.api.autoloopAnswer(
                    cardId: card.id, choice: choice, text: text)
                if response.ok {
                    PlatformHaptics.play(.light, tag: "autoloop.answer")
                    decidedLocal.insert(card.id)
                    textDrafts[card.id] = ""
                } else {
                    actionError = settings.t("autoloop.action.failed")
                }
            } catch let apiError as APIError {
                // 409 already_answered: the reload below converges on the server state.
                if apiError.statusCode != 409 {
                    actionError = settings.t("autoloop.action.failed")
                }
            } catch {
                actionError = settings.t("autoloop.action.failed")
            }
            await vm.load(silent: true)
            pendingCardId = nil
        }
    }

    // MARK: - Status / recent

    private func statusLine(_ status: AutoloopStatus) -> some View {
        var parts: [String] = [
            String(format: settings.t("autoloop.status.line"), status.running,
                   status.queued, status.doneToday, status.openCards),
        ]
        if let cost = status.costToday {
            parts.append(String(format: settings.t("autoloop.status.cost"), cost))
        } else if status.costMissing > 0 {
            parts.append(String(format: settings.t("autoloop.status.cost.incomplete"),
                                status.costMissing))
        }
        // Operational counters read like the neighbouring meta lines: 11pt monospaced.
        return Text(parts.joined(separator: " · "))
            .font(piFont(11, weight: .medium, design: .monospaced, scale: scale))
            .monospacedDigit()
            .foregroundStyle(Color.piTextSecondary)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("autoloop.status")
    }

    private func recentRow(_ item: AutoloopRecentCard) -> some View {
        let title = item.title.isEmpty ? settings.t("autoloop.section.title") : item.title
        let time = item.decidedAtOrClosedAt.map {
            AppFormatting.sessionTime($0, language: settings.effectiveLanguage)
        }
        return DSListRow(title: title) {
            if let time {
                Text(time)
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .monospacedDigit()
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, time].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier("autoloop.recent.\(item.id)")
    }

    private func bannerKey(_ error: String?) -> String {
        switch error ?? "" {
        case "hub_unreachable":
            return "autoloop.banner.hub_unreachable"
        case "owner_key_missing":
            return "autoloop.banner.owner_key_missing"
        case "hub_auth_failed":
            return "autoloop.banner.hub_auth_failed"
        case "hub_bad_response":
            return "autoloop.banner.hub_bad_response"
        default:
            return "autoloop.banner.unknown"
        }
    }
}

private extension View {
    /// List-row chrome shared by every autoloop row (DESIGN.md "line-separated
    /// lists"): page-coloured row background, separators only in the quiet tint.
    func autoloopRow(
        insets: EdgeInsets = AutoloopSection.rowInsets,
        separator: Visibility = .hidden
    ) -> some View {
        listRowBackground(Color.piBackground)
            .listRowSeparator(separator, edges: .bottom)
            .listRowSeparatorTint(Color.piSeparator)
            .listRowInsets(insets)
    }
}
