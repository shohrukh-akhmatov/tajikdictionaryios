import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Portable JSON backup format (v1 favorites-only, v2 full learning backup, and
/// cross-platform multi-user `ProfileBackup v1`) shared across Android and iOS.
enum FavoritesBackup {
    static let currentVersion = 2
    static let profileBackupFormat = "tajikdictionary.profile-backup"
    static let profileBackupVersion = 1

    struct Record: Codable, Equatable, Sendable {
        var entryId: Int64
        let lang: String
        let headword: String
        let preview: String
        let addedAt: Int64
    }

    struct FlashcardRecord: Codable, Equatable, Sendable {
        var entryId: Int64
        let lang: String
        let headword: String
        let preview: String
        let repetitions: Int
        let intervalDays: Int
        let easeFactor: Double
        let nextReviewAt: Int64
        let masteryStage: Int
        let stabilityDays: Double
        let lapses: Int
        let lastReviewedAt: Int64?
        let isKnownSkipped: Bool
        var difficulty: Double = 5.0
        var vocabState: String = "LEARNING"
        var recognitionReps: Int = 0
        var productionReps: Int = 0
        var contextReps: Int = 0
        var listeningReps: Int = 0
        var formReps: Int = 0
        var collocationReps: Int = 0
        var calibratedGuesses: Int = 0
        var overconfidentErrors: Int = 0

        init(
            entryId: Int64,
            lang: String,
            headword: String,
            preview: String,
            repetitions: Int,
            intervalDays: Int,
            easeFactor: Double,
            nextReviewAt: Int64,
            masteryStage: Int,
            stabilityDays: Double,
            lapses: Int,
            lastReviewedAt: Int64?,
            isKnownSkipped: Bool,
            difficulty: Double = 5.0,
            vocabState: String = "LEARNING",
            recognitionReps: Int = 0,
            productionReps: Int = 0,
            contextReps: Int = 0,
            listeningReps: Int = 0,
            formReps: Int = 0,
            collocationReps: Int = 0,
            calibratedGuesses: Int = 0,
            overconfidentErrors: Int = 0
        ) {
            self.entryId = entryId
            self.lang = lang
            self.headword = headword
            self.preview = preview
            self.repetitions = repetitions
            self.intervalDays = intervalDays
            self.easeFactor = easeFactor
            self.nextReviewAt = nextReviewAt
            self.masteryStage = masteryStage
            self.stabilityDays = stabilityDays
            self.lapses = lapses
            self.lastReviewedAt = lastReviewedAt
            self.isKnownSkipped = isKnownSkipped
            self.difficulty = difficulty
            self.vocabState = vocabState
            self.recognitionReps = recognitionReps
            self.productionReps = productionReps
            self.contextReps = contextReps
            self.listeningReps = listeningReps
            self.formReps = formReps
            self.collocationReps = collocationReps
            self.calibratedGuesses = calibratedGuesses
            self.overconfidentErrors = overconfidentErrors
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                entryId: try c.decode(Int64.self, forKey: .entryId),
                lang: try c.decode(String.self, forKey: .lang),
                headword: try c.decode(String.self, forKey: .headword),
                preview: (try? c.decodeIfPresent(String.self, forKey: .preview)) ?? "",
                repetitions: (try? c.decodeIfPresent(Int.self, forKey: .repetitions)) ?? 0,
                intervalDays: (try? c.decodeIfPresent(Int.self, forKey: .intervalDays)) ?? 0,
                easeFactor: (try? c.decodeIfPresent(Double.self, forKey: .easeFactor)) ?? 2.5,
                nextReviewAt: (try? c.decodeIfPresent(Int64.self, forKey: .nextReviewAt)) ?? 0,
                masteryStage: (try? c.decodeIfPresent(Int.self, forKey: .masteryStage)) ?? 0,
                stabilityDays: (try? c.decodeIfPresent(Double.self, forKey: .stabilityDays)) ?? 0.0,
                lapses: (try? c.decodeIfPresent(Int.self, forKey: .lapses)) ?? 0,
                lastReviewedAt: try? c.decodeIfPresent(Int64.self, forKey: .lastReviewedAt),
                isKnownSkipped: (try? c.decodeIfPresent(Bool.self, forKey: .isKnownSkipped)) ?? false,
                difficulty: (try? c.decodeIfPresent(Double.self, forKey: .difficulty)) ?? 5.0,
                vocabState: (try? c.decodeIfPresent(String.self, forKey: .vocabState)) ?? "LEARNING",
                recognitionReps: (try? c.decodeIfPresent(Int.self, forKey: .recognitionReps)) ?? 0,
                productionReps: (try? c.decodeIfPresent(Int.self, forKey: .productionReps)) ?? 0,
                contextReps: (try? c.decodeIfPresent(Int.self, forKey: .contextReps)) ?? 0,
                listeningReps: (try? c.decodeIfPresent(Int.self, forKey: .listeningReps)) ?? 0,
                formReps: (try? c.decodeIfPresent(Int.self, forKey: .formReps)) ?? 0,
                collocationReps: (try? c.decodeIfPresent(Int.self, forKey: .collocationReps)) ?? 0,
                calibratedGuesses: (try? c.decodeIfPresent(Int.self, forKey: .calibratedGuesses)) ?? 0,
                overconfidentErrors: (try? c.decodeIfPresent(Int.self, forKey: .overconfidentErrors)) ?? 0
            )
        }
    }

    struct DailyLogRecord: Codable, Equatable, Sendable {
        let dateKey: String
        let wordsReviewed: Int
        let wordsLearned: Int
        let xpEarned: Int
        let roundsCompleted: Int
        let studySeconds: Int
        let correctReviews: Int
    }

    struct PlacementRecord: Codable, Equatable, Sendable {
        let cefrLevel: String
        let ceilingFreq: Int
        let baselineWords: Int
    }

    struct DiagnosticReportBackup: Codable, Equatable, Sendable {
        let grammarLevel: String
        let vocabLevel: String
        let listeningLevel: String?
        let ieltsHigh: Bool
        let testedOutGrammarUnitIds: [String]
        let weakGrammarUnitIds: [String]
        let vocabFloorRank: Int
    }

    struct Payload: Codable, Equatable, Sendable {
        let version: Int
        let exportedAt: Int64
        let favorites: [Record]
        let flashcards: [FlashcardRecord]?
        let dailyLogs: [DailyLogRecord]?
        let placement: PlacementRecord?
    }

    struct FullBackupData: Equatable, Sendable {
        let favorites: [Record]
        let flashcards: [FlashcardRecord]
        let dailyLogs: [DailyLogRecord]
        let placement: PlacementRecord?
    }

    struct ProfileSettingsBackup: Codable, Equatable, Sendable {
        var studyMode: String = DictionaryMode.tjEn.rawValue
        var dailyGoal: Int = 10
        var placementLevel: String? = nil
        var placementCeilingFreq: Int = 100
        var placementBaselineWords: Int = 0
        var diagnosticPlacement: DiagnosticReportBackup? = nil
        var practiceReports: [String: Data]? = nil

        init(
            studyMode: String = DictionaryMode.tjEn.rawValue,
            dailyGoal: Int = 10,
            placementLevel: String? = nil,
            placementCeilingFreq: Int = 100,
            placementBaselineWords: Int = 0,
            diagnosticPlacement: DiagnosticReportBackup? = nil
        ) {
            self.studyMode = studyMode
            self.dailyGoal = dailyGoal
            self.placementLevel = placementLevel
            self.placementCeilingFreq = placementCeilingFreq
            self.placementBaselineWords = placementBaselineWords
            self.diagnosticPlacement = diagnosticPlacement
        }
    }

    struct AppMetaRecord: Codable, Equatable, Sendable {
        let platform: String
        let version: String
    }

    /// Cross-platform weekly challenge record inside `ProfileBackup v1` (WEEKLY_CHALLENGES.md §7).
    /// Wire keys are exactly the spec's JSON names; absent fields decode to defaults so old
    /// backups keep importing.
    struct WeeklyChallengeRecordBackup: Codable, Equatable, Sendable {
        let weekKey: String
        let bestScore: Int
        let bestAccuracy: Int
        let attempts: Int
        let bestStreakDays: Int
        let bestWeeklyXp: Int
        /// Milliseconds since 1970-01-01 (matches the cross-platform backup format).
        let lastPlayedAt: Int64
        let sprintXpClaimed: Bool
        let explorerXpClaimed: Bool
        let habitXpClaimed: Bool
        let shieldGranted: Bool

        init(
            weekKey: String,
            bestScore: Int = 0,
            bestAccuracy: Int = 0,
            attempts: Int = 0,
            bestStreakDays: Int = 0,
            bestWeeklyXp: Int = 0,
            lastPlayedAt: Int64 = 0,
            sprintXpClaimed: Bool = false,
            explorerXpClaimed: Bool = false,
            habitXpClaimed: Bool = false,
            shieldGranted: Bool = false
        ) {
            self.weekKey = weekKey
            self.bestScore = bestScore
            self.bestAccuracy = bestAccuracy
            self.attempts = attempts
            self.bestStreakDays = bestStreakDays
            self.bestWeeklyXp = bestWeeklyXp
            self.lastPlayedAt = lastPlayedAt
            self.sprintXpClaimed = sprintXpClaimed
            self.explorerXpClaimed = explorerXpClaimed
            self.habitXpClaimed = habitXpClaimed
            self.shieldGranted = shieldGranted
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                weekKey: (try? c.decodeIfPresent(String.self, forKey: .weekKey)) ?? "",
                bestScore: (try? c.decodeIfPresent(Int.self, forKey: .bestScore)) ?? 0,
                bestAccuracy: (try? c.decodeIfPresent(Int.self, forKey: .bestAccuracy)) ?? 0,
                attempts: (try? c.decodeIfPresent(Int.self, forKey: .attempts)) ?? 0,
                bestStreakDays: (try? c.decodeIfPresent(Int.self, forKey: .bestStreakDays)) ?? 0,
                bestWeeklyXp: (try? c.decodeIfPresent(Int.self, forKey: .bestWeeklyXp)) ?? 0,
                lastPlayedAt: (try? c.decodeIfPresent(Int64.self, forKey: .lastPlayedAt)) ?? 0,
                sprintXpClaimed: (try? c.decodeIfPresent(Bool.self, forKey: .sprintXpClaimed)) ?? false,
                explorerXpClaimed: (try? c.decodeIfPresent(Bool.self, forKey: .explorerXpClaimed)) ?? false,
                habitXpClaimed: (try? c.decodeIfPresent(Bool.self, forKey: .habitXpClaimed)) ?? false,
                shieldGranted: (try? c.decodeIfPresent(Bool.self, forKey: .shieldGranted)) ?? false
            )
        }
    }

    struct ProfileEntryBackup: Codable, Equatable, Sendable {
        let profile: LearnerProfile
        let settings: ProfileSettingsBackup
        let favorites: [Record]
        let flashcards: [FlashcardRecord]
        let dailyLogs: [DailyLogRecord]
        /// Optional on the wire: backups written before Weekly Challenges decode to `[]`.
        let weeklyChallenges: [WeeklyChallengeRecordBackup]
        /// Deletion tombstones for removed favorites so two-device merges do not resurrect deletions.
        let deletedFavoriteIds: [Int64]
        let grammarTopicProgress: [GrammarTopicProgressBackup]
        let grammarTestAttempts: [GrammarTestAttemptBackup]

        enum CodingKeys: String, CodingKey {
            case profile
            case settings
            case favorites
            case progress
            case flashcards
            case dailyLogs
            case weeklyChallenges
            case deletedFavoriteIds
            case grammarTopicProgress
            case grammarTestAttempts
        }

        init(
            profile: LearnerProfile,
            settings: ProfileSettingsBackup,
            favorites: [Record],
            flashcards: [FlashcardRecord],
            dailyLogs: [DailyLogRecord],
            weeklyChallenges: [WeeklyChallengeRecordBackup] = [],
            deletedFavoriteIds: [Int64] = [],
            grammarTopicProgress: [GrammarTopicProgressBackup] = [],
            grammarTestAttempts: [GrammarTestAttemptBackup] = []
        ) {
            self.profile = profile
            self.settings = settings
            self.favorites = favorites
            self.flashcards = flashcards
            self.dailyLogs = dailyLogs
            self.weeklyChallenges = weeklyChallenges
            self.deletedFavoriteIds = deletedFavoriteIds
            self.grammarTopicProgress = grammarTopicProgress
            self.grammarTestAttempts = grammarTestAttempts
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.profile = (try? c.decode(LearnerProfile.self, forKey: .profile)) ?? LearnerProfile.defaultProfile()
            self.settings = (try? c.decode(ProfileSettingsBackup.self, forKey: .settings))
                ?? ProfileSettingsBackup(dailyGoal: self.profile.kind.defaultDailyGoal)
            self.favorites = ((try? c.decode([Record].self, forKey: .favorites)) ?? [])
                .filter { !$0.lang.isEmpty && !$0.headword.isEmpty }
            let cards = (try? c.decode([FlashcardRecord].self, forKey: .progress))
                ?? (try? c.decode([FlashcardRecord].self, forKey: .flashcards))
                ?? []
            self.flashcards = cards.filter { !$0.lang.isEmpty && !$0.headword.isEmpty }
            self.dailyLogs = ((try? c.decode([DailyLogRecord].self, forKey: .dailyLogs)) ?? [])
                .filter { !$0.dateKey.isEmpty }
            self.weeklyChallenges =
                ((try? c.decodeIfPresent([WeeklyChallengeRecordBackup].self, forKey: .weeklyChallenges)) ?? [])
                .filter { !$0.weekKey.isEmpty }
            self.deletedFavoriteIds =
                (try? c.decodeIfPresent([Int64].self, forKey: .deletedFavoriteIds)) ?? []
            self.grammarTopicProgress =
                ((try? c.decodeIfPresent([GrammarTopicProgressBackup].self, forKey: .grammarTopicProgress)) ?? [])
                .filter { !$0.topicId.isEmpty }
            self.grammarTestAttempts =
                ((try? c.decodeIfPresent([GrammarTestAttemptBackup].self, forKey: .grammarTestAttempts)) ?? [])
                .filter { !$0.id.isEmpty }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(profile, forKey: .profile)
            try c.encode(settings, forKey: .settings)
            try c.encode(favorites, forKey: .favorites)
            try c.encode(flashcards, forKey: .progress)
            try c.encode(dailyLogs, forKey: .dailyLogs)
            try c.encode(weeklyChallenges, forKey: .weeklyChallenges)
            try c.encode(deletedFavoriteIds, forKey: .deletedFavoriteIds)
            try c.encode(grammarTopicProgress, forKey: .grammarTopicProgress)
            try c.encode(grammarTestAttempts, forKey: .grammarTestAttempts)
        }
    }

    struct GrammarTopicProgressBackup: Codable, Equatable, Sendable {
        let topicId: String
        let unitId: String
        let levelId: String
        let lessonStageMask: Int
        let bestScorePct: Int
        let passed: Bool
        let testedOut: Bool
        let receptiveMastery: Double
        let productiveMastery: Double
        let stabilityDays: Double
        let difficulty: Double
        let repetitions: Int
        let lapses: Int
        let lastReviewedAtMs: Int64?
        let nextReviewAtMs: Int64
        let weakTargetsJson: String
        let updatedAtMs: Int64
    }

    struct GrammarTestAttemptBackup: Codable, Equatable, Sendable {
        let id: String
        let scope: String
        let targetId: String
        let scorePct: Int
        let correctCount: Int
        let totalCount: Int
        let passed: Bool
        let missedTargetsJson: String
        let createdAtMs: Int64
    }

    struct MultiProfilePayload: Codable, Equatable, Sendable {
        let format: String
        let version: Int
        let exportedAt: Int64
        let activeProfileId: String?
        let app: AppMetaRecord?
        let profiles: [ProfileEntryBackup]
    }

    /// A necessary (not sufficient) lower bound for the existing strict JSON
    /// export checker. Count row syntax/scalar minima first, then disjoint
    /// emitted string content and selected non-row scalars. Do not normalize,
    /// truncate or build escaped copies of learner strings. The final checker
    /// still owns the exact encoded size and structural limits.
    private static func admitProfileEncoding(
        profiles: [ProfileEntryBackup], activeProfileId: String,
        platform: String, appVersion: String
    ) throws {
        var rows = FavoritesBackupImportPreflight.ProfileExportRowBudget()
        for entry in profiles {
            guard rows.consume(entry.favorites.count, of: .favorite),
                  rows.consume(entry.flashcards.count, of: .flashcard),
                  rows.consume(entry.dailyLogs.count, of: .dailyLog),
                  rows.consume(entry.weeklyChallenges.count, of: .weeklyChallenge),
                  rows.consume(entry.grammarTopicProgress.count, of: .grammarTopic),
                  rows.consume(entry.grammarTestAttempts.count, of: .grammarAttempt)
            else { throw CocoaError(.fileWriteUnknown) }
        }

        var remaining = rows.remainingBytes
        func take(_ bytes: Int) throws {
            guard bytes >= 0, bytes <= remaining else { throw CocoaError(.fileWriteUnknown) }
            remaining -= bytes
        }

        func takeString(_ value: String, rowValue: Bool = false) throws {
            // The row minimum already includes one byte for each mandatory
            // value; its first quote accounts for that byte. JSON strings
            // also have a closing quote and never encode their UTF-8 content
            // in fewer bytes. Non-row fields have neither quote budgeted.
            try take(rowValue ? 1 : 2)
            // Inspect at most the remaining budget plus one byte, without
            // allocating a UTF-8 buffer, to reject even a very large input.
            try take(value.utf8.prefix(remaining + 1).count)
        }

        try takeString(profileBackupFormat)
        try takeString(activeProfileId)
        try takeString(platform)
        try takeString(appVersion)

        for entry in profiles {
            let profile = entry.profile
            try takeString(profile.id)
            try takeString(profile.name)
            try takeString(profile.avatar)
            try takeString(profile.colorHex)
            try takeString(profile.kind.rawValue)

            let settings = entry.settings
            try takeString(settings.studyMode)
            if let level = settings.placementLevel { try takeString(level) }
            if let report = settings.diagnosticPlacement {
                try takeString(report.grammarLevel)
                try takeString(report.vocabLevel)
                if let level = report.listeningLevel { try takeString(level) }
                for value in report.testedOutGrammarUnitIds { try takeString(value) }
                for value in report.weakGrammarUnitIds { try takeString(value) }
            }
            if let reports = settings.practiceReports {
                for (key, value) in reports {
                    try takeString(key)
                    // JSONEncoder's default Data strategy is base64; compute
                    // only the encoded character count, safely bounded before
                    // the multiplication. Do not allocate the base64 string.
                    guard value.count <= remaining else { throw CocoaError(.fileWriteUnknown) }
                    try take(2)
                    try take(((value.count + 2) / 3) * 4)
                }
            }

            for favorite in entry.favorites {
                try takeString(favorite.lang, rowValue: true)
                try takeString(favorite.headword, rowValue: true)
                try takeString(favorite.preview, rowValue: true)
            }
            for card in entry.flashcards {
                try takeString(card.lang, rowValue: true)
                try takeString(card.headword, rowValue: true)
                try takeString(card.preview, rowValue: true)
                try takeString(card.vocabState, rowValue: true)
            }
            for log in entry.dailyLogs { try takeString(log.dateKey, rowValue: true) }
            for challenge in entry.weeklyChallenges { try takeString(challenge.weekKey, rowValue: true) }
            // This array is not part of the row budget. Every emitted integer
            // takes at least one ASCII digit; ignore separators and signs.
            try take(entry.deletedFavoriteIds.count)
            for topic in entry.grammarTopicProgress {
                try takeString(topic.topicId, rowValue: true)
                try takeString(topic.unitId, rowValue: true)
                try takeString(topic.levelId, rowValue: true)
                try takeString(topic.weakTargetsJson, rowValue: true)
            }
            for attempt in entry.grammarTestAttempts {
                try takeString(attempt.id, rowValue: true)
                try takeString(attempt.scope, rowValue: true)
                try takeString(attempt.targetId, rowValue: true)
                try takeString(attempt.missedTargetsJson, rowValue: true)
            }
        }
    }

    static func encodeProfiles(
        profiles: [ProfileEntryBackup],
        activeProfileId: String,
        platform: String = "ios",
        appVersion: String = "1.0",
        exportedAt: Date = .now
    ) throws -> Data {
        try admitProfileEncoding(profiles: profiles, activeProfileId: activeProfileId,
                                 platform: platform, appVersion: appVersion)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(
            MultiProfilePayload(
                format: profileBackupFormat,
                version: profileBackupVersion,
                exportedAt: Int64(exportedAt.timeIntervalSince1970 * 1000),
                activeProfileId: activeProfileId,
                app: AppMetaRecord(platform: platform, version: appVersion),
                profiles: profiles
            )
        )
    }

    static func decodeProfiles(from data: Data) throws -> MultiProfilePayload {
        let decoder = JSONDecoder()
        if let multi = try? decoder.decode(MultiProfilePayload.self, from: data), !multi.profiles.isEmpty {
            let resolvedActive = multi.activeProfileId.flatMap { id in
                multi.profiles.contains(where: { $0.profile.id == id }) ? id : nil
            } ?? multi.profiles.first?.profile.id ?? LearnerProfile.defaultProfileId
            return MultiProfilePayload(
                format: multi.format,
                version: multi.version,
                exportedAt: multi.exportedAt,
                activeProfileId: resolvedActive,
                app: multi.app,
                profiles: multi.profiles
            )
        }
        // Fallback: legacy single-profile backup (v1 or v2)
        let legacy = try decodeFull(from: data)
        let defProfile = LearnerProfile.defaultProfile()
        let settings = ProfileSettingsBackup(
            studyMode: DictionaryMode.tjEn.rawValue,
            dailyGoal: 10,
            placementLevel: legacy.placement?.cefrLevel,
            placementCeilingFreq: legacy.placement?.ceilingFreq ?? 100,
            placementBaselineWords: legacy.placement?.baselineWords ?? 0
        )
        return MultiProfilePayload(
            format: profileBackupFormat,
            version: profileBackupVersion,
            exportedAt: Int64(Date().timeIntervalSince1970 * 1000),
            activeProfileId: defProfile.id,
            app: nil,
            profiles: [
                ProfileEntryBackup(
                    profile: defProfile,
                    settings: settings,
                    favorites: legacy.favorites,
                    flashcards: legacy.flashcards,
                    dailyLogs: legacy.dailyLogs
                )
            ]
        )
    }

    static func encode(_ items: [FavoriteItem], exportedAt: Date = .now) throws -> Data {
        let records = items.map { item in
            Record(
                entryId: item.entryId,
                lang: item.lang,
                headword: item.headword,
                preview: item.preview,
                addedAt: Int64(item.addedAt.timeIntervalSince1970 * 1000)
            )
        }
        return try encodeRecords(records, exportedAtMs: Int64(exportedAt.timeIntervalSince1970 * 1000))
    }

    static func encodeFull(
        favorites: [FavoriteItem],
        flashcards: [FlashcardProgress],
        dailyLogs: [DailyStudyLog],
        placement: PlacementRecord?,
        exportedAt: Date = .now
    ) throws -> Data {
        let favRecords = favorites.map { item in
            Record(
                entryId: item.entryId,
                lang: item.lang,
                headword: item.headword,
                preview: item.preview,
                addedAt: Int64(item.addedAt.timeIntervalSince1970 * 1000)
            )
        }
        let cardRecords = flashcards.map { item in
            FlashcardRecord(
                entryId: item.entryId,
                lang: item.lang,
                headword: item.headword,
                preview: item.preview,
                repetitions: item.repetitions,
                intervalDays: item.intervalDays,
                easeFactor: item.easeFactor,
                nextReviewAt: Int64(item.nextReviewAt.timeIntervalSince1970 * 1000),
                masteryStage: item.masteryStage,
                stabilityDays: item.stabilityDays,
                lapses: item.lapses,
                lastReviewedAt: item.lastReviewedAt.map { Int64($0.timeIntervalSince1970 * 1000) },
                isKnownSkipped: item.isKnownSkipped
            )
        }
        let logRecords = dailyLogs.map { item in
            DailyLogRecord(
                dateKey: item.dateKey,
                wordsReviewed: item.wordsReviewed,
                wordsLearned: item.wordsLearned,
                xpEarned: item.xpEarned,
                roundsCompleted: item.roundsCompleted,
                studySeconds: item.studySeconds,
                correctReviews: item.correctReviews
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(
            Payload(
                version: currentVersion,
                exportedAt: Int64(exportedAt.timeIntervalSince1970 * 1000),
                favorites: favRecords,
                flashcards: cardRecords,
                dailyLogs: logRecords,
                placement: placement
            )
        )
    }

    static func encodeRecords(_ records: [Record], exportedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(
            Payload(version: 1, exportedAt: exportedAtMs, favorites: records, flashcards: nil, dailyLogs: nil, placement: nil)
        )
    }

    static func decodeRecords(from data: Data) throws -> [Record] {
        try decodeFull(from: data).favorites
    }

    static func decodeFull(from data: Data) throws -> FullBackupData {
        let decoder = JSONDecoder()
        if let multi = try? decoder.decode(MultiProfilePayload.self, from: data), !multi.profiles.isEmpty {
            let entry = multi.profiles.first(where: { $0.profile.id == multi.activeProfileId }) ?? multi.profiles[0]
            let placement = entry.settings.placementLevel.map {
                PlacementRecord(cefrLevel: $0, ceilingFreq: entry.settings.placementCeilingFreq, baselineWords: entry.settings.placementBaselineWords)
            }
            return FullBackupData(
                favorites: entry.favorites,
                flashcards: entry.flashcards,
                dailyLogs: entry.dailyLogs,
                placement: placement
            )
        }
        if let payload = try? decoder.decode(Payload.self, from: data) {
            return FullBackupData(
                favorites: payload.favorites.filter { !$0.lang.isEmpty && !$0.headword.isEmpty },
                flashcards: (payload.flashcards ?? []).filter { !$0.lang.isEmpty && !$0.headword.isEmpty },
                dailyLogs: (payload.dailyLogs ?? []).filter { !$0.dateKey.isEmpty },
                placement: payload.placement
            )
        }
        let rawList = try decoder.decode([Record].self, from: data)
        return FullBackupData(
            favorites: rawList.filter { !$0.lang.isEmpty && !$0.headword.isEmpty },
            flashcards: [],
            dailyLogs: [],
            placement: nil
        )
    }
}

struct FavoritesBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
