import Foundation

/// Offline index of pre-bundled practice sentence audio assets bundled under `audio/`.
final class PrebundledAudioCatalog: @unchecked Sendable {
    static let shared: PrebundledAudioCatalog = loadFromBundle()

    struct Manifest: Decodable {
        let tg: [String: String]?
        let en: [String: String]?
        let ru: [String: String]?
        let uz: [String: String]?
        let entries: [String: String]?
    }

    private let byLanguage: [Language: [String: String]]
    private let byEntryId: [Int64: String]

    init(byLanguage: [Language: [String: String]], byEntryId: [Int64: String]) {
        self.byLanguage = byLanguage
        self.byEntryId = byEntryId
    }

    convenience init(data: Data) throws {
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        var maps: [Language: [String: String]] = [:]
        func normalize(_ dict: [String: String]?) -> [String: String] {
            guard let dict else { return [:] }
            var out: [String: String] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                let nk = k.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let nv = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if !nk.isEmpty && !nv.isEmpty {
                    out[nk] = nv
                }
            }
            return out
        }
        maps[.tajik] = normalize(manifest.tg)
        maps[.english] = normalize(manifest.en)
        maps[.russian] = normalize(manifest.ru)
        maps[.uzbek] = normalize(manifest.uz)

        var entriesMap: [Int64: String] = [:]
        if let entries = manifest.entries {
            for (k, v) in entries {
                if let id = Int64(k), !v.isEmpty {
                    entriesMap[id] = v
                }
            }
        }

        self.init(byLanguage: maps, byEntryId: entriesMap)
    }

    func audioAsset(for language: Language, text: String) -> String? {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        return byLanguage[language]?[key]
    }

    func audioAsset(forEntry entryId: Int64) -> String? {
        guard entryId > 0 else { return nil }
        return byEntryId[entryId]
    }

    func hasAudio(for language: Language, text: String) -> Bool {
        audioAsset(for: language, text: text) != nil
    }

    private static func loadFromBundle() -> PrebundledAudioCatalog {
        let url = Bundle.main.url(forResource: "audio_index", withExtension: "json", subdirectory: "audio")
            ?? Bundle.main.url(forResource: "audio_index", withExtension: "json")
        guard let url,
              let data = try? Data(contentsOf: url),
              let catalog = try? PrebundledAudioCatalog(data: data) else {
            return PrebundledAudioCatalog(byLanguage: [:], byEntryId: [:])
        }
        return catalog
    }
}
