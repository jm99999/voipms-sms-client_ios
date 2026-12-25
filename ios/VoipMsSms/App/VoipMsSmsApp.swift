import SwiftUI
import UserNotifications

@main
struct VoipMsSmsApp: App {
    @State private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Log.keepOnDisk(at: .cachesDirectory.appendingPathComponent("recent.log"))
        let model = AppModel(services: Demo.isOn ? Demo.services() : .live())
        _model = State(initialValue: model)
        NotificationDelegate.shared.onOpen = { model.open($0) }
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
        BackgroundRefresh.register(model: model)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                // Becoming active also starts the model. It isn't started when the view appears, because
                // iOS can create the view while the app is in the background.
                .onChange(of: scenePhase, initial: true) { _, phase in
                    Task { await model.scenePhaseChanged(to: phase) }
                    if phase == .background { BackgroundRefresh.schedule(enabled: model.backgroundRefreshEnabled) }
                }
        }
    }
}
