import SwiftUI
import PiKit

/// agent-autoloop decision section for the home workbench (iOS + macOS).
///
/// Render priority (docs/AUTOLOOP_SPEC.md §6.2):
///   unavailable / disabled / ok == nil → hidden (parent checks `isVisible`)
///   ok == false → banner only
///   readonly (`canWrite == false`) → status line only
///   full caps → "等你拍板" cards section (status + cards) + "最近决策" section
///               (recent rows with their outcome, rendered whether or not cards are
///               open); with no open cards the status line leads the recent section
///
/// Cards and recent rows attributed to a business line (Step 2 WP3: `lineId`/`lineName`
/// from the ledger's `autoloopRules`) link to that line; a rule the ledger declares for
/// several lines leaves its cards unattributed and shows one warning banner instead.
///
/// On iOS each part is a regular list row with the same chrome as the neighbouring
/// Home sections (header + monospaced count, monospaced status meta, cards,
/// `DSListRow` recent decisions with separators).
struct AutoloopSection: View {
    @ObservedObject var vm: WorkbenchViewModel
    let canWrite: Bool
    /// `(lineId, lineName)` of the card / recent row the user tapped.
    var onOpenPortfolioLine: (String, String) -> Void = { _, _ in }

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.appScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Cards answered in this instance stay hidden until the snapshot catches up
    /// (ids are never reopened by the hub, so the set needs no cleanup).
    @State private var decidedLocal: Set<Int> = []
    @State private var pendingCardId: Int?
    @State private var textDrafts: [Int: String] = [:]
    @State private var actionError: String?
    /// Recent decisions show five rows until "more" expands the whole snapshot.
    @State private var showAllRecent = false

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
                // The status meta row leads whichever section comes first, so it is
                // also the scroll target of `piapp://autoloop` in every state.
                let cards = canWrite ? visibleCards(overview) : []
                if !cards.isEmpty {
                    Section {
                        leadingRows(overview)
                        ForEach(cards) { card in
                            cardView(card)
                                .autoloopRow()
                        }
                    } header: {
                        sectionHeader("autoloop.section.title", count: cards.count)
                    }
                    if !overview.recent.isEmpty {
                        Section {
                            recentRows(overview)
                        } header: {
                            sectionHeader("autoloop.recent.title", count: overview.recent.count)
                        }
                    }
                } else if canWrite, !overview.recent.isEmpty {
                    Section {
                        leadingRows(overview)
                        recentRows(overview)
                    } header: {
                        sectionHeader("autoloop.recent.title", count: overview.recent.count)
                    }
                } else {
                    Section {
                        leadingRows(overview)
                    }
                }
                #else
                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                    let cards = visibleCards(overview)
                    if canWrite, !cards.isEmpty {
                        sectionHeader("autoloop.section.title", count: cards.count)
                    } else if canWrite, !overview.recent.isEmpty {
                        sectionHeader("autoloop.recent.title", count: overview.recent.count)
                    }
                    leadingRows(overview)
                    if canWrite {
                        ForEach(cards) { card in
                            cardView(card)
                        }
                        recentRows(overview)
                    }
                }
                #endif
            }
        }
    }

    private func sectionHeader(_ key: String, count: Int) -> some View {
        WorkbenchSectionHeader(
            title: settings.t(key),
            count: count,
            countAccessibilityLabel: String(format: settings.t("home.workbench.count"), count)
        )
    }

    /// Status meta (always), the last action error, then a rule-contested warning;
    /// shared by every state.
    @ViewBuilder
    private func leadingRows(_ overview: AutoloopOverview) -> some View {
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
        if !overview.mappingErrors.isEmpty {
            DSBanner(
                icon: .warning,
                text: mappingConflictText(overview.mappingErrors),
                color: .piWarning,
                identifier: "autoloop.mappingConflict"
            )
            .autoloopRow(insets: AutoloopSection.bannerInsets)
        }
    }

    /// One line per contested rule; line ids resolve to ledger names when loaded.
    private func mappingConflictText(_ errors: [AutoloopMappingError]) -> String {
        let names = Dictionary(vm.portfolio.map { ($0.id, $0.name) },
                               uniquingKeysWith: { first, _ in first })
        return errors.map { error in
            String(format: settings.t("autoloop.mapping.conflict"), error.rule,
                   error.lines.map { names[$0] ?? $0 }.joined(separator: ", "))
        }
        .joined(separator: "\n")
    }

    /// Recent decisions and their outcome, five rows at a time; "more" expands to
    /// the whole snapshot (the hub keeps ten).
    @ViewBuilder
    private func recentRows(_ overview: AutoloopOverview) -> some View {
        let expands = overview.recent.count > Self.recentLimit
        let items = showAllRecent ? overview.recent : Array(overview.recent.prefix(Self.recentLimit))
        ForEach(Array(items.enumerated()), id: \.element.id) { item in
            recentRow(item.element)
                .autoloopRow(separator: expands || item.offset < items.count - 1 ? .visible : .hidden)
        }
        if expands {
            moreRecentRow(hiddenCount: overview.recent.count - items.count)
                .autoloopRow()
        }
    }

    /// Same shape as the `需要你` overflow row: 12pt medium accent label + chevron.
    private func moreRecentRow(hiddenCount: Int) -> some View {
        Button {
            piWithAnimation(reduceMotion) {
                showAllRecent.toggle()
            }
        } label: {
            HStack(spacing: DSSpacing.sm) {
                Text(showAllRecent
                     ? settings.t("autoloop.recent.less")
                     : String(format: settings.t("autoloop.recent.more"), hiddenCount))
                    .font(piFont(12, weight: .medium, scale: scale))
                    .foregroundStyle(Color.piAccent)
                Spacer(minLength: 0)
                DSIconView(icon: showAllRecent ? .chevronUp : .chevronDown, size: .tiny)
                    .foregroundStyle(Color.piAccent)
            }
            .frame(minHeight: DSHitTarget.minimum)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("autoloop.recent.more")
    }

    private func visibleCards(_ overview: AutoloopOverview) -> [AutoloopCard] {
        overview.cards.filter { !decidedLocal.contains($0.id) }
    }

    // MARK: - Card

    private func cardView(_ card: AutoloopCard) -> some View {
        DSCard(padding: DSSpacing.gutter, cornerRadius: DSRadius.card) {
            VStack(alignment: .leading, spacing: DSSpacing.md) {
                HStack(alignment: .top, spacing: DSSpacing.sm) {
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
                    Spacer(minLength: 0)
                    if !card.lineId.isEmpty {
                        lineLink(card.lineId, name: card.lineName,
                                 identifier: "autoloop.card.\(card.id).line")
                    }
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

    /// Business-line link at the card's top trailing edge: a `StatusBadge` capsule plus
    /// the overflow row's chevron, 44pt target like every tappable control.
    private func lineLink(_ lineId: String, name: String, identifier: String) -> some View {
        Button {
            onOpenPortfolioLine(lineId, name)
        } label: {
            HStack(spacing: DSSpacing.xs) {
                StatusBadge(text: name, color: .piAccent)
                DSIconView(icon: .chevronRight, size: .tiny)
                    .foregroundStyle(Color.piAccent)
            }
            .lineLimit(1)
            .frame(minHeight: DSHitTarget.minimum, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(settings.t("autoloop.line.hint"))
        .accessibilityIdentifier(identifier)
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

    /// Title, then the rule / line name as context, then the outcome the hub
    /// reported. Children stay visible so the outcome (`…result`) is its own
    /// element for tests and VoiceOver. An attributed row opens its business line: it
    /// becomes one plain-style button that carries the row identifier itself (a button
    /// without one borrows a child's, which would shadow the outcome line).
    private func recentRow(_ item: AutoloopRecentCard) -> some View {
        let title = item.title.isEmpty ? settings.t("autoloop.section.title") : item.title
        let time = item.decidedAtOrClosedAt.map {
            AppFormatting.sessionTime($0, language: settings.effectiveLanguage)
        }
        let meta = [item.rule, item.lineName].filter { !$0.isEmpty }.joined(separator: " · ")
        let row = DSListRow(
            title: title,
            subtitle: meta.isEmpty ? nil : meta,
            detail: item.result.isEmpty ? nil : item.result,
            detailIdentifier: "autoloop.recent.\(item.id).result",
            showsChevron: !item.lineId.isEmpty
        ) {
            // Rows carry up to three lines; the time stays on the title line.
            if let time {
                Text(time)
                    .font(piFont(11, design: .monospaced, scale: scale))
                    .monospacedDigit()
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, DSSpacing.xxs)
            }
        }
        return Group {
            if item.lineId.isEmpty {
                row
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("autoloop.recent.\(item.id)")
            } else {
                Button {
                    onOpenPortfolioLine(item.lineId, item.lineName)
                } label: {
                    row
                }
                .buttonStyle(.plain)
                .accessibilityHint(settings.t("autoloop.line.hint"))
                .accessibilityIdentifier("autoloop.recent.\(item.id)")
            }
        }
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
