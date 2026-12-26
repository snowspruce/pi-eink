import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Haptic feedback with a deterministic DEBUG probe sink so XCUITests can prove the
/// intent fired on simulator (where the taptic engine is a no-op).
enum PlatformHaptics {
    enum Impact {
        case selection
        case light
        case medium
        case heavy
        case success
        case warning
        case error
    }

    @MainActor
    static func play(_ impact: Impact, tag: String) {
        #if DEBUG
        HapticProbe.shared.record(tag)
        #endif
        #if os(iOS)
        switch impact {
        case .selection:
            UISelectionFeedbackGenerator().selectionChanged()
        case .light:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .medium:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .heavy:
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        case .success:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
        #else
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        #endif
    }
}

#if DEBUG
/// Test-only probe (`PI_E2E_A11Y_PROBE=1` / `PI_E2E_HAPTIC_PROBE=1`) recording the
/// last haptic tag so XCUITests can assert feedback intent.
@MainActor
final class HapticProbe: ObservableObject {
    static let enabled: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["PI_E2E_A11Y_PROBE"] == "1" || env["PI_E2E_HAPTIC_PROBE"] == "1"
    }()

    static let shared = HapticProbe()

    @Published var lastTag: String = "none"
    @Published var count: Int = 0

    func record(_ tag: String) {
        lastTag = tag
        count += 1
    }
}
#endif
