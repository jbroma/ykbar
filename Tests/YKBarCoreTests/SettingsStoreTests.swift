import Foundation
import Testing
@testable import YKBarCore

@Suite("SettingsStore")
struct SettingsStoreTests {
    @Test func roundTripsSettingsThroughUserDefaults() {
        let suiteName = "dev.ykbar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults, baseConfigURL: nil)
        var settings = store.load()
        #expect(settings == YKBarSettings())

        settings.hudPosition = .center
        settings.hudSize = .compact
        settings.screenEdgeGlow = false
        settings.soundName = "Pop"
        settings.repeatSoundSeconds = 8
        settings.setNickname("  work-nano  ", for: "12345678")
        store.save(settings)

        let loaded = store.load()
        #expect(loaded == settings)
        #expect(loaded.keyNicknames["12345678"] == "work-nano")

        settings.setNickname("   ", for: "12345678")
        #expect(settings.keyNicknames["12345678"] == nil)
    }

    @Test func layersBaseDefaultsUnderUserOverrides() throws {
        let suiteName = "dev.ykbar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ykbar-defaults-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let baseJSON = """
        {
          "hudPosition": "topRight",
          "soundName": "Submarine",
          "keyNicknames": {
            "5678": "work-nano",
            "9999": "backup-key"
          }
        }
        """
        try Data(baseJSON.utf8).write(to: tempURL)

        let store = SettingsStore(defaults: defaults, baseConfigURL: tempURL)
        var settings = store.load()
        #expect(settings.hudPosition == .topRight)
        #expect(settings.soundName == "Submarine")
        #expect(settings.keyNicknames["5678"] == "work-nano")
        #expect(settings.keyNicknames["9999"] == "backup-key")

        // Override only soundName in UI; base config updates to other keys still flow through.
        settings.soundName = "Pop"
        store.save(settings)

        let updatedBaseJSON = """
        {
          "hudPosition": "center",
          "soundName": "Submarine",
          "keyNicknames": {
            "5678": "work-nano",
            "9999": "backup-key",
            "1111": "travel-key"
          }
        }
        """
        try Data(updatedBaseJSON.utf8).write(to: tempURL)

        let reloaded = store.load()
        #expect(reloaded.hudPosition == .center)
        #expect(reloaded.soundName == "Pop")
        #expect(reloaded.keyNicknames["1111"] == "travel-key")
    }
}
