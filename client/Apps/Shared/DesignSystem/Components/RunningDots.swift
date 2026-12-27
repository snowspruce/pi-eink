import SwiftUI

/// 4x3 LED dot matrix inside the running agent badge. Mirrors the Web mobile `.spin`
/// (4 columns x 3 rows, 5px/4.5px pitch, 1.6s scan loop + 3.2s breathing glow);
/// Reduce Motion freezes it on a static frame.
struct DSRunningDots: View {
    let identifier: String
    let scale: CGFloat
    var accessibilityLabel: String
    @Environment(\.piReduceMotion) private var reduceMotion

    private static let columns = 4
    private static let rows = 3
    private static let columnPitch: CGFloat = 5
    private static let rowPitch: CGFloat = 4.5
    private static let dotSize: CGFloat = 2.6
    private static let scanPeriod: TimeInterval = 1.6
    private static let glowPeriod: TimeInterval = 3.2

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: reduceMotion)) { context in
            let scan = reduceMotion ? 0 : Self.scanPhase(context.date)
            let glow = reduceMotion ? 1 : Self.glowLevel(context.date)
            Canvas { canvas, _ in
                let width = Double(Self.columns)
                let center = scan * width
                for row in 0..<Self.rows {
                    for column in 0..<Self.columns {
                        let raw = abs(Double(column) - center)
                        let distance = min(raw, width - raw)
                        let intensity = max(0.16, 1.0 - distance * 0.45)
                        let x = CGFloat(column) * Self.columnPitch * scale
                            + (Self.columnPitch - Self.dotSize) * scale / 2
                        let y = CGFloat(row) * Self.rowPitch * scale
                            + (Self.rowPitch - Self.dotSize) * scale / 2
                        let rect = CGRect(
                            x: x,
                            y: y,
                            width: Self.dotSize * scale,
                            height: Self.dotSize * scale
                        )
                        canvas.fill(Path(ellipseIn: rect), with: .color(Color.piAccent.opacity(intensity)))
                    }
                }
            }
            .frame(
                width: CGFloat(Self.columns) * Self.columnPitch * scale,
                height: CGFloat(Self.rows) * Self.rowPitch * scale
            )
            .opacity(glow)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityHidden(accessibilityLabel.isEmpty)
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityIdentifier(identifier)
    }

    private static func scanPhase(_ date: Date) -> Double {
        let elapsed = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: scanPeriod)
        return max(0, elapsed / scanPeriod)
    }

    private static func glowLevel(_ date: Date) -> Double {
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: glowPeriod) / glowPeriod
        return 0.88 + 0.12 * (0.5 - 0.5 * cos(2 * .pi * phase))
    }
}

/// 3×3 square LED dot matrix used as the compact "running" mark inside list badges
/// (session list `执行中` capsule). A bright column sweeps left→right every 1.2 s,
/// matching the workflow mark cadence; Reduce Motion freezes it on a static frame.
/// Decorative on its own: the owning badge carries the text/label.
struct DSSquareDotMatrix: View {
    var color: Color = .piAccent
    let scale: CGFloat
    @Environment(\.piReduceMotion) private var reduceMotion

    private static let columns = 3
    private static let rows = 3
    private static let pitch: CGFloat = 3.2
    private static let cell: CGFloat = 2.2
    static let scanPeriod: TimeInterval = 1.2

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15.0, paused: reduceMotion)) { context in
            let phase = reduceMotion ? 0 : Self.scanPhase(context.date)
            Canvas { canvas, _ in
                let width = Double(Self.columns)
                let center = phase * width
                for row in 0..<Self.rows {
                    for column in 0..<Self.columns {
                        let raw = abs(Double(column) - center)
                        let distance = min(raw, width - raw)
                        let intensity = max(0.18, 1.0 - distance * 0.42)
                        let rect = CGRect(
                            x: CGFloat(column) * Self.pitch * scale,
                            y: CGFloat(row) * Self.pitch * scale,
                            width: Self.cell * scale,
                            height: Self.cell * scale
                        )
                        canvas.fill(Path(rect), with: .color(color.opacity(intensity)))
                    }
                }
            }
            .frame(
                width: CGFloat(Self.columns) * Self.pitch * scale,
                height: CGFloat(Self.rows) * Self.pitch * scale
            )
        }
        .accessibilityHidden(true)
    }

    private static func scanPhase(_ date: Date) -> Double {
        let elapsed = date.timeIntervalSinceReferenceDate
            .truncatingRemainder(dividingBy: scanPeriod)
        return max(0, elapsed / scanPeriod)
    }
}

/// Small status dot that breathes (opacity 0.3 ↔ 1.0, 1.2 s) as the fallback running
/// indicator when the badge cannot fit the square dot matrix (large text sizes).
/// Steady under Reduce Motion.
struct DSBreathingDot: View {
    var color: Color = .piAccent
    var diameter: CGFloat = 6
    @Environment(\.piReduceMotion) private var reduceMotion

    private static let period: TimeInterval = 1.2

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15.0, paused: reduceMotion)) { context in
            let level = reduceMotion ? 1 : Self.breathLevel(context.date)
            Circle()
                .fill(color)
                .frame(width: diameter, height: diameter)
                .opacity(level)
        }
        .accessibilityHidden(true)
    }

    private static func breathLevel(_ date: Date) -> Double {
        let phase = date.timeIntervalSinceReferenceDate
            .truncatingRemainder(dividingBy: period) / period
        return 0.3 + 0.7 * (0.5 - 0.5 * cos(2 * .pi * phase))
    }
}
