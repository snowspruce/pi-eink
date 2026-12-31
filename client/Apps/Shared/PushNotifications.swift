#if os(iOS)
import Foundation
import UIKit
import UserNotifications
import PiKit

/// Minimal APNs authorization/registration state shown in Settings (no extra alerts).
enum PushStatus: Equatable {
    case unknown
    case notDetermined
    case denied
    case authorized
    case registered
    case failed
    case disabled
}

/// iOS APNs registration + notification categories/actions shared with `viewer/push.py`.
/// Authorization is only requested after pairing and never under the UI-test environment
/// (`PI_E2E_BASE_URL`) so the system prompt cannot block XCUITest.
enum PushNotifications {
    static let optOutKey = "pi.push.optOut"

    /// G3/G5a launch the app with `PI_E2E_BASE_URL`; never show system permission UI there.
    static var isUITest: Bool {
        let raw = ProcessInfo.processInfo.environment["PI_E2E_BASE_URL"] ?? ""
        return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static var isOptedOut: Bool {
        UserDefaults.standard.bool(forKey: optOutKey)
    }

    static func setOptedOut(_ value: Bool) {
        UserDefaults.standard.set(value, forKey: optOutKey)
    }

    /// Sets the foreground/response delegate during `didFinishLaunching`.
    static func installDelegate(_ delegate: UNUserNotificationCenterDelegate) {
        UNUserNotificationCenter.current().delegate = delegate
    }

    /// Registers the approval/ask/background categories (default tap opens the session).
    @MainActor
    static func registerCategories(settings: AppSettings) {
        let approve = UNNotificationAction(
            identifier: PushActionIdentifier.approve,
            title: settings.t("push.action.approve"),
            options: []
        )
        let deny = UNNotificationAction(
            identifier: PushActionIdentifier.deny,
            title: settings.t("push.action.deny"),
            options: [.destructive]
        )
        let approval = UNNotificationCategory(
            identifier: PushCategory.approval,
            actions: [approve, deny],
            intentIdentifiers: [],
            options: []
        )
        let ask = UNNotificationCategory(
            identifier: PushCategory.ask,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        let background = UNNotificationCategory(
            identifier: PushCategory.background,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        let autoloop = UNNotificationCategory(
            identifier: PushCategory.autoloop,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories(
            [approval, ask, background, autoloop])
    }

    static func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Reuses an existing authorization (no prompt) or asks once when `requestIfNeeded`,
    /// then registers with APNs when authorized.
    @MainActor
    static func syncAuthorization(settings: AppSettings, requestIfNeeded: Bool) async -> PushStatus {
        registerCategories(settings: settings)
        if isOptedOut { return .disabled }
        switch await authorizationStatus() {
        case .authorized, .provisional, .ephemeral:
            UIApplication.shared.registerForRemoteNotifications()
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            guard requestIfNeeded else { return .notDetermined }
            let granted = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            if granted {
                UIApplication.shared.registerForRemoteNotifications()
                return .authorized
            }
            return await authorizationStatus() == .denied ? .denied : .notDetermined
        @unknown default:
            return .unknown
        }
    }

    /// APNs device token → lowercase hex (the token itself is never logged).
    static func hexString(from data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// The system prompt will not show twice; send denied users to the system settings page.
    @MainActor
    static func openSystemSettings() async {
        guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
        await UIApplication.shared.open(url)
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let payload = PushPayload.parse(userInfo: response.notification.request.content.userInfo)
        let actionIdentifier = response.actionIdentifier
        // The system budget for this callback is short: acknowledge immediately, then
        // run the (possibly network-bound) approval action in its own task.
        completionHandler()
        guard let payload, actionIdentifier != UNNotificationDismissActionIdentifier else { return }
        Task { @MainActor in
            if actionIdentifier == PushActionIdentifier.approve
                || actionIdentifier == PushActionIdentifier.deny {
                await AppModel.current?.handlePushApproval(
                    payload: payload,
                    approve: actionIdentifier == PushActionIdentifier.approve
                )
            } else {
                AppModel.current?.handlePushOpen(payload: payload)
            }
        }
    }
}
#endif
