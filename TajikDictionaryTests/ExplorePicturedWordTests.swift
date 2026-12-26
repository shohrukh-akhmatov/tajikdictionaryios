import Foundation
import UIKit
import XCTest
@testable import TajikDictionary

final class ExplorePicturedWordTests: XCTestCase {
    func testCivilDayRotationWrapsAndCapsTheCatalogProbe() {
        let heads = (0..<10).map { "word\($0)" }
        let catalog = WordImageCatalog(dailyPool: heads, byLanguage: [:])

        XCTAssertEqual(catalog.exploreDailyHeadwords(civilDay: 8), [
            "word8", "word9", "word0", "word1", "word2", "word3", "word4", "word5"
        ])
        XCTAssertEqual(catalog.exploreDailyHeadwords(civilDay: -1).first, "word9")
        XCTAssertEqual(
            WordImageCatalog(dailyPool: [], byLanguage: [:]).exploreDailyHeadwords(civilDay: 3),
            []
        )
        XCTAssertEqual(
            WordImageCatalog(dailyPool: ["word"], byLanguage: [:]).exploreDailyHeadwords(civilDay: -3),
            ["word"]
        )
    }

    @MainActor
    func testMissingMappingWrongLanguageAndInvalidDecoderDoNotBecomeCards() throws {
        let catalog = WordImageCatalog(
            dailyPool: ["bad", "good"], byLanguage: [.tajik: ["bad": "bad-key", "good": "good-key"]]
        )
        let wrongLanguage = Entry(id: 1, language: .english, headword: "good", pos: nil, frequency: 1, topic: nil)
        let noMapping = Entry(id: 2, language: .tajik, headword: "absent", pos: nil, frequency: 1, topic: nil)
        let bad = Entry(id: 3, language: .tajik, headword: "bad", pos: nil, frequency: 1, topic: nil)
        let good = Entry(id: 4, language: .tajik, headword: "good", pos: nil, frequency: 1, topic: nil)
        let decoded = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
        var attempts: [String] = []

        let result = try XCTUnwrap(ExplorePicturedWord.firstDecoded(
            candidates: [wrongLanguage, noMapping, bad, good], catalog: catalog
        ) { key in
            attempts.append(key)
            return key == "good-key" ? decoded : nil
        })
        XCTAssertEqual(attempts, ["bad-key", "good-key"])
        XCTAssertEqual(result.entry, good)
        XCTAssertTrue(result.image === decoded)
        XCTAssertNil(ExplorePicturedWord.firstDecoded(candidates: [bad], catalog: catalog) { _ in nil })
    }

    @MainActor
    func testDetailPhotoRequiresExactDictionaryMappingAndCurrentVisit() throws {
        let catalog = WordImageCatalog(dailyPool: [], byLanguage: [.tajik: ["good": "good-key"]])
        let exact = Entry(id: 1, language: .tajik, headword: "good", pos: nil, frequency: 1, topic: nil)
        let differentID = Entry(id: 2, language: .tajik, headword: "good", pos: nil, frequency: 1, topic: nil)
        let differentLanguage = Entry(id: 1, language: .english, headword: "good", pos: nil, frequency: 1, topic: nil)
        let differentHead = Entry(id: 1, language: .tajik, headword: "bad", pos: nil, frequency: 1, topic: nil)
        let visit = UUID()
        let decoded = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
        var attempts: [String] = []
        let photo = try XCTUnwrap(DetailWordPhoto.resolve(entry: exact, visit: visit, catalog: catalog) {
            attempts.append($0)
            return decoded
        })
        XCTAssertTrue(photo.image === decoded)
        XCTAssertTrue(photo.matches(entry: exact, visit: visit))
        XCTAssertFalse(photo.matches(entry: exact, visit: UUID()))
        XCTAssertFalse(photo.matches(entry: differentID, visit: visit))
        XCTAssertFalse(photo.matches(entry: differentLanguage, visit: visit))
        XCTAssertFalse(photo.matches(entry: differentHead, visit: visit))
        XCTAssertNil(DetailWordPhoto.resolve(entry: differentLanguage, visit: visit, catalog: catalog) {
            attempts.append($0)
            return decoded
        })
        XCTAssertNil(DetailWordPhoto.resolve(entry: differentHead, visit: visit, catalog: catalog) {
            attempts.append($0)
            return decoded
        })
        XCTAssertEqual(attempts, ["good-key"])
        XCTAssertNil(DetailWordPhoto.resolve(entry: exact, visit: visit, catalog: catalog) { _ in nil })
    }

    func testImmersionWithholdsOnlyUnrevealedNonEnglishMeaning() {
        for language in Language.allCases {
            XCTAssertTrue(ExplorePicturedWord.allowsMeaning(immersion: .support, language: language, revealed: false))
            XCTAssertTrue(ExplorePicturedWord.allowsMeaning(immersion: .bridge, language: language, revealed: false))
            XCTAssertEqual(
                ExplorePicturedWord.allowsMeaning(immersion: .immersion, language: language, revealed: false),
                language == .english
            )
            XCTAssertTrue(ExplorePicturedWord.allowsMeaning(immersion: .immersion, language: language, revealed: true))
        }
    }

    @MainActor
    func testActualBundledWebPDecodesButBrokenOrNonWebPDataDoesNot() throws {
        let decoded = try XCTUnwrap(WordImageCatalog.shared.decodedExploreImage(forKey: "apple"))
        XCTAssertGreaterThan(decoded.size.width, 0)
        XCTAssertGreaterThan(decoded.size.height, 0)
        XCTAssertNil(WordImageCatalog.shared.decodedExploreImage(forKey: "missing-test-image-key"))
        XCTAssertNil(WordImageCatalog.decodeExploreImage(Data("RIFF0000WEBP".utf8)))
        let png = try XCTUnwrap(decoded.pngData())
        XCTAssertNil(WordImageCatalog.decodeExploreImage(png))
    }

    func testDatabaseUsesExactTajikNounAndNeverAnImagelessFrequencyFallback() async throws {
        let url = try PortableXCTestResources.app("dictionary", ext: "sqlite")
        let repository = try DictionaryRepository(databaseURL: url)
        let catalog = WordImageCatalog(
            dailyPool: ["wotd-missing-exact-fixture", "дар"],
            byLanguage: [.tajik: ["wotd-missing-exact-fixture": "missing", "дар": "door"]]
        )
        let candidates = try await repository.explorePictureCandidates(civilDay: 0, imageCatalog: catalog)
        XCTAssertEqual(candidates.map(\.headword), ["дар"])
        XCTAssertEqual(candidates.first?.language, .tajik)
        XCTAssertEqual(candidates.first?.pos, .noun)

        let unmatched = WordImageCatalog(dailyPool: ["wotd-missing-exact-fixture"], byLanguage: [
            .tajik: ["wotd-missing-exact-fixture": "missing"]
        ])
        let noCandidates = try await repository.explorePictureCandidates(civilDay: 0, imageCatalog: unmatched)
        XCTAssertTrue(noCandidates.isEmpty)
    }
}
