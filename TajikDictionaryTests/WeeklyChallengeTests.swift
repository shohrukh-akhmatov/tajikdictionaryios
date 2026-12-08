import XCTest
@testable import TajikDictionary

/// Golden tests for `WEEKLY_CHALLENGES.md` v1. Every assertion reads the shared cross-platform
/// vectors in `shared/spec/weekly_challenge_vectors.json`, so Android and iOS are checked against
/// the same contract.
final class WeeklyChallengeTests: XCTestCase {

    // MARK: - Vector loading

    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func loadVectors() throws -> [String: Any] {
        let url = Self.repoRootURL.appendingPathComponent("shared/spec/weekly_challenge_vectors.json")
        let data = try Data(contentsOf: url)
        let root = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any],
            "Unreadable weekly challenge vectors"
        )
        return root
    }

    private func rows(_ root: [String: Any], _ key: String) throws -> [[String: Any]] {
        try XCTUnwrap(root[key] as? [[String: Any]], "Missing vector array \(key)")
    }

    private func hex(_ value: UInt64) -> String {
        String(format: "%016llX", value)
    }

    private func mode(named raw: String) -> ChallengeCodeMode {
        switch raw {
        case "tjRu": return .tjRu
        case "tjEn": return .tjEn
        case "kidTjRu": return .kidTjRu
        case "kidTjEn": return .kidTjEn
        default:
            XCTFail("Unknown mode \(raw)")
            return .tjRu
        }
    }

    private func codeData(from vector: [String: Any]) throws -> ChallengeCodeData {
        ChallengeCodeData(
            weekIndex: try XCTUnwrap(vector["weekIndex"] as? Int),
            mode: mode(named: try XCTUnwrap(vector["mode"] as? String)),
            platform: (vector["platform"] as? String) == "android" ? .android : .ios,
            score: try XCTUnwrap(vector["score"] as? Int),
            accuracy: try XCTUnwrap(vector["accuracy"] as? Int),
            streakDays: try XCTUnwrap(vector["streak"] as? Int),
            avatarIndex: try XCTUnwrap(vector["avatar"] as? Int),
            weeklyXp: try XCTUnwrap(vector["weeklyXp"] as? Int),
            senderTag: try XCTUnwrap(vector["senderTag"] as? Int),
            name: try XCTUnwrap(vector["name"] as? String)
        )
    }

    // MARK: - Week keys and themes (§1)

    func testWeekVectors() throws {
        let root = try loadVectors()
        let weeks = try rows(root, "weeks")
        XCTAssertEqual(weeks.count, 10)
        for week in weeks {
            let year = try XCTUnwrap(week["y"] as? Int)
            let month = try XCTUnwrap(week["m"] as? Int)
            let day = try XCTUnwrap(week["d"] as? Int)
            let expectedKey = try XCTUnwrap(week["weekKey"] as? String)
            let expectedIndex = try XCTUnwrap(week["weekIndex"] as? Int)
            let info = WeeklyChallengeEngine.weekInfo(year: year, month: month, day: day)
            XCTAssertEqual(info.key, expectedKey, "week key for \(year)-\(month)-\(day)")
            XCTAssertEqual(info.index, expectedIndex, "week index for \(year)-\(month)-\(day)")
            if let themeIndex = week["themeIndex"] as? Int {
                XCTAssertEqual(info.theme, WeeklyTheme.fromThemeIndex(themeIndex))
                XCTAssertEqual(
                    WeekThemeIndex.index(of: info.theme),
                    themeIndex,
                    "theme index for \(expectedKey)"
                )
            } else {
                // Negative global indices keep rotating (floorMod): 2025-12-28 → adjectives.
                XCTAssertEqual(info.index, -1)
                XCTAssertEqual(info.theme, WeeklyTheme.fromThemeIndex(-1))
            }
        }
    }

    func testThemeVectorsAndTopicMapping() throws {
        let root = try loadVectors()
        let themes = try XCTUnwrap(root["themes"] as? [String])
        XCTAssertEqual(themes.count, WeeklyTheme.allCases.count)
        XCTAssertEqual(themes.count, 12)
        for (index, topic) in themes.enumerated() {
            let theme = WeeklyTheme.fromThemeIndex(index)
            XCTAssertEqual(theme.topic, index == 0 ? nil : topic)
            XCTAssertEqual(WeeklyTheme.fromTopic(theme.topic), theme)
            XCTAssertEqual(WeeklyTheme.fromTopic(topic), theme)
        }
        XCTAssertEqual(WeeklyTheme.fromThemeIndex(-1), .adjectives)
        XCTAssertEqual(WeeklyTheme.fromThemeIndex(12), .core)
        XCTAssertEqual(WeeklyTheme.fromTopic(nil), .core)
        XCTAssertEqual(WeeklyTheme.fromTopic("Core Survival Mix"), .core)
        XCTAssertEqual(WeeklyTheme.fromTopic("food"), .food)
        XCTAssertEqual(WeeklyTheme.fromTopic("not-a-topic"), .core)
    }

    func testDateKeyAndCalendarHelpers() throws {
        XCTAssertEqual(WeeklyChallengeEngine.week(forDateKey: "2026-12-07")?.key, "2026-W50")
        XCTAssertEqual(WeeklyChallengeEngine.week(forDateKey: "2026-01-01")?.key, "2026-W01")
        XCTAssertNil(WeeklyChallengeEngine.week(forDateKey: "not-a-date"))
        XCTAssertNil(WeeklyChallengeEngine.week(forDateKey: "2026-13-01"))
        XCTAssertNil(WeeklyChallengeEngine.week(forDateKey: "2026-12"))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 5 * 3600))
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 7)))
        XCTAssertEqual(WeeklyChallengeEngine.week(for: date, calendar: calendar).key, "2026-W50")
    }

    // MARK: - Hash / PRNG / seeds (§2.3)

    func testFnv1a64Vectors() throws {
        let vectors = try rows(try loadVectors(), "fnv1a64")
        XCTAssertEqual(vectors.count, 5)
        for vector in vectors {
            let input = try XCTUnwrap(vector["input"] as? String)
            let expected = try XCTUnwrap(vector["hashHex"] as? String)
            XCTAssertEqual(hex(WeeklyChallengeEngine.fnv1a64(input)), expected, "FNV-1a-64 for \(input)")
        }
    }

    func testSplitMix64Vectors() throws {
        let vectors = try rows(try loadVectors(), "splitmix64")
        XCTAssertEqual(vectors.count, 3)
        for vector in vectors {
            let seedText = try XCTUnwrap(vector["seedHex"] as? String)
            let seed = try XCTUnwrap(UInt64(seedText, radix: 16))
            let expected = try XCTUnwrap(vector["outputsHex"] as? [String])
            let prng = SplitMix64(seed: seed)
            for (index, hexValue) in expected.enumerated() {
                XCTAssertEqual(hex(prng.next()), hexValue, "SplitMix64[\(index)] seed \(seedText)")
            }
        }
    }

    func testDeckSeedVectors() throws {
        let vectors = try rows(try loadVectors(), "deckSeeds")
        XCTAssertEqual(vectors.count, 4)
        for vector in vectors {
            let seed = WeeklyChallengeEngine.deckSeed(
                weekKey: try XCTUnwrap(vector["weekKey"] as? String),
                partner: try XCTUnwrap(vector["partner"] as? String),
                isKid: try XCTUnwrap(vector["isKid"] as? Bool)
            )
            XCTAssertEqual(hex(seed), try XCTUnwrap(vector["seedHex"] as? String))
        }
    }

    // MARK: - Deck selection (§2.4)

    func testDeckSelectionFixtures() throws {
        let fixtures = try rows(try loadVectors(), "deckFixtures")
        XCTAssertEqual(fixtures.count, 3)
        for (index, fixture) in fixtures.enumerated() {
            let pool = try (fixture["pool"] as? [[String: Any]] ?? []).map { row -> WeeklyDeckCandidate in
                WeeklyDeckCandidate(
                    id: Int64(try XCTUnwrap(row["id"] as? Int)),
                    rank: try XCTUnwrap(row["rank"] as? Int)
                )
            }
            let expected = ((fixture["expectedIds"] as? [Int]) ?? []).map(Int64.init)
            let actual = WeeklyChallengeEngine.selectDeck(
                pool: pool,
                weekKey: try XCTUnwrap(fixture["weekKey"] as? String),
                partner: try XCTUnwrap(fixture["partner"] as? String),
                isKid: try XCTUnwrap(fixture["isKid"] as? Bool)
            )
            XCTAssertEqual(actual, expected, "deck fixture \(index)")
        }
    }

    /// Golden decks against the real bundled curriculum database (pool from spec §2.1 SQL).
    func testRealDeckSelectionVectors() async throws {
        let root = try loadVectors()
        let decks = try rows(root, "realDecks")
        XCTAssertEqual(decks.count, 10)
        let databaseURL = Self.repoRootURL.appendingPathComponent("shared/dist/dictionary.sqlite")
        let repository = try DictionaryRepository(databaseURL: databaseURL)

        for deck in decks {
            let partner = try XCTUnwrap(deck["partner"] as? String)
            let mode: DictionaryMode = partner == "ru" ? .tjRu : .tjEn
            let themeName = try XCTUnwrap(deck["theme"] as? String)
            let theme: String? = themeName == "Core Survival Mix" ? nil : themeName
            let weekKey = try XCTUnwrap(deck["weekKey"] as? String)
            let isKid = try XCTUnwrap(deck["isKid"] as? Bool)
            let poolSize = try XCTUnwrap(deck["poolSize"] as? Int)
            let expectedIds = ((deck["expectedIds"] as? [Int]) ?? []).map(Int64.init)

            let pool = try await repository.weeklyChallengePool(theme: theme, mode: mode)
            XCTAssertEqual(pool.count, poolSize, "pool size for \(weekKey) theme \(themeName)")
            XCTAssertEqual(pool.map(\.id), pool.sorted { $0.id < $1.id }.map(\.id), "pool must be id-ascending")

            let actual = WeeklyChallengeEngine.selectDeck(
                pool: pool, weekKey: weekKey, partner: partner, isKid: isKid
            )
            XCTAssertEqual(actual, expectedIds, "real deck \(weekKey) partner \(partner) kid=\(isKid)")
        }
    }

    // MARK: - Scoring (§3)

    func testScoringVectors() throws {
        let vectors = try rows(try loadVectors(), "scoring")
        XCTAssertEqual(vectors.count, 7)
        for vector in vectors {
            let name = try XCTUnwrap(vector["name"] as? String)
            let resultRows = try XCTUnwrap(vector["results"] as? [[String: Any]])
            let results = try resultRows.map { row -> WeeklyWordResult in
                let kind = try XCTUnwrap(row["kind"] as? String)
                let outcome: WeeklyOutcome
                switch kind {
                case "exact": outcome = .exact
                case "nearMiss": outcome = .nearMiss
                case "wrong": outcome = .wrong
                default:
                    XCTFail("Unknown outcome \(kind)")
                    outcome = .wrong
                }
                return WeeklyWordResult(
                    outcome: outcome,
                    elapsedMs: try XCTUnwrap(row["elapsedMs"] as? Int)
                )
            }
            let score = WeeklyChallengeEngine.scoreWords(
                results,
                isKid: try XCTUnwrap(vector["isKid"] as? Bool)
            )
            XCTAssertEqual(score.score, try XCTUnwrap(vector["score"] as? Int), "\(name).score")
            XCTAssertEqual(score.accuracy, try XCTUnwrap(vector["accuracy"] as? Int), "\(name).accuracy")
            XCTAssertEqual(
                score.medal.rawValue,
                try XCTUnwrap(vector["medal"] as? String),
                "\(name).medal"
            )
            XCTAssertEqual(score.wordPoints, try XCTUnwrap(vector["wordPoints"] as? [Int]), "\(name).wordPoints")
            XCTAssertEqual(score.rawTotal, try XCTUnwrap(vector["rawTotal"] as? Int), "\(name).rawTotal")
        }
    }

    // MARK: - Round items: choices and tiles (§5)

    func testRoundItemChoicesAndTilesVectors() throws {
        let vectors = try rows(try loadVectors(), "roundItems")
        XCTAssertEqual(vectors.count, 6)
        for vector in vectors {
            let cardId = Int64(try XCTUnwrap(vector["cardId"] as? Int))
            let label = vector["name"] as? String ?? "card \(cardId)"
            let weekKey = try XCTUnwrap(vector["weekKey"] as? String)
            let target = try XCTUnwrap(vector["target"] as? String)
            let pos = (vector["pos"] as? String).flatMap(PartOfSpeech.init(rawValue:))
            let frequency = try XCTUnwrap(vector["frequency"] as? Int)
            let fallback = try XCTUnwrap(vector["fallback"] as? [String])
            let builtIn = try XCTUnwrap(vector["builtIn"] as? [String])
            let expectedChoices = try XCTUnwrap(vector["choices"] as? [String])
            let expectedTiles = try XCTUnwrap(vector["tiles"] as? [String])

            let pool = try (vector["pool"] as? [[String: Any]] ?? []).map { row -> WordCardCandidate in
                let rowTarget = try XCTUnwrap(row["target"] as? String)
                return WordCardCandidate(
                    entryId: Int64(try XCTUnwrap(row["id"] as? Int)),
                    language: .tajik,
                    headword: rowTarget,
                    preview: rowTarget,
                    pos: (row["pos"] as? String).flatMap(PartOfSpeech.init(rawValue:)),
                    frequency: try XCTUnwrap(row["frequency"] as? Int),
                    topic: nil,
                    exampleTg: nil,
                    examplePartner: nil
                )
            }

            let tiles = WeeklyChallengeEngine.deterministicTiles(
                target: target, weekKey: weekKey, cardId: cardId
            )
            XCTAssertEqual(tiles, expectedTiles, "tiles for \(label)")

            let choices = WeeklyChallengeEngine.deterministicChoices(
                cardId: cardId,
                cardPos: pos?.rawValue,
                cardFrequency: frequency,
                correctTarget: target,
                pool: pool,
                fallback: fallback,
                builtIn: builtIn
            )
            XCTAssertEqual(choices, expectedChoices, "choices for \(label)")
            XCTAssertEqual(choices.count, 4, "choice count for \(label)")
            XCTAssertEqual(choices[Int(cardId % 4)], target, "correct choice position for \(label)")
        }
    }

    // MARK: - Challenge codes (§6)

    func testChallengeCodeEncodeVectors() throws {
        let vectors = try rows(try loadVectors(), "challengeCodes")
        XCTAssertEqual(vectors.count, 5)
        for vector in vectors {
            let label = try XCTUnwrap(vector["label"] as? String)
            let expected = try XCTUnwrap(vector["code"] as? String)
            let encoded = WeeklyChallengeEngine.encode(try codeData(from: vector))
            XCTAssertEqual(encoded, expected, "encoded code \(label)")
            XCTAssertEqual(encoded.count, try XCTUnwrap(vector["codeLength"] as? Int), "code length \(label)")
        }
    }

    func testChallengeCodeDecodeVectors() throws {
        let vectors = try rows(try loadVectors(), "challengeCodes")
        for vector in vectors {
            let label = try XCTUnwrap(vector["label"] as? String)
            let code = try XCTUnwrap(vector["code"] as? String)
            let expected = try XCTUnwrap(vector["decoded"] as? [String: Any])

            guard case .success(let decoded) = WeeklyChallengeEngine.decode(code) else {
                XCTFail("Failed to decode \(label) (\(code))")
                continue
            }
            XCTAssertEqual(decoded.weekIndex, try XCTUnwrap(expected["weekIndex"] as? Int), "\(label).weekIndex")
            XCTAssertEqual(decoded.mode.rawValue, mode(named: try XCTUnwrap(expected["mode"] as? String)).rawValue, "\(label).mode")
            XCTAssertEqual(
                decoded.platform,
                (expected["platform"] as? String) == "android" ? .android : .ios,
                "\(label).platform"
            )
            XCTAssertEqual(decoded.score, try XCTUnwrap(expected["score"] as? Int), "\(label).score")
            XCTAssertEqual(decoded.accuracy, try XCTUnwrap(expected["accuracy"] as? Int), "\(label).accuracy")
            XCTAssertEqual(decoded.streakDays, try XCTUnwrap(expected["streakDays"] as? Int), "\(label).streak")
            XCTAssertEqual(decoded.avatarIndex, try XCTUnwrap(expected["avatarIndex"] as? Int), "\(label).avatar")
            XCTAssertEqual(decoded.weeklyXp, try XCTUnwrap(expected["weeklyXp"] as? Int), "\(label).xp")
            XCTAssertEqual(decoded.senderTag, try XCTUnwrap(expected["senderTag"] as? Int), "\(label).senderTag")
            XCTAssertEqual(decoded.name, try XCTUnwrap(expected["name"] as? String), "\(label).name")

            // Decoding is case-insensitive and ignores spaces/dashes after the prefix.
            guard case .success(let lowercaseDecoded) = WeeklyChallengeEngine.decode(code.lowercased()) else {
                XCTFail("Lowercase decode failed for \(label)")
                continue
            }
            XCTAssertEqual(lowercaseDecoded, decoded, "lowercase decode \(label)")

            let spaced = "TJ1-" + code.dropFirst(4).replacingOccurrences(of: "-", with: " ")
            XCTAssertEqual(
                WeeklyChallengeEngine.decode(spaced),
                .success(decoded),
                "space-separated decode \(label)"
            )
            // Values must be identical when re-encoded.
            XCTAssertEqual(WeeklyChallengeEngine.encode(decoded), code, "re-encode \(label)")
        }
    }

    func testInvalidChallengeCodesRejected() throws {
        let vectors = try rows(try loadVectors(), "invalidCodes")
        XCTAssertEqual(vectors.count, 4)
        for vector in vectors {
            let name = try XCTUnwrap(vector["name"] as? String)
            let code = try XCTUnwrap(vector["code"] as? String)
            guard case .failure = WeeklyChallengeEngine.decode(code) else {
                XCTFail("Invalid code \(name) was accepted")
                continue
            }
            guard case .failure = WeeklyChallengeEngine.decode("") else {
                XCTFail("Empty code was accepted")
                continue
            }
            guard case .failure = WeeklyChallengeEngine.decode(nil) else {
                XCTFail("Nil code was accepted")
                continue
            }
        }
    }

    func testExtractionVectors() throws {
        let vectors = try rows(try loadVectors(), "extract")
        XCTAssertEqual(vectors.count, 3)
        for vector in vectors {
            let text = try XCTUnwrap(vector["text"] as? String)
            let expected: String? = vector["expected"] is NSNull ? nil : vector["expected"] as? String
            XCTAssertEqual(WeeklyChallengeEngine.extractCode(from: text), expected, "extract \(text)")
        }
    }

    // MARK: - Deterministic round items with a partner language

    func testDeterministicRoundItemsUsesPartnerFallback() throws {
        let russianCard = WordCardCandidate(
            entryId: 500, language: .tajik, headword: "хона", preview: "дом",
            pos: .noun, frequency: 90, topic: nil, exampleTg: nil, examplePartner: nil
        )
        let russianItems = WeeklyChallengeEngine.deterministicRoundItems(
            selected: [russianCard],
            distractorPool: [russianCard],
            progressById: [:],
            weekKey: "2026-W50",
            isKid: false,
            partner: "ru"
        )
        XCTAssertEqual(russianItems.count, 1)
        let russianItem = try XCTUnwrap(russianItems.first)
        XCTAssertEqual(russianItem.choices.count, 4)
        XCTAssertEqual(russianItem.choices[Int(500 % 4)], "дом")
        XCTAssertTrue(russianItem.choices.contains("вода"), "expected Russian fallback, got \(russianItem.choices)")
        XCTAssertTrue(russianItem.choices.contains("книга"))
        XCTAssertFalse(russianItem.choices.contains("water"))
        XCTAssertEqual(
            russianItem.tiles,
            WeeklyChallengeEngine.deterministicTiles(target: "дом", weekKey: "2026-W50", cardId: 500)
        )
        XCTAssertFalse(russianItem.tiles.isEmpty)

        let englishCard = WordCardCandidate(
            entryId: 501, language: .tajik, headword: "хона", preview: "house",
            pos: .noun, frequency: 90, topic: nil, exampleTg: nil, examplePartner: nil
        )
        let englishItems = WeeklyChallengeEngine.deterministicRoundItems(
            selected: [englishCard],
            distractorPool: [englishCard],
            progressById: [:],
            weekKey: "2026-W50",
            isKid: true,
            partner: "en"
        )
        let englishItem = try XCTUnwrap(englishItems.first)
        XCTAssertEqual(englishItem.choices.count, 4)
        XCTAssertEqual(englishItem.choices[Int(501 % 4)], "house")
        XCTAssertTrue(englishItem.choices.contains("water"), "expected English fallback, got \(englishItem.choices)")
        XCTAssertFalse(englishItem.choices.contains("вода"))

        // Default partner is "en" (signature stability for existing callers).
        let defaultItems = WeeklyChallengeEngine.deterministicRoundItems(
            selected: [englishCard],
            distractorPool: [englishCard],
            progressById: [:],
            weekKey: "2026-W50",
            isKid: false
        )
        XCTAssertEqual(defaultItems.first?.choices ?? [], englishItem.choices)
    }
}

// MARK: - Test-only helpers

/// Maps a `WeeklyTheme` to its position in the 12-week rotation.
private enum WeekThemeIndex {
    static func index(of theme: WeeklyTheme) -> Int? {
        WeeklyTheme.allCases.firstIndex(of: theme)
    }
}
