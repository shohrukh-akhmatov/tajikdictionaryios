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

    func sentenceEntries(for language: Language, naturalOnly: Bool = true) -> [(text: String, asset: String)] {
        guard let map = byLanguage[language] else { return [] }
        return map
            .filter { _, asset in
                if !naturalOnly { return true }
                return !asset.contains("en_words/")
            }
            .sorted { $0.value < $1.value }
            .map { (text: $0.key, asset: $0.value) }
    }

    private static func loadFromBundle() -> PrebundledAudioCatalog {
        func loadManifest(_ name: String) -> PrebundledAudioCatalog? {
            let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "audio")
                ?? Bundle.main.url(forResource: name, withExtension: "json")
            guard let url, let data = try? Data(contentsOf: url) else { return nil }
            return try? PrebundledAudioCatalog(data: data)
        }
        let base = loadManifest("audio_index") ?? PrebundledAudioCatalog(byLanguage: [:], byEntryId: [:])
        guard let enWords = loadManifest("en_words_index") else { return base }
        var mergedLang = base.byLanguage
        for (lang, map) in enWords.byLanguage {
            var existing = mergedLang[lang] ?? [:]
            for (k, v) in map { existing[k] = v }
            mergedLang[lang] = existing
        }
        var mergedEntries = base.byEntryId
        for (id, v) in enWords.byEntryId { mergedEntries[id] = v }
        return PrebundledAudioCatalog(byLanguage: mergedLang, byEntryId: mergedEntries)
    }
}
