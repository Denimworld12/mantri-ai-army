import CourtContract
import Foundation
import Testing

@testable import MantriAppUI

@Suite @MainActor struct MacSettingsTests {
    /// Defaults of the test's own, gone again when it ends.
    private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let name = "MacSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test func notificationsAreOnUntilTheKingTurnsThemOff() {
        withDefaults { defaults in
            let settings = SystemMacSettings(defaults: defaults)
            #expect(settings.notifies)
            settings.notifies = false
            // The notifier reads the same key, with no settings object of its own.
            #expect(defaults.bool(forKey: SystemMacSettings.notificationsOffKey))
            #expect(!SystemMacSettings(defaults: defaults).notifies)
            settings.notifies = true
            #expect(!defaults.bool(forKey: SystemMacSettings.notificationsOffKey))
        }
    }

    @Test func dootPostsNothingWhileNotificationsAreOff() async {
        final class Counting: NotificationPosting, @unchecked Sendable {
            var posted = 0
            func post(title: String, body: String, identifier: String, orderID: String) async -> Bool {
                posted += 1
                return true
            }
        }
        let name = "MacSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let poster = Counting()
        let notifier = SwitchedNotifier(poster, defaults: defaults)
        let settings = SystemMacSettings(defaults: defaults)

        #expect(await notifier.post(title: "Ready", body: "", identifier: "1", orderID: "o"))
        settings.notifies = false
        #expect(await !notifier.post(title: "Ready", body: "", identifier: "2", orderID: "o"))
        #expect(poster.posted == 1)
        settings.notifies = true
        #expect(await notifier.post(title: "Ready", body: "", identifier: "3", orderID: "o"))
        #expect(poster.posted == 2)
    }

    @Test func aRefusalFromMacOSIsSaidInPlainWords() {
        struct Refused: LocalizedError {
            var errorDescription: String? { "The operation couldn’t be completed. Operation not permitted" }
        }
        #expect(
            WebCourt.refusalWords(Refused(), turningOn: true)
                == "macOS did not add MANTRI AI Army to the apps that open at login: The operation couldn’t be completed. Operation not permitted.")
        #expect(
            WebCourt.refusalWords(Refused(), turningOn: false)
                == "macOS did not take MANTRI AI Army off the apps that open at login: The operation couldn’t be completed. Operation not permitted.")
        #expect(
            WebCourt.refusalWords(MacSettingRefusal.notAnApp, turningOn: true)
                == "Only the installed app can open at login, not a copy run from a build folder.")
    }
}
