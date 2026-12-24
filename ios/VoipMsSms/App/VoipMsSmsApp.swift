import SwiftUI
import UserNotifications

@main
struct VoipMsSmsApp: App {
    @State private var model: AppModel
    @State private var isReady = !Demo.isOn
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
                .task {
                    guard !isReady else { return }
                    await Demo.fill(model.services)
                    isReady = true
                    await model.scenePhaseChanged(to: scenePhase)
                    DemoScreen.show(in: model)
                }
                // Becoming active also starts the model. It isn't started when the view appears, because
                // iOS can create the view while the app is in the background.
                .onChange(of: scenePhase, initial: true) { _, phase in
                    guard isReady else { return }
                    Task { await model.scenePhaseChanged(to: phase) }
                    if phase == .background { BackgroundRefresh.schedule(enabled: model.backgroundRefreshEnabled) }
                }
        }
    }
}

/// Opens a certain screen of the demo, for screenshots: `-demoScreen conversation`.
enum DemoScreen {
    static var name: String { UserDefaults.standard.string(forKey: "demoScreen") ?? "" }

    static func show(in model: AppModel) {
        guard Demo.isOn, name == "conversation" else { return }
        model.selection = model.conversations.first { $0.id.contact == "6145550122" }?.id
    }
}
