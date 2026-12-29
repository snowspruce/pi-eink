import SwiftUI

/// Thin linear progress segment (workflow head): `piSurface` track + accent fill.
/// Decorative: the head text carries done/total for accessibility.
struct DSProgressBar: View {
    let value: Int
    let total: Int
    var tint: Color = .piAccent
    @Environment(\.appScale) private var scale

    var body: some View {
        let fraction: CGFloat = total > 0 ? min(1, max(0, CGFloat(value) / CGFloat(total))) : 0
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.piElevated)
                Capsule()
                    .fill(tint)
                    .frame(width: max(0, geo.size.width * fraction))
            }
        }
        .frame(height: max(3, 3 * min(scale, 1.4)))
        .accessibilityElement(children: .ignore)
    }
}

/// Workflow phase flow: left→right steps joined by chevrons so the order of travel is
/// explicit. States mirror the Web marks: completed = secondary check, running =
/// accent pill with accent dot, failed = danger x, pending = separator hollow dot.
struct DSPhaseFlowStrip: View {
    struct Step: Identifiable {
        let id: Int
        let name: String
        let state: String

        init(id: Int, name: String, state: String) {
            self.id = id
            self.name = name
            self.state = state
        }
    }

    let steps: [Step]
    @Environment(\.appScale) private var scale

    var body: some View {
        // Multi-round workflows can carry 6+ phases; wrapping keeps every phase name
        // readable without squeezing/truncating or introducing a nested scroll view.
        DSPhaseFlowLayout(spacing: DSSpacing.xs) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { pair in
                HStack(spacing: DSSpacing.xs) {
                    stepView(pair.element)
                    if pair.offset < steps.count - 1 {
                        DSIconView(icon: .chevronRight, size: .tiny, weight: .semibold, label: "")
                            .foregroundStyle(Color.piSeparator)
                            .accessibilityHidden(true)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func stepView(_ step: Step) -> some View {
        let kind = DSPhaseFlowKind(state: step.state)
        return HStack(spacing: DSSpacing.xs) {
            kind.glyph()
            Text(step.name)
                .font(piFont(10.5, weight: kind.isRunning ? .semibold : .regular,
                             design: .monospaced, scale: scale))
                .foregroundStyle(kind.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, kind.isRunning ? DSSpacing.sm : DSSpacing.xxs)
        .padding(.vertical, DSSpacing.xxs)
        .background(kind.isRunning ? Color.piAccent.opacity(0.14)
                    : kind.isPaused ? Color.piWarning.opacity(0.14) : Color.clear)
        .clipShape(Capsule())
    }
}

/// Left-to-right flow of phase units that wraps to the next line when the card is too
/// narrow (multi-round workflows have more phases than fit on one phone line).
private struct DSPhaseFlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxRowWidth = max(maxRowWidth, x - spacing)
        }
        let width = proposal.width ?? maxRowWidth
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.minX + maxWidth {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// State vocabulary of the workflow flow visuals (kept string-based so DesignSystem does
/// not depend on feature enums).
private struct DSPhaseFlowKind {
    let state: String

    init(state: String) {
        self.state = state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var isRunning: Bool { state == "running" }
    var isPaused: Bool { state == "paused" || state == "pausing" || state == "awaiting_input" }
    var isFailed: Bool { state == "failed" || state == "budget_exhausted" }
    var isCompleted: Bool { state == "completed" }

    var color: Color {
        if isRunning { return .piAccent }
        if isPaused { return .piWarning }
        if isFailed { return .piDanger }
        return .piTextSecondary
    }

    @ViewBuilder
    func glyph() -> some View {
        if isCompleted {
            DSIconView(icon: .checkmark, size: .tiny, weight: .semibold, label: "")
                .foregroundStyle(Color.piTextSecondary)
        } else if isFailed {
            DSIconView(icon: .close, size: .tiny, weight: .semibold, label: "")
                .foregroundStyle(Color.piDanger)
        } else if isPaused {
            DSIconView(icon: .pauseFill, size: .tiny, weight: .semibold, label: "")
                .foregroundStyle(Color.piWarning)
        } else if isRunning {
            Circle()
                .fill(Color.piAccent)
                .frame(width: 6, height: 6)
        } else {
            Circle()
                .fill(Color.piSeparator)
                .frame(width: 6, height: 6)
        }
    }
}

/// Vertical flow rail column + node mark for one workflow row. The rail carries the
/// direction: settled/pending rows draw a solid `piSeparator` line, a running row draws
/// a `piAccent` dashed line flowing downward (driven by `flowPhase` 0…1, static at 0 or
/// under Reduce Motion). The node mark is supplied by the caller so DesignSystem keeps
/// no dependency on feature mark types.
struct DSFlowRail<Mark: View>: View {
    let state: String
    let showsAbove: Bool
    let showsBelow: Bool
    let flowPhase: Double
    @ViewBuilder let mark: () -> Mark

    @Environment(\.appScale) private var scale

    private static var columnWidth: CGFloat { 14 }
    private var normalizedState: String {
        state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    private var lineColor: Color {
        switch normalizedState {
        case "running": return .piAccent
        case "completed", "failed", "budget_exhausted": return .piTableSeparator
        default: return .piSeparator
        }
    }
    private var isFlowing: Bool { normalizedState == "running" }

    var body: some View {
        ZStack {
            Canvas { context, size in
                let width: CGFloat = 1.5
                let x = size.width / 2 - width / 2
                let midY = size.height / 2
                let top: CGFloat = showsAbove ? 0 : midY
                let bottom: CGFloat = showsBelow ? size.height : midY
                guard bottom > top else { return }
                if isFlowing {
                    // Dashes flow downward: one 3pt dash + 3pt gap period per cycle.
                    let dash: CGFloat = 3
                    let period: CGFloat = 6
                    let offset = CGFloat(min(max(flowPhase, 0), 1)) * period
                    var y = top - period + offset
                    while y < bottom {
                        let start = max(y, top)
                        let end = min(y + dash, bottom)
                        if end - start > 0.2 {
                            context.fill(
                                Path(CGRect(x: x, y: start, width: width, height: end - start)),
                                with: .color(lineColor)
                            )
                        }
                        y += period
                    }
                } else {
                    context.fill(
                        Path(CGRect(x: x, y: top, width: width, height: bottom - top)),
                        with: .color(lineColor)
                    )
                }
            }
            .frame(maxHeight: .infinity)
            .accessibilityHidden(true)
            mark()
        }
        .frame(width: Self.columnWidth * min(max(scale, 0.9), 1.3))
    }
}

/// Branch rail for parallel sibling rows: a 14pt stem with a horizontal stub per row
/// (no node mark on the rail; child marks stay inside the row). First/last rows close
/// the bracket (`┌` / `└`); middle rows branch (`├`). Static (no scan) and quiet.
struct DSBranchRail: View {
    let showsAbove: Bool
    let showsBelow: Bool
    let active: Bool
    @Environment(\.appScale) private var scale

    private static var columnWidth: CGFloat { 14 }
    private var lineColor: Color { active ? .piAccent : .piTableSeparator }

    var body: some View {
        let width: CGFloat = 1.5
        Canvas { context, size in
            let x = size.width / 2 - width / 2
            // Align the branch tick with the row's title line (not the full row center),
            // so the bracket joins agent names rather than metadata lines.
            let tickY = min(size.height / 2, 10 * min(max(scale, 0.9), 1.3))
            let top = showsAbove ? 0 : tickY
            let bottom = showsBelow ? size.height : tickY
            if bottom > top {
                context.fill(
                    Path(CGRect(x: x, y: top, width: width, height: bottom - top)),
                    with: .color(lineColor)
                )
            }
            context.fill(
                Path(CGRect(x: size.width / 2, y: tickY - width / 2,
                            width: size.width / 2, height: width)),
                with: .color(lineColor)
            )
        }
        .frame(maxHeight: .infinity)
        .frame(width: Self.columnWidth * min(max(scale, 0.9), 1.3))
        .accessibilityHidden(true)
    }
}

/// One workflow row: flow rail column (line + optional mark) on the left, row content on
/// the right. Stack rows with `spacing: 0` so the rail stays continuous between them.
struct DSFlowRow<Mark: View, Content: View>: View {
    let state: String
    let showsAbove: Bool
    let showsBelow: Bool
    let flowPhase: Double
    @ViewBuilder let mark: () -> Mark
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .center, spacing: DSSpacing.xs) {
            DSFlowRail(state: state, showsAbove: showsAbove, showsBelow: showsBelow,
                       flowPhase: flowPhase, mark: mark)
            content()
        }
    }
}

/// Rounded `piSurface` group holding a phase's expanded agents (single container so the
/// rail continues beside it and the rows read as one block).
struct DSFlowPanel<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(.vertical, DSSpacing.xs)
        .padding(.horizontal, DSSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.piElevated)
        .clipShape(RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
    }
}

/// Short horizontal branch tick linking a panel row to the rail column on its left.
struct DSFlowTick: View {
    var body: some View {
        Rectangle()
            .fill(Color.piTableSeparator)
            .frame(width: 6, height: 1)
            .accessibilityHidden(true)
    }
}
