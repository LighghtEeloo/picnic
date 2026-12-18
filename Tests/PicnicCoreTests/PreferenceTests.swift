import Foundation
import Testing
import PicnicCore
@testable import Picnic

@MainActor
struct PreferenceTests {
    private let domain = UUID().uuidString
    private let current = UUID().uuidString
    private let older = UUID().uuidString

    private func open() -> Reader {
        Reader(defaults: PicnicPreferences.open(domain: domain, importing: [current, older]),
               camera: SimulatedCamera(), speechEngine: SimulatedSpeech())
    }

    private func withDomains(_ run: (UserDefaults) throws -> Void) throws {
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer {
            for name in [domain, current, older] { defaults.removePersistentDomain(forName: name) }
        }
        try run(defaults)
    }

    @Test func importOnlyPicnicSettingsWithNewestChoicesAndPerDeviceRotations() throws {
        try withDomains { defaults in
            let legacyAgy = Data(#"{"modelID":"gemini-4-hydrogen-low","flags":"","timeoutSeconds":90}"#.utf8)
            var expectedSettings = TranslationSettings(provider: .agy)
            expectedSettings.agy.modelID = "gemini-4-hydrogen-low"
            let order = ReadingOrder(dialogue: .leftToRight)
            let legacy: [String: Any] = [
                "autoPreview": true, "showGuides": true, "noteSize": 16,
                "pronunciation": Pronunciation.romaji.rawValue, "visibleKinds": ["对白"],
                "agySettings": legacyAgy, "readingOrder": try JSONEncoder().encode(order),
                "confirmedCamera": "old", "lastCameraName": "Old", "cameraTurns": ["old": 2, "new": 1],
                "confirmed": true, "NSWindow Frame reader": "ignored"
            ]
            var speech = SpeechSettings()
            speech.autoRead = true
            speech.voicevoxID = "7"
            let recent: [String: Any] = [
                "autoPreview": false, "showGuides": false, "noteSize": 18, "visibleKinds": [String](),
                "speechSettings": try JSONEncoder().encode(speech),
                "confirmedCamera": "new", "lastCameraName": "New", "cameraTurns": ["new": 0, "desk": 1],
                "temporary": "ignored"
            ]
            defaults.setPersistentDomain(legacy, forName: older)
            defaults.setPersistentDomain(recent, forName: current)
            defaults.setPersistentDomain(["noteSize": 20, "cameraTurns": ["desk": 3]], forName: domain)

            let reader = open()
            #expect(!reader.autoPreview && reader.visibleKinds.isEmpty)
            #expect(reader.settings == expectedSettings && reader.readingOrder == order && reader.speechSettings == speech)
            #expect(reader.cameraPreferences.id == "new" && reader.recentCameraName == "New")
            #expect(reader.cameraPreferences.turns(for: "old") == 2)
            let stored = try #require(reader.defaults.persistentDomain(forName: domain))
            #expect(stored["cameraTurns"] as? [String: Int] == ["old": 2, "new": 0, "desk": 3])
            #expect(stored["noteSize"] as? Int == 20 && stored["showGuides"] as? Bool == false)
            #expect(stored["pronunciation"] as? String == Pronunciation.romaji.rawValue)
            #expect(stored["confirmed"] == nil && stored["NSWindow Frame reader"] == nil && stored["temporary"] == nil)
            #expect(NSDictionary(dictionary: legacy).isEqual(to: defaults.persistentDomain(forName: older) ?? [:]))
            #expect(NSDictionary(dictionary: recent).isEqual(to: defaults.persistentDomain(forName: current) ?? [:]))
        }
    }

    @Test func malformedBundleValuesFallBackWithoutMixingCameraIdentities() throws {
        try withDomains { defaults in
            let invalidAgent = Data(#"{"modelID":"gemini-4-neon-low","flags":"--unknown","timeoutSeconds":90}"#.utf8)
            var invalidTranslation = TranslationSettings(provider: .codex)
            invalidTranslation.codex.flags = "--unknown"
            var invalidSpeech = SpeechSettings()
            invalidSpeech.rate = 10
            defaults.setPersistentDomain([
                "noteSize": 99, "pronunciation": "unknown", "visibleKinds": ["unknown"],
                "readingOrder": Data("bad".utf8),
                "translationSettings": try JSONEncoder().encode(invalidTranslation),
                "agySettings": invalidAgent,
                "speechSettings": try JSONEncoder().encode(invalidSpeech),
                "confirmedCamera": "new", "cameraTurns": ["new": 4, "other": -1]
            ], forName: current)
            let legacyAgent = Data(#"{"modelID":"gemini-4-neon-low","flags":"--stdio","timeoutSeconds":90}"#.utf8)
            // Migration keeps the legacy model, now that agy no longer starts from one.
            var expectedAgent = TranslationSettings(provider: .agy)
            expectedAgent.agy.modelID = "gemini-4-neon-low"
            expectedAgent.agy.flags = "--stdio"
            let order = ReadingOrder(pages: .leftToRight)
            let speech = Data("""
                {"voiceID":"ja","rate":1.2,"gap":3,"preferKana":false,"autoRead":true,"includeSounds":true,"repeatLines":false}
                """.utf8)
            defaults.setPersistentDomain([
                "noteSize": 19, "pronunciation": Pronunciation.off.rawValue, "visibleKinds": ["旁白"],
                "readingOrder": try JSONEncoder().encode(order), "agySettings": legacyAgent,
                "speechSettings": speech, "confirmedCamera": "old", "lastCameraName": "Old", "cameraTurns": ["new": 2]
            ], forName: older)

            let reader = open()
            #expect(reader.settings == expectedAgent && reader.readingOrder == order && reader.visibleKinds == [.narration])
            #expect(reader.speechSettings.voiceID == "ja" && reader.speechSettings.autoRead)
            #expect(reader.speechSettings.gap.seconds == 2 && reader.speechSettings.rate == 1.2)
            #expect(reader.defaults.integer(forKey: "noteSize") == 19)
            #expect(reader.defaults.string(forKey: "pronunciation") == Pronunciation.off.rawValue)
            #expect(reader.cameraPreferences.id == "new" && reader.recentCameraName == nil)
            #expect(reader.defaults.dictionary(forKey: "cameraTurns") as? [String: Int] == ["new": 2])
        }
    }

    @Test func reopeningUsesOnlySharedSettingsEvenAfterAnIndividualReset() throws {
        try withDomains { defaults in
            defaults.setPersistentDomain(["noteSize": 22], forName: older)
            let reader = open()
            #expect(reader.defaults.integer(forKey: "noteSize") == 22)
            reader.defaults.removeObject(forKey: "noteSize")
            reader.defaults.set(false, forKey: "showGuides")
            reader.speechSettings.autoRead = true
            reader.readingOrder.pages = .leftToRight
            reader.visibleKinds = [.dialogue, .thought]
            reader.autoPreview = false
            reader.cameraPreferences.remember(CameraOption(id: "desk", name: "Desk"))
            reader.cameraPreferences.save(turns: 1, for: "desk")
            var agent = TranslationSettings(provider: .claude)
            agent.agy.timeoutSeconds = 60
            agent.claude.modelID = "sonnet"
            agent.claude.effort = "low"
            reader.saveSettings(agent)

            defaults.setPersistentDomain(["autoPreview": true, "noteSize": 23], forName: current)
            let reopened = open()
            #expect(reopened.defaults.object(forKey: "noteSize") == nil)
            #expect(reopened.defaults.object(forKey: "showGuides") as? Bool == false)
            #expect(reopened.speechSettings.autoRead && reopened.readingOrder.pages == .leftToRight)
            #expect(!reopened.autoPreview && reopened.visibleKinds == [.dialogue, .thought])
            #expect(reopened.cameraPreferences.turns(for: "desk") == 1 && reopened.recentCameraName == "Desk")
            #expect(reopened.settings == agent)
        }
    }
}
