#if os(iOS)
import Foundation
import UIKit
import BackgroundTasks

/// UIKit app delegate wiring for `BGAppRefreshTask`. Registration happens before
/// launch completes so a cold background launch can be delivered to the scheduler.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        AppBackground.register()
        return true
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        Task { @MainActor in
            AppModel.current?.scheduleBackgroundRefresh()
        }
    }
}

enum AppBackground {
    static let refreshIdentifier = "com.wangke.pi.app.refresh"
    private static let scheduleLock = NSLock()

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshIdentifier, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refreshTask)
        }
    }

    static func scheduleNext(after delay: TimeInterval = 15 * 60) {
        scheduleLock.lock()
        defer { scheduleLock.unlock() }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: refreshIdentifier)
        let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: delay)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            #if DEBUG
            print("BGAppRefresh submit failed: \(error)")
            #endif
        }
    }

    private static func handle(_ task: BGAppRefreshTask) {
        let guardBox = RefreshTaskGuard(task: task)
        var job: Task<Void, Never>?
        task.expirationHandler = {
            job?.cancel()
            AppBackground.scheduleNext()
            guardBox.finish(success: false)
        }
        // Schedule the next refresh BEFORE starting work so an expiration/suspension
        // cannot break the chain.
        AppBackground.scheduleNext()
        job = Task { @MainActor in
            var model = AppModel.current
            var attempts = 0
            // AppModel is created by the SwiftUI App; on a cold background launch it
            // may not exist yet at the moment the scheduler delivers the task.
            while model == nil && attempts < 30 {
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
                model = AppModel.current
                attempts += 1
            }
            guard let model, !Task.isCancelled else {
                guardBox.finish(success: false)
                return
            }
            model.performBackgroundRefresh { success in
                if !success {
                    AppBackground.scheduleNext(after: 30 * 60)
                }
                guardBox.finish(success: success)
            }
        }
    }
}

/// Ensures `BGTask.setTaskCompleted` is called exactly once even when both the
/// expiration handler and the refresh completion fire.
private final class RefreshTaskGuard: @unchecked Sendable {
    private let lock = NSLock()
    private let task: BGAppRefreshTask
    private var finished = false

    init(task: BGAppRefreshTask) {
        self.task = task
    }

    func finish(success: Bool) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        task.setTaskCompleted(success: success)
    }
}
#endif
