import Foundation
import PicnicCore

@MainActor
enum PicnicPreferences {
    // This name belongs to the user's settings, not to a particular build of Picnic.
    static let shared = open(domain: "io.github.lighghteeloo.picnic.settings",
                             importing: ["io.github.lighghteeloo.picnic", "local.picnic.reader"])

    static func open(domain: String, importing bundleDomains: [String]) -> UserDefaults {
        guard let defaults = UserDefaults(suiteName: domain) else { return .standard }
        let marker = "didImportBundleSettings"
        var settings = defaults.persistentDomain(forName: domain) ?? [:]
        guard settings[marker] as? Bool != true else { return defaults }

        // Read only persisted values, never registration defaults or system-wide overrides.
        for name in bundleDomains {
            guard let source = defaults.persistentDomain(forName: name) else { continue }
            importMissing(from: source, into: &settings)
        }
        settings[marker] = true
        defaults.setPersistentDomain(settings, forName: domain)
        return defaults
    }

    private static func importMissing(from source: [String: Any], into settings: inout [String: Any]) {
        func copy<T>(_ key: String, as type: T.Type, where valid: (T) -> Bool = { _ in true }) {
            guard settings[key] == nil, let value = source[key] as? T, valid(value) else { return }
            settings[key] = value
        }

        copy("autoPreview", as: Bool.self)
        copy("showGuides", as: Bool.self)
        copy("noteSize", as: Int.self) { (14...26).contains($0) }
        copy("pronunciation", as: String.self) { Pronunciation(rawValue: $0) != nil }
        copy("visibleKinds", as: [String].self) { $0.allSatisfy { Line.Kind(rawValue: $0) != nil } }

        let decoder = JSONDecoder()
        copy("readingOrder", as: Data.self) { (try? decoder.decode(ReadingOrder.self, from: $0)) != nil }
        copy("translationSettings", as: Data.self) {
            (try? decoder.decode(TranslationSettings.self, from: $0).arguments()) != nil
        }
        if settings["translationSettings"] == nil {
            copy("agySettings", as: Data.self) { TranslationSettings.decodeLegacyAgy($0) != nil }
        }
        copy("speechSettings", as: Data.self) {
            guard let speech = try? decoder.decode(SpeechSettings.self, from: $0) else { return false }
            return (0.6...1.4).contains(speech.rate)
        }

        // Never pair a device ID with another installation's camera name.
        if settings["confirmedCamera"] == nil, settings["lastCameraName"] == nil,
           let id = source["confirmedCamera"] as? String, !id.isEmpty {
            settings["confirmedCamera"] = id
            copy("lastCameraName", as: String.self) { !$0.isEmpty }
        }
        if let rotations = source["cameraTurns"] as? [String: Any] {
            var turns = settings["cameraTurns"] as? [String: Any] ?? [:]
            for (id, value) in rotations where !id.isEmpty && turns[id] == nil {
                if let count = value as? Int, (0...3).contains(count) { turns[id] = count }
            }
            if !turns.isEmpty { settings["cameraTurns"] = turns }
        }
    }
}
