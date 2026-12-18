import CourtContract
import Foundation

/// DOOT's notifications behind the switch in Settings, General: while the
/// King has it off, nothing reaches the poster and `post` returns `false`.
public final class SwitchedNotifier: NotificationPosting, @unchecked Sendable {
    private let poster: any NotificationPosting
    private let defaults: UserDefaults

    /// `defaults` holds the switch under `SystemMacSettings.notificationsOffKey`.
    public init(_ poster: any NotificationPosting, defaults: UserDefaults = .standard) {
        self.poster = poster
        self.defaults = defaults
    }

    public func post(title: String, body: String, identifier: String, orderID: String) async -> Bool {
        guard !defaults.bool(forKey: SystemMacSettings.notificationsOffKey) else { return false }
        return await poster.post(title: title, body: body, identifier: identifier, orderID: orderID)
    }
}
