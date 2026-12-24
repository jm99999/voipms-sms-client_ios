import Foundation
import UserNotifications
import VoipMsCore

/// Handles notifications while the app is running, and taps on them.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()

    var onOpen: ((ConversationID) -> Void)?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // The model has already decided that this one should be shown.
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let id = ConversationID(string: response.notification.request.content.threadIdentifier) else { return }
        onOpen?(id)
    }
}

enum Notifications {
    static func requestPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
    }

    static func isDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    static func post(_ message: Message, title: String, subtitle: String?) async {
        let content = UNMutableNotificationContent()
        content.title = title
        if let subtitle { content.subtitle = subtitle }
        content.body = message.summary
        content.threadIdentifier = message.conversationID.string
        content.sound = .default
        // Without permission this fails, and there's nothing more to do.
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "message-\(message.id)", content: content, trigger: nil)
        )
    }

    /// Takes a conversation's notifications off the lock screen once it has been opened.
    static func remove(_ id: ConversationID) async {
        let center = UNUserNotificationCenter.current()
        let identifiers = await center.deliveredNotifications()
            .filter { $0.request.content.threadIdentifier == id.string }
            .map(\.request.identifier)
        if !identifiers.isEmpty { center.removeDeliveredNotifications(withIdentifiers: identifiers) }
    }

    static func removeAll() { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }

    static func setBadge(_ count: Int) { UNUserNotificationCenter.current().setBadgeCount(count) }
}
