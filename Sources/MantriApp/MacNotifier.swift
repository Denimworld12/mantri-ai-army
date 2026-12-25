import CourtContract
import Foundation
import MantriAppUI
import UserNotifications

/// DOOT's way out of the window on a Mac: system notifications. A click on
/// one opens the order it is about.
final class MacNotifier: NSObject, NotificationPosting, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private static let orderKey = "orderID"

    /// Opens an order in the window. Set once, before `prepare`.
    var openOrder: @MainActor (String) -> Void = { _ in }

    /// Whether the window chimes; read when a notification arrives with the window in front.
    var windowChimes: @MainActor () -> Bool = { false }

    /// Notifications need a real app bundle; a bare binary has none to post from.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : .current()
    }

    /// Asks for permission once and makes notifications show even while the window is in front.
    func prepare() {
        guard let center else { return }
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func post(title: String, body: String, identifier: String, orderID: String) async -> Bool {
        // The switch in Settings, General, is SwitchedNotifier's, which wraps this one.
        guard let center else { return false }
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            return false
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = [Self.orderKey: orderID]
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            return true
        } catch {
            return false
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        await NotificationPresentation.inFront(windowChimes: windowChimes())
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
            let orderID = response.notification.request.content.userInfo[Self.orderKey] as? String
        else { return }
        await openOrder(orderID)
    }
}
