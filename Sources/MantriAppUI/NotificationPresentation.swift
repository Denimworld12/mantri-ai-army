import UserNotifications

/// What a notification does while MANTRI is already in front.
public enum NotificationPresentation {
    /// The window's own chime already sounds for the event when it chimes, so the system sound is left out then.
    public static func inFront(windowChimes: Bool) -> UNNotificationPresentationOptions {
        windowChimes ? [.banner, .list] : [.banner, .list, .sound]
    }
}
