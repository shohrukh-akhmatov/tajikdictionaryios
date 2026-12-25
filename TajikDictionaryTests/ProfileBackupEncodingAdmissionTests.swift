import Foundation
import XCTest
@testable import TajikDictionary

@MainActor
final class ProfileBackupEncodingAdmissionTests: XCTestCase {
    private let instant = Date(timeIntervalSince1970: 1_800_000_000)

    // The previous encodeProfiles body, without the necessary lower-bound
    // admission, for exact comparison of accepted synthetic backups.
    private func legacyEncode(_ profiles: [FavoritesBackup.ProfileEntryBackup],
                              active: String = "default", platform: String = "ios",
                              version: String = "1.0") throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(FavoritesBackup.MultiProfilePayload(
            format: FavoritesBackup.profileBackupFormat,
            version: FavoritesBackup.profileBackupVersion,
            exportedAt: Int64(instant.timeIntervalSince1970 * 1000),
            activeProfileId: active,
            app: .init(platform: platform, version: version),
            profiles: profiles
        ))
    }

    private func encode(_ profiles: [FavoritesBackup.ProfileEntryBackup],
                        active: String = "default", platform: String = "ios",
                        version: String = "1.0") throws -> Data {
        try FavoritesBackup.encodeProfiles(profiles: profiles, activeProfileId: active,
            platform: platform, appVersion: version, exportedAt: instant)
    }

    private func entry(preview: String = "", settings: FavoritesBackup.ProfileSettingsBackup = .init(),
                       profile: LearnerProfile = .defaultProfile()) -> FavoritesBackup.ProfileEntryBackup {
        .init(profile: profile, settings: settings,
              favorites: [.init(entryId: 42, lang: "tg", headword: "салом",
                                preview: preview, addedAt: 5)],
              flashcards: [], dailyLogs: [])
    }

    func testAcceptedAllFieldFamiliesPreserveExactOldWireBytes() throws {
        let text = "тоҷикӣ / \"\u{0001}\n e\u{0301} é 🦊"
        let profile = LearnerProfile(id: "fixture", name: text, avatar: "🖼", colorHex: "#087653")
        var settings = FavoritesBackup.ProfileSettingsBackup(studyMode: "tj-en", dailyGoal: 17,
            placementLevel: "A2", diagnosticPlacement: .init(grammarLevel: "A1",
            vocabLevel: "A2", listeningLevel: "A1", ieltsHigh: false,
            testedOutGrammarUnitIds: [text, ""], weakGrammarUnitIds: ["unit-2"], vocabFloorRank: 4))
        settings.practiceReports = [text: Data([0, 1, 2, 255]), "empty": Data()]
        let full = FavoritesBackup.ProfileEntryBackup(
            profile: profile, settings: settings,
            favorites: [.init(entryId: 42, lang: "tg", headword: text, preview: text, addedAt: 5)],
            flashcards: [.init(entryId: 42, lang: "tg", headword: text, preview: text,
                repetitions: 1, intervalDays: 1, easeFactor: 2.5, nextReviewAt: 5,
                masteryStage: 0, stabilityDays: 1, lapses: 0, lastReviewedAt: 4,
                isKnownSkipped: false, vocabState: text)],
            dailyLogs: [.init(dateKey: text, wordsReviewed: 1, wordsLearned: 1,
                xpEarned: 2, roundsCompleted: 1, studySeconds: 5, correctReviews: 1)],
            weeklyChallenges: [.init(weekKey: text)],
            deletedFavoriteIds: [1, -2],
            grammarTopicProgress: [.init(topicId: text, unitId: "unit", levelId: "A1",
                lessonStageMask: 1, bestScorePct: 70, passed: true, testedOut: false,
                receptiveMastery: 0.4, productiveMastery: 0.5, stabilityDays: 3,
                difficulty: 5, repetitions: 1, lapses: 0, lastReviewedAtMs: 2,
                nextReviewAtMs: 3, weakTargetsJson: text, updatedAtMs: 4)],
            grammarTestAttempts: [.init(id: "attempt", scope: "topic", targetId: text,
                scorePct: 70, correctCount: 7, totalCount: 10, passed: true,
                missedTargetsJson: text, createdAtMs: 4)])
        let profiles = [full, entry()]
        let before = try legacyEncode(profiles, active: profile.id, platform: text, version: "1.0")
        let after = try encode(profiles, active: profile.id, platform: text, version: "1.0")
        XCTAssertEqual(before, after)
        XCTAssertTrue(FavoritesBackupImportPreflight.isValidatedProfileExport(after))
    }

    func testImpossibleRawStringBytesRefuseEntireExportBeforeEncoding() throws {
        let cap = FavoritesBackupImportPreflight.maxBytes
        // Multi-byte text rather than Character count. The mandatory row and
        // envelope overhead are deliberately not needed for this refusal.
        let huge = String(repeating: "ӣ", count: cap / 2 + 1)
        XCTAssertThrowsError(try encode([entry(preview: huge)]))
        XCTAssertThrowsError(try encode([entry()], version: huge))

        // The sum of two individually smaller fields is too large.
        let half = String(repeating: "x", count: cap / 2)
        XCTAssertThrowsError(try encode([entry(preview: half), entry(preview: half)]))
    }

    func testOptionalReportDataAndDiagnosticStringsShareTheBudget() throws {
        let cap = FavoritesBackupImportPreflight.maxBytes
        var settings = FavoritesBackup.ProfileSettingsBackup()
        // Raw Data fits the limit, but default base64 expansion alone cannot.
        settings.practiceReports = ["fixture": Data(repeating: 0, count: (cap / 4) * 3 + 1)]
        XCTAssertThrowsError(try encode([entry(settings: settings)]))

        settings.practiceReports = ["fixture": Data([0])]
        let part = String(repeating: "т", count: cap / 4)
        settings.diagnosticPlacement = .init(grammarLevel: "A1", vocabLevel: "A1",
            listeningLevel: nil, ieltsHigh: false, testedOutGrammarUnitIds: [part],
            weakGrammarUnitIds: [part], vocabFloorRank: 1)
        XCTAssertThrowsError(try encode([entry(settings: settings)]))
    }

    func testExactAcceptedBoundaryStillEncodesAndEscapeExpansionStillUsesFinalChecker() throws {
        let cap = FavoritesBackupImportPreflight.maxBytes
        let empty = try legacyEncode([entry()]).count
        let fits = [entry(preview: String(repeating: "a", count: cap - empty))]
        let oldBytes = try legacyEncode(fits)
        let newBytes = try encode(fits)
        XCTAssertEqual(oldBytes.count, cap)
        XCTAssertEqual(newBytes, oldBytes)
        XCTAssertTrue(FavoritesBackupImportPreflight.isValidatedProfileExport(newBytes))

        // Lower-bound admission is not a replacement for final exact JSON
        // validation: control escaping alone can exceed the output cap.
        let expands = [entry(preview: String(repeating: "\u{0001}", count: cap / 6 + 1))]
        let encoded = try encode(expands)
        XCTAssertGreaterThan(encoded.count, cap)
        XCTAssertFalse(FavoritesBackupImportPreflight.isValidatedProfileExport(encoded))
    }
}
