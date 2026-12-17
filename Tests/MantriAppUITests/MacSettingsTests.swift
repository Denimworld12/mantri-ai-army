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
