import BackgroundTasks
import UIKit

/// Asks iOS to wake the app now and then to check for messages.
///
/// iOS decides when: usually somewhere between every 15 minutes and every few hours, depending on how
/// often the app is used and on the battery. Closing the app from the app switcher stops the wake-ups
/// until it is opened again.
enum BackgroundRefresh {
    // Both are listed in Info.plist. They aren't tied to the bundle ID, so they keep working when the
    // .ipa is signed with a different one.
    private static let refresh = "voipms.sms.refresh"
    private static let processing = "voipms.sms.sync"

    /// Must be called before the app finishes launching.
    static func register(model: AppModel) {
        for identifier in [refresh, processing] {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
                MainActor.assumeIsolated { handle(task, model: model) }
            }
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
        var isFinished = false
        func finish(_ success: Bool) {
            guard !isFinished else { return }
            isFinished = true
            task.setTaskCompleted(success: success)
        }
        task.expirationHandler = {
            // iOS wants the time back now, and stops waking apps that don't return it.
            Task { @MainActor in
                model.cancelSync()
                finish(false)
            }
        }
        Task { finish(await model.checkInBackground()) }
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
