import SwiftUI

private struct PiReduceMotionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Effective Reduce Motion flag: system setting plus the DEBUG `PI_E2E_REDUCE_MOTION`
    /// override injected by `ReduceMotionBridge` in `PiApp.swift`.
    var piReduceMotion: Bool {
        get { self[PiReduceMotionKey.self] }
        set { self[PiReduceMotionKey.self] = newValue }
    }
}

/// Shared motion durations/curves (DESIGN.md default is 0.15s easeInOut).
enum DSMotion {
    static let standard = Animation.easeInOut(duration: 0.15)
}

/// Runs a state change with animation unless Reduce Motion is enabled.
func piWithAnimation(_ reduceMotion: Bool, _ animation: Animation = DSMotion.standard, _ body: () -> Void) {
    if reduceMotion {
        body()
    } else {
        withAnimation(animation, body)
    }
}
