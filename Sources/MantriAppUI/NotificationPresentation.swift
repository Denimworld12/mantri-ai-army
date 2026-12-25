import UserNotifications

/// What a notification does while MANTRI is already in front.
public enum NotificationPresentation {
    /// Keep the notification visible without playing over the window's chime.
    public static let inFront: UNNotificationPresentationOptions = [.banner, .list]
}
