import BackgroundTasks
import UIKit

/// Asks iOS to wake the app now and then to check for messages. Adapted from SwiftGMessages (MIT License,
/// see THIRD-PARTY.md).
///
/// iOS decides when: usually somewhere between every 15 minutes and every few hours, depending on how
/// often the app is used and on the battery. Closing the app from the app switcher stops the wake-ups
/// until it is opened again.
enum BackgroundRefresh {
    // Both are listed in Info.plist. They aren't tied to the bundle ID, so they keep working when the
    // .ipa is signed with a different one.
    private static let refresh = "voipms.sms.refresh"
    private static let processing = "voipms.sms.sync"

    /// iOS gives a check about 30 seconds. Stopping by ourselves leaves time to save.
    private static let timeLimit = Duration.seconds(24)

    /// Must be called before the app finishes launching.
    static func register(model: AppModel) {
        for identifier in [refresh, processing] {
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
                MainActor.assumeIsolated { handle(task, model: model) }
            }
            if !registered { Log.error("Couldn't register the background task \(identifier)") }
        }
    }

    static func schedule(enabled: Bool) {
        guard enabled else { return BGTaskScheduler.shared.cancelAllTaskRequests() }
        let short = BGAppRefreshTaskRequest(identifier: refresh)
        short.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        let long = BGProcessingTaskRequest(identifier: processing)
        long.requiresNetworkConnectivity = true
        long.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        for request in [short, long] {
            do {
                try BGTaskScheduler.shared.submit(request)
            } catch {
                Log.error("Couldn't schedule a background check: \(error.localizedDescription)")
            }
        }
    }

    private static func handle(_ task: BGTask, model: AppModel) {
        // Ask for the next one first, in case this one doesn't get to finish.
        schedule(enabled: model.backgroundRefreshEnabled)
        let check = Task { await model.checkInBackground(task is BGAppRefreshTask ? .refresh : .processing) }
        let limit = Task {
            try await Task.sleep(for: timeLimit)
            model.cancelSync()
        }
        let completion = TaskCompletion(task)
        // Not on the main actor: iOS may call this from another thread.
        task.expirationHandler = { @Sendable in
            // iOS wants the time back now, and stops waking apps that don't return it.
            Task { @MainActor in model.cancelSync() }
            completion.finish(success: false)
        }
        Task {
            let success = await check.value
            limit.cancel()
            completion.finish(success: success)
        }
    }
}

/// Reports a task as completed exactly once, from whichever place gets there first.
private nonisolated final class TaskCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var task: BGTask?

    init(_ task: BGTask) { self.task = task }

    func finish(success: Bool) {
        lock.lock()
        let task = self.task
        self.task = nil
        lock.unlock()
        task?.setTaskCompleted(success: success)
    }
}

/// Extra running time after the app leaves the screen, which iOS grants for about 30 seconds.
final class BackgroundTime {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    func begin(onExpiration: @escaping () -> Void) {
        guard identifier == .invalid else { return }
        identifier = UIApplication.shared.beginBackgroundTask(withName: "Finish sending and syncing") { [weak self] in
            // Called on the main thread. The app is terminated if the time isn't given back here.
            MainActor.assumeIsolated {
                onExpiration()
                self?.end()
            }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
