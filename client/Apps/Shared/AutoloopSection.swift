import SwiftUI
import PiKit

/// agent-autoloop decision cards section for the home workbench (iOS + macOS).
///
/// Render priority (docs/AUTOLOOP_SPEC.md §6.2):
///   unavailable / disabled / ok == nil → hidden (parent checks `isVisible`)
///   ok == false → banner only
///   readonly (`canWrite == false`) → status line only
///   full caps → decision cards (+ status); with no open cards → status + recent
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

    static func isVisible(_ overview: AutoloopOverview?) -> Bool {
        guard let overview, overview.enabled else { return false }
        return overview.ok != nil
    }

    var body: some View {
        if let overview = vm.autoloop, overview.enabled, let ok = overview.ok {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                if ok {
                    content(overview)
                } else {
                    DSBanner(
                        icon: .warning,
                        text: settings.t(bannerKey(overview.error)),
                        color: .piWarning
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            // A lone banner collapses into this container, so the container has to carry
            // the banner's identifier itself (ok == false is banner-only by design).
            .accessibilityIdentifier(ok ? "autoloop.section" : "autoloop.banner")
        }
    }

    @ViewBuilder
    private func content(_ overview: AutoloopOverview) -> some View {
        if let actionError {
            DSBanner(
                icon: .warning,
                text: actionError,
                color: .piWarning,
                identifier: "autoloop.actionError"
            )
        }
        let visible = overview.cards.filter { !decidedLocal.contains($0.id) }
        if canWrite && !visible.isEmpty {
            DSSectionHeader(title: settings.t("autoloop.section.title"))
            ForEach(visible) { card in
                cardView(card)
            }
        }
        if let status = overview.status {
            statusLine(status)
        }
        if canWrite && visible.isEmpty && !overview.recent.isEmpty {
            DSSectionHeader(title: settings.t("autoloop.recent.title"))
            VStack(spacing: DSSpacing.xxs) {
                ForEach(Array(overview.recent.prefix(5))) { item in
                    recentRow(item)
                }
            }
        }
    }

    // MARK: - Card

    private func cardView(_ card: AutoloopCard) -> some View {
        DSCard {
            VStack(alignment: .leading, spacing: DSSpacing.md) {
                VStack(alignment: .leading, spacing: DSSpacing.xs) {
                    Text(card.title.isEmpty ? settings.t("autoloop.section.title") : card.title)
                        .font(piFont(15, weight: .semibold, scale: scale))
                        .foregroundStyle(Color.piTextPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !card.rule.isEmpty {
                        Text(card.rule)
                            .font(piFont(11, scale: scale))
                            .foregroundStyle(Color.piTextSecondary)
                    }
                }
                if !card.text.isEmpty {
                    MarkdownTextView(text: card.text, scale: scale)
                        .lineLimit(6)
                }
                if !card.options.isEmpty {
                    VStack(spacing: DSSpacing.xs) {
                        ForEach(Array(card.options.enumerated()), id: \.offset) { index, option in
                            if card.recommend == index {
                                Button {
                                    answer(card, choice: index)
                                } label: {
                                    optionLabel(option)
                                }
                                .buttonStyle(DSFilledButtonStyle(
                                    tint: .piAccent,
                                    onTint: .piOnAccent,
                                    scale: scale,
                                    size: .compact,
                                    fillsWidth: true
                                ))
                                .disabled(pendingCardId != nil)
                                .accessibilityIdentifier("autoloop.option.\(card.id).\(index)")
                            } else {
                                Button {
                                    answer(card, choice: index)
                                } label: {
                                    optionLabel(option)
                                }
                                .buttonStyle(DSSecondaryButtonStyle(
                                    scale: scale,
                                    size: .compact,
                                    fillsWidth: true
                                ))
                                .disabled(pendingCardId != nil)
                                .accessibilityIdentifier("autoloop.option.\(card.id).\(index)")
                            }
                        }
                    }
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

    private func optionLabel(_ option: String) -> some View {
        Text(option)
            .frame(maxWidth: .infinity, alignment: .leading)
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
        return HStack(spacing: DSSpacing.sm) {
            Text(parts.joined(separator: " · "))
                .font(piFont(12, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .accessibilityIdentifier("autoloop.status")
    }

    private func recentRow(_ item: AutoloopRecentCard) -> some View {
        HStack(spacing: DSSpacing.sm) {
            Text(item.title.isEmpty ? settings.t("autoloop.section.title") : item.title)
                .font(piFont(12, scale: scale))
                .foregroundStyle(Color.piTextSecondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let raw = item.decidedAtOrClosedAt {
                Text(AppFormatting.sessionTime(raw, language: settings.effectiveLanguage))
                    .font(piFont(11, scale: scale))
                    .foregroundStyle(Color.piTextSecondary)
                    .lineLimit(1)
            }
        }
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
