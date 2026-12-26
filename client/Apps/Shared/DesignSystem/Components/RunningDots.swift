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

