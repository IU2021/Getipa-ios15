import BackgroundTasks
import Foundation

/// BGAppRefreshTask 后台定期检查更新。
/// 标识符必须与 Info.plist 的 BGTaskSchedulerPermittedIdentifiers 一致。
/// 实际执行时机由 iOS 决定，不保证准点。
enum BackgroundRefresh {
    static let taskIdentifier = "com.sngx.getipa.refresh"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            schedule()
            let work = Task { @MainActor in
                await LibraryStore.shared.checkForUpdates(notify: true)
                refreshTask.setTaskCompleted(success: true)
            }
            refreshTask.expirationHandler = {
                work.cancel()
                refreshTask.setTaskCompleted(success: false)
            }
        }
    }

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }
}
