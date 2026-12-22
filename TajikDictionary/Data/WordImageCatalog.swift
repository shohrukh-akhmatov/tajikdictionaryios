import Foundation
import ImageIO
import UIKit

/// Offline index of curated word illustrations bundled under `word_images/`.
final class WordImageCatalog: @unchecked Sendable {
    static let shared: WordImageCatalog = loadFromBundle()

    struct Manifest: Decodable {
        let version: Int
        let dailyPool: [String]
        let tg: [String: String]?
        let en: [String: String]?
        let ru: [String: String]?
        let uz: [String: String]?
    }

    let dailyPool: [String]
    private let byLanguage: [Language: [String: String]]
    private let imageCache = NSCache<NSString, UIImage>()

    init(dailyPool: [String], byLanguage: [Language: [String: String]]) {
        self.dailyPool = dailyPool
        self.byLanguage = byLanguage
        self.imageCache.countLimit = 96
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
        self.init(dailyPool: manifest.dailyPool.filter { !$0.isEmpty }, byLanguage: maps)
    }

    func imageKey(for language: Language, headword: String) -> String? {
        let key = headword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        return byLanguage[language]?[key]
    }

    func headwords(for language: Language) -> [String] {
        Array(byLanguage[language]?.keys ?? [:].keys)
    }

    func dailyHeadword(for date: Date = .now) -> String? {
        guard !dailyPool.isEmpty else { return nil }
        let calendar = Calendar(identifier: .gregorian)
        let startOfDay = calendar.startOfDay(for: date)
        let daysSinceEpoch = Int(floor(startOfDay.timeIntervalSince1970 / 86_400))
        let index = ((daysSinceEpoch % dailyPool.count) + dailyPool.count) % dailyPool.count
        return dailyPool[index]
    }

    /// Explore-only rotation. The caller supplies the same local civil day as Android.
    func exploreDailyHeadwords(civilDay: Int) -> [String] {
        guard !dailyPool.isEmpty else { return [] }
        let remainder = civilDay % dailyPool.count
        let start = remainder < 0 ? remainder + dailyPool.count : remainder
        return (0..<min(dailyPool.count, 8)).map { dailyPool[(start + $0) % dailyPool.count] }
    }

    /// Do not show a Today card based on a manifest key or a lazily loaded image.
    /// Keep the widget, trainer and their current image-loading policies unchanged.
    func decodedExploreImage(forKey key: String) -> UIImage? {
        let url = Bundle.main.url(forResource: key, withExtension: "webp", subdirectory: "word_images")
            ?? Bundle.main.url(forResource: key, withExtension: "webp")
        guard let url, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return Self.decodeExploreImage(data)
    }

    static func decodeExploreImage(_ data: Data) -> UIImage? {
        guard data.starts(with: "RIFF".utf8),
              data.dropFirst(8).starts(with: "WEBP".utf8),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(
                  source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
              ),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { return nil }
        return UIImage(cgImage: decoded)
    }

    func image(forKey key: String) -> UIImage? {
        if let cached = imageCache.object(forKey: key as NSString) {
            return cached
        }
        let url = Bundle.main.url(forResource: key, withExtension: "webp", subdirectory: "word_images")
            ?? Bundle.main.url(forResource: key, withExtension: "webp")
        guard let url, let img = UIImage(contentsOfFile: url.path) else {
            return nil
        }
        imageCache.setObject(img, forKey: key as NSString)
        return img
    }

    private static func loadFromBundle() -> WordImageCatalog {
        let url = Bundle.main.url(forResource: "word_images", withExtension: "json", subdirectory: "word_images")
            ?? Bundle.main.url(forResource: "word_images", withExtension: "json")
        guard let url,
              let data = try? Data(contentsOf: url),
              let catalog = try? WordImageCatalog(data: data) else {
            return WordImageCatalog(dailyPool: [], byLanguage: [:])
        }
        return catalog
    }
}
