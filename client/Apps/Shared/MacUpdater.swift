#if os(macOS)
import Sparkle

/// Owns the single app-wide Sparkle updater controller. Scheduled checks are driven by
/// Info.plist (`SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks`,
/// `SUScheduledCheckInterval`, `SUAllowsAutomaticUpdates`), so Sparkle's default
/// behavior applies with no custom update UI or first-launch prompt.
final class MacUpdater {
    static let shared = MacUpdater()

    private let controller: SPUStandardUpdaterController

    private init() {
        // The G7 probe launches an isolated, unsigned copy against a temp HOME; starting
        // the updater there would hit the production feed and pollute the probe.
        var startUpdater = true
        #if DEBUG
        if ProcessInfo.processInfo.environment["PI_E2E_MAC_PROBE"]?.isEmpty == false {
            startUpdater = false
        }
        #endif
        controller = SPUStandardUpdaterController(
            startingUpdater: startUpdater,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}
#endif
