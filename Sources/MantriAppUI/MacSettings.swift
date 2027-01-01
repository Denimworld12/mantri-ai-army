import AppKit
import ServiceManagement
import UserNotifications

/// The settings that belong to the app on this Mac rather than to the court:
/// whether it opens at login, and whether DOOT may post notifications. The
/// window's General settings show them; the court never hears of them.
@MainActor
public protocol MacSettings: AnyObject {
    /// Whether the app opens at login, as macOS has it now.
    var opensAtLogin: LoginItemState { get }
    /// Asks macOS to open the app at login, or to stop. Throws when macOS refuses.
    func setOpensAtLogin(_ isOn: Bool) throws
    /// Whether DOOT posts notifications. On unless the King turned it off.
    var notifies: Bool { get set }
    /// What macOS lets the app's notifications do.
    func notificationPermission() async -> NotificationPermission
    /// The app's version and build, as the King reads it.
    var version: String { get }
    /// Opens the part of System Settings that holds a choice the app cannot make itself.
    func open(_ pane: SystemPane)
}

/// Whether the app is one of the Mac's login items.
public enum LoginItemState: String, Codable, Sendable {
    case on, off
    /// Asked for, and waiting for the King to allow it in System Settings.
    case waitingForApproval
    /// Not something this copy of the app can be, such as one run from a build folder.
    case unavailable
}

/// What macOS lets the app's notifications do.
public enum NotificationPermission: String, Codable, Sendable {
    case allowed, refused, notAsked
    /// There is no app to post from, as under `swift test`.
    case unavailable
}

/// A part of System Settings the window can send the King to.
public enum SystemPane: String, Codable, Sendable {
    case loginItems, notifications
}

/// The Mac's own login items, notification permission and the app's Info.plist.
@MainActor
public final class SystemMacSettings: MacSettings {
    /// DOOT's switch, in the app's defaults. Off when this is true, so a new install notifies.
    nonisolated public static let notificationsOffKey = "notificationsOff"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var opensAtLogin: LoginItemState {
        guard Bundle.main.bundleIdentifier != nil else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .waitingForApproval
        case .notRegistered: return .off
        case .notFound: return .off
        @unknown default: return .off
        }
    }

    public func setOpensAtLogin(_ isOn: Bool) throws {
        guard Bundle.main.bundleIdentifier != nil else { throw MacSettingRefusal.notAnApp }
        if isOn {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    public var notifies: Bool {
        get { !defaults.bool(forKey: Self.notificationsOffKey) }
        set { defaults.set(!newValue, forKey: Self.notificationsOffKey) }
    }

    public func notificationPermission() async -> NotificationPermission {
        guard Bundle.main.bundleIdentifier != nil else { return .unavailable }
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: return .allowed
        case .denied: return .refused
        case .notDetermined: return .notAsked
        @unknown default: return .refused
        }
    }

    /// What a copy run from a build folder, with no version of its own, gives as its version.
    public static let builtFromSource = "Built from source"

    public var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let short = info["CFBundleShortVersionString"] as? String else { return Self.builtFromSource }
        guard let build = info["CFBundleVersion"] as? String, !build.isEmpty else { return short }
        return "\(short) (\(build))"
    }

    public func open(_ pane: SystemPane) {
        switch pane {
        case .loginItems:
            SMAppService.openSystemSettingsLoginItems()
        case .notifications:
            let id = Bundle.main.bundleIdentifier ?? ""
            let address = "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)"
            if let url = URL(string: address) { NSWorkspace.shared.open(url) }
        }
    }
}

/// Why a setting kept by the Mac could not be changed, in words for beside it.
enum MacSettingRefusal: LocalizedError {
    case notAnApp

    var errorDescription: String? {
        switch self {
        case .notAnApp: "Only the installed app can open at login, not a copy run from a build folder."
        }
    }
}

/// What the General settings show, as the page reads it.
struct GeneralSettings: Encodable, Equatable {
    var opensAtLogin: LoginItemState
    var notifies: Bool
    var permission: NotificationPermission
    var version: String
    /// Why the last change to a setting did not take, by the setting's name.
    var refusals: [String: String] = [:]
}
