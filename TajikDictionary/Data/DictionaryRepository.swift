import Foundation

/// One raw UTF-8 admission for every dictionary-search entry point, before normalization or SQL.
enum DictionarySearchQueryBudget {
    static let maximumBytes = 4_000

    static func admits(_ query: String) -> Bool {
        query.utf8.prefix(maximumBytes + 1).count <= maximumBytes
    }
}

enum DictionarySearchAdmissionError: Error, Equatable {
    case queryTooLong
}

/// Thread-safe read-only repository over the bundled `dictionary.sqlite`.
actor DictionaryRepository {
    private static let detailChunkSize = 500
    private let db: SQLiteDatabase
    private let favoritePackageURL: URL?
    private let favoritePackageStamp: FavoritePackageFileStamp?
    private var favoritePackageHashAttempted = false
    private var favoritePackageSHA256: String?
    /// True when the bundled database carries the v2 `ipa` / `exam_tag` columns.
    private let hasIpaExamCols: Bool

    init(databaseURL: URL? = Bundle.main.url(forResource: "dictionary", withExtension: "sqlite")) throws {
        guard let url = databaseURL else {
            throw SQLiteError.openFailed("dictionary.sqlite missing from app bundle")
        }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        let bundled = Bundle.main.url(forResource: "dictionary", withExtension: "sqlite")?
            .standardizedFileURL.resolvingSymlinksInPath()
        let bundleRoot = Bundle.main.bundleURL.standardizedFileURL.resolvingSymlinksInPath()
        let isBundled = resolved == bundled && resolved.path.hasPrefix(bundleRoot.path + "/")
        let before = isBundled ? FavoritePackageFileStamp.capture(resolved) : nil
        let database = try SQLiteDatabase(path: url.path)
        self.db = database
        if let before, FavoritePackageFileStamp.capture(resolved) == before,
           let opened = database.openedMainPath,
           URL(fileURLWithPath: opened).standardizedFileURL.resolvingSymlinksInPath() == resolved {
            self.favoritePackageURL = resolved
            self.favoritePackageStamp = before
        } else {
            // The dictionary may remain usable for display; do not qualify identity.
            self.favoritePackageURL = nil
            self.favoritePackageStamp = nil
        }
        let columns = (try? database.query("PRAGMA table_info(entries)") { $0.string(1) }) ?? []
        self.hasIpaExamCols = columns.contains("ipa") && columns.contains("exam_tag")
    }

    private func currentFavoritePackage() -> (URL, FavoritePackageFileStamp)? {
        guard let url = favoritePackageURL, let stamp = favoritePackageStamp,
              FavoritePackageFileStamp.capture(url) == stamp, let opened = db.openedMainPath,
              URL(fileURLWithPath: opened).standardizedFileURL.resolvingSymlinksInPath() == url else {
            favoritePackageHashAttempted = true
            favoritePackageSHA256 = nil
            return nil
        }
        return (url, stamp)
    }

    /// Read-side prerequisite only, not permission to modify a saved row.
    /// Hash actual immutable opened package bytes once on this actor; per-entry
    /// checks use file metadata and strictly typed raw SQL for this entry only.
    func qualifiedFavoriteIdentity(entryID: Int64) throws -> QualifiedFavoriteIdentity? {
        guard FavoriteEntryFingerprint.isValidID(entryID),
              let (url, stamp) = currentFavoritePackage() else { return nil }
        try Task.checkCancellation()
        if !favoritePackageHashAttempted {
            favoritePackageHashAttempted = true
            favoritePackageSHA256 = try stamp.sha256(at: url)
        }
        guard let packageSHA = favoritePackageSHA256, currentFavoritePackage() != nil else { return nil }
        guard let fingerprint = try Self.favoriteRowFingerprint(in: db, entryID: entryID),
              currentFavoritePackage() != nil, favoritePackageSHA256 == packageSHA else { return nil }
        return QualifiedFavoriteIdentity(packageSha256: packageSHA, entryID: entryID,
                                         rowFingerprint: fingerprint)
    }

    /// Read-only exact selection proof for a newly displayed word. The supplied display
    /// values are assertions, never sources of persisted metadata. Only this actor can
    /// combine the admitted immutable package identity with the canonical SQL preview.
    func qualifiedFavoriteSnapshot(entryID: Int64, mode: DictionaryMode, previewTarget: Language,
                                   displayedLang: String, displayedHeadword: String,
                                   displayedPreview: String) throws -> QualifiedFavoriteSnapshotProof? {
        guard let identity = try qualifiedFavoriteIdentity(entryID: entryID),
              let fields = try Self.favoriteSnapshotFields(in: db, entryID: entryID,
                                                          mode: mode, previewTarget: previewTarget),
              fields.matchesDisplayed(lang: displayedLang, headword: displayedHeadword,
                                      preview: displayedPreview),
              currentFavoritePackage() != nil,
              favoritePackageSHA256 == identity.packageSha256 else { return nil }
        try Task.checkCancellation()
        return .init(identity: identity, lang: fields.lang, headword: fields.headword,
                     preview: fields.preview, previewTarget: fields.previewTarget, mode: mode)
    }

    /// This raw fixture reader alone cannot qualify a package. Production first
    /// admits the full immutable row fingerprint and rechecks the package after SQL.
    nonisolated static func favoriteSnapshotFields(in db: SQLiteDatabase, entryID: Int64,
                                                   mode: DictionaryMode,
                                                   previewTarget: Language) throws -> QualifiedFavoriteSnapshotFields? {
        guard FavoriteEntryFingerprint.isValidID(entryID), mode.languages.contains(previewTarget) else { return nil }
        let rows: [QualifiedFavoriteSnapshotFields?] = try db.query(
            """
            SELECT e.id, e.lang, e.headword,
                   \(Self.previewColumn(entry: "e", limit: 4, fixedPartner: true)) AS preview
            FROM entries e WHERE e.id = ?
            """,
            bindings: [.text(previewTarget.rawValue), .int64(entryID)]
        ) { row in
            guard row.exactInt64(0) == entryID, let lang = row.exactText(1),
                  let entryLanguage = Language(rawValue: lang),
                  mode.languages.contains(entryLanguage),
                  entryLanguage != previewTarget,
                  mode.translationTarget(for: entryLanguage) == previewTarget,
                  let headword = row.exactText(2), let preview = row.exactText(3),
                  QualifiedFavoriteSnapshotFields.validRequiredText(headword),
                  QualifiedFavoriteSnapshotFields.validRequiredText(preview) else { return nil }
            return .init(lang: lang, headword: headword, preview: preview, previewTarget: previewTarget.rawValue)
        }
        guard rows.count == 1 else { return nil }
        return rows[0]
    }

    // Uses the same strictly typed queries for production and synthetic SQL fixtures.
    nonisolated static func favoriteRowFingerprint(in db: SQLiteDatabase, entryID: Int64) throws -> String? {
        guard FavoriteEntryFingerprint.isValidID(entryID) else { return nil }
        // Match the cross-platform raw UTF-8 bytes contract, never transcode UTF-16.
        let encoding: [String?] = try db.query("PRAGMA encoding") { $0.exactText(0) }
        guard encoding.count == 1, encoding[0] == "UTF-8" else { return nil }
        let entryRows: [FavoriteEntryFingerprint.Entry?] = try db.query(
            "SELECT id, lang, headword, pos FROM entries WHERE id = ?",
            bindings: [.int64(entryID)]
        ) { row in
            guard let id = row.exactInt64(0), let lang = row.exactText(1), let headword = row.exactText(2),
                  row.isNull(3) || row.exactText(3) != nil else { return nil }
            return .init(id: id, lang: lang, headword: headword, pos: row.exactText(3))
        }
        guard entryRows.count == 1, let entry = entryRows[0], entry.id == entryID else { return nil }
        let relationRows: [FavoriteEntryFingerprint.Relation?] = try db.query(
            """
            SELECT t.id, t.to_id, e.id, e.lang, e.headword, e.pos, t.position, t.note
            FROM translations t LEFT JOIN entries e ON e.id = t.to_id
            WHERE t.from_id = ? ORDER BY t.id ASC
            """,
            bindings: [.int64(entryID)]
        ) { row in
            guard let relationID = row.exactInt64(0), let targetID = row.exactInt64(1),
                  row.exactInt64(2) == targetID, let lang = row.exactText(3),
                  let headword = row.exactText(4), let position = row.exactInt64(6),
                  row.isNull(5) || row.exactText(5) != nil,
                  row.isNull(7) || row.exactText(7) != nil else { return nil }
            return .init(id: relationID, targetID: targetID, lang: lang, headword: headword,
                         pos: row.exactText(5), position: position, note: row.exactText(7))
        }
        let relations = relationRows.compactMap { $0 }
        try Task.checkCancellation()
        guard relations.count == relationRows.count else { return nil }
        return FavoriteEntryFingerprint.make(entry: entry, relations: relations)
    }

    /// Correlated expression resolving a non-Tajik entry alias `e` to its primary Tajik concept entry
    /// (falls back to `e.id`), so quadrilingual examples and cloze cards are shared across language pairs.
    private static func conceptBridge(base: Language) -> String {
        base == .tajik
            ? "e.id"
            : "COALESCE((SELECT t.to_id FROM translations t JOIN entries pe ON pe.id = t.to_id WHERE t.from_id = e.id AND pe.lang = 'tg' ORDER BY t.position ASC LIMIT 1), e.id)"
    }

    private static func exampleColumn(for language: Language) -> String {
        switch language {
        case .russian: return "ex.ru"
        case .uzbek: return "ex.uz"
        case .english: return "ex.en"
        case .tajik: return "ex.tg"
        }
    }

    /// Correlated subquery yielding a short `", "`-joined translation preview for `entry`.
    /// Consumes exactly one `?` binding: the partner language code.
    /// - By default the preview language is the partner for Tajik entries and Tajik for RU/EN entries;
    ///   `fixedPartner` always uses the bound language.
    /// - Translations with the same spelling (homograph targets like two "ташаккур" entries)
    ///   are collapsed so previews never read "ташаккур, раҳмат, ташаккур".
    static func previewColumn(entry alias: String, limit: Int, fixedPartner: Bool = false, baseCode: String = "tg") -> String {
        let langCondition = fixedPartner
            ? "?"
            : "CASE WHEN \(alias).lang = '\(baseCode)' THEN ? ELSE '\(baseCode)' END"
        return """
        (SELECT group_concat(h, ', ') FROM (
            SELECT pe.headword AS h, MIN(pt.position) AS p, MIN(pt.id) AS first_id
            FROM translations pt JOIN entries pe ON pe.id = pt.to_id
            WHERE pt.from_id = \(alias).id AND pe.lang = \(langCondition)
            GROUP BY pe.headword
            ORDER BY p, first_id
            LIMIT \(limit)))
        """
    }

    func search(query rawQuery: String, mode: DictionaryMode, limit: Int = 50) throws -> SearchOutcome {
        guard DictionarySearchQueryBudget.admits(rawQuery) else { throw DictionarySearchAdmissionError.queryTooLong }
        let key = TextNormalizer.searchKey(rawQuery)
        if key.isEmpty { return .empty }

        let rawCandidates = LanguageDetector.candidates(for: rawQuery)
        let candidates: Set<Language> = rawCandidates.contains(.english) ? rawCandidates.union([.uzbek]) : rawCandidates
        let languages = candidates.intersection(mode.languages)
        if languages.isEmpty {
            if mode.languages.contains(.uzbek), UzbekTransliterator.looksCyrillic(rawQuery) {
                let uzLatin = TextNormalizer.searchKey(UzbekTransliterator.toLatin(rawQuery))
                if !uzLatin.isEmpty {
                    let direct = try prefixSearch(key: uzLatin, languages: [.uzbek], mode: mode, limit: limit)
                    if !direct.isEmpty {
                        return SearchOutcome(query: rawQuery, results: direct, searchedLanguages: [.uzbek], suggestedMode: nil, matchType: .direct)
                    }
                }
            }
            let suggestion = DictionaryMode.allCases.first { !candidates.intersection($0.languages).isEmpty }
            return SearchOutcome(query: rawQuery, results: [], searchedLanguages: [], suggestedMode: suggestion)
        }

        let direct = try prefixSearch(key: key, languages: languages, mode: mode, limit: limit)
        let phrasals = try searchPhrasalHits(key: key, languages: languages, limit: limit)
        // Exact expression hits are independent read-only results. Prefix-only
        // expression suggestions do not interrupt the existing ordinary search.
        if phrasals.contains(where: \.isExact) {
            return SearchOutcome(query: rawQuery, results: direct, searchedLanguages: languages,
                suggestedMode: nil, matchType: .direct, phraseHits: phrasals)
        }

        let ordinary = try ordinarySearch(rawQuery: rawQuery, key: key, languages: languages,
            mode: mode, limit: limit, direct: direct)
        guard !phrasals.isEmpty else { return ordinary }
        return SearchOutcome(query: ordinary.query, results: ordinary.results,
            searchedLanguages: ordinary.searchedLanguages, suggestedMode: ordinary.suggestedMode,
            matchType: ordinary.matchType, phrases: ordinary.phrases, phraseHits: phrasals,
            inflectedVerbID: ordinary.inflectedVerbID)
    }

    private func ordinarySearch(rawQuery: String, key: String, languages: Set<Language>,
                                mode: DictionaryMode, limit: Int, direct: [SearchResult]) throws -> SearchOutcome {
        let hasExactDirect = direct.contains { TextNormalizer.searchKey($0.headword) == key }
        // A real "-ied" verb may coexist with an exact adjective (e.g.
        // tried/to try). Probe only the one credible, indexed English root;
        // exact direct rows must not suppress the verified verb sense.
        if limit > 0, languages.contains(.english),
           let root = WordStemmer.englishConsonantIedRoot(
               original: rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)) {
            let verbs = try englishInflectedVerbMatches(root: root, mode: mode, limit: min(limit, 8))
            if let verb = verbs.first {
                let results = Self.mergeInflectedVerbResults(verbs: verbs, direct: direct,
                    key: key, limit: limit)
                let relatedPhrases = hasExactDirect
                    ? (try? phrasesContaining(token: key, languages: languages, mode: mode,
                                               excludingId: nil, limit: 8)) ?? []
                    : []
                return SearchOutcome(query: rawQuery, results: results, searchedLanguages: languages,
                    suggestedMode: nil, matchType: hasExactDirect ? .direct : .stem, phrases: relatedPhrases,
                    inflectedVerbID: verb.id)
            }
        }
        if !direct.isEmpty && hasExactDirect {
            let relatedPhrases = key.contains(" ")
                ? []
                : (try? phrasesContaining(token: key, languages: languages, mode: mode, excludingId: nil, limit: 8)) ?? []

            return SearchOutcome(
                query: rawQuery, results: direct, searchedLanguages: languages,
                suggestedMode: nil, matchType: .direct, phrases: relatedPhrases)
        }

        // Phase D4: multi-word all-tokens phrase match (any token order, izofat & stem tolerant)
        if key.contains(" ") {
            let phraseHits = try allTokensPhraseSearch(key: key, languages: languages, mode: mode, limit: limit)
            if !phraseHits.isEmpty {
                let phraseIds = Set(phraseHits.map(\.id))
                let combined = Array((phraseHits + direct.filter { !phraseIds.contains($0.id) }).prefix(limit))
                return SearchOutcome(
                    query: rawQuery,
                    results: combined,
                    searchedLanguages: languages,
                    suggestedMode: nil,
                    matchType: .direct
                )
            }
        }

        // Phase 1 fallback 1: morphological stem hints (exact lemma match)
        // Also checked when `direct` only had longer prefix hits (e.g. "китобҳо" vs "китобхона").
        let stems = WordStemmer.candidateStems(for: key, languages: languages)
            .filter { !direct.isEmpty ? $0.count >= 3 : true }
        if !stems.isEmpty {
            let stemResults = try exactMatches(keys: stems, languages: languages, mode: mode, limit: limit)
            if !stemResults.isEmpty {
                let stemIds = Set(stemResults.map(\.id))
                let combined = Array((stemResults + direct.filter { !stemIds.contains($0.id) }).prefix(limit))
                return SearchOutcome(
                    query: rawQuery,
                    results: combined,
                    searchedLanguages: languages,
                    suggestedMode: nil,
                    matchType: .stem
                )
            }
        }
        if !direct.isEmpty {
            // If every prefix hit is a much longer word (4+ extra chars) and a 1-edit typo match exists
            // (e.g. "салам" vs prefix "саламандра" when user meant "салом"), surface the close typo match.
            let onlyLongPrefixHits = key.count >= 5 && direct.allSatisfy {
                TextNormalizer.searchKey($0.headword).count >= key.count + 4
            }
            if onlyLongPrefixHits {
                let closeFuzzy = try fuzzySearch(key: key, languages: languages, mode: mode, limit: 20, maxDistanceOverride: 1)
                if !closeFuzzy.isEmpty {
                    let fuzzyIds = Set(closeFuzzy.map(\.id))
                    let combined = Array((closeFuzzy + direct.filter { !fuzzyIds.contains($0.id) }).prefix(limit))
                    return SearchOutcome(
                        query: rawQuery,
                        results: combined,
                        searchedLanguages: languages,
                        suggestedMode: nil,
                        matchType: .fuzzy
                    )
                }
            }
            return SearchOutcome(query: rawQuery, results: direct, searchedLanguages: languages, suggestedMode: nil, matchType: .direct)
        }

        // Phase 1 fallback 2: bounded edit-distance typo tolerance
        if key.count >= 3 {
            let fuzzy = try fuzzySearch(key: key, languages: languages, mode: mode, limit: 20)
            if !fuzzy.isEmpty {
                return SearchOutcome(
                    query: rawQuery,
                    results: fuzzy,
                    searchedLanguages: languages,
                    suggestedMode: nil,
                    matchType: .fuzzy
                )
            }
        }

        // Fallback 3: a phrase that isn't an entry ("добрый день", "good morning") → look up each word.
        let wordResults = try wordByWordSearch(key: key, languages: languages, mode: mode, limit: limit)
        if !wordResults.isEmpty {
            return SearchOutcome(
                query: rawQuery,
                results: wordResults,
                searchedLanguages: languages,
                suggestedMode: nil,
                matchType: .words
            )
        }

        return SearchOutcome(query: rawQuery, results: [], searchedLanguages: languages, suggestedMode: nil)
    }

    private static let englishPhraseStopwords: Set<String> = ["a", "an", "the", "of", "to"]

    /// The expression ID is separate. The existing English link supplies
    /// language membership only; its ID is never returned as phrase identity.
    private func searchPhrasalHits(
        key: String, languages: Set<Language>, limit: Int
    ) throws -> [SearchPhraseHit] {
        func controlFree(_ value: String) -> Bool {
            value.unicodeScalars.allSatisfy { !($0.value < 32 || (127...159).contains($0.value)) }
        }
        guard key.contains(" "), languages.contains(.english), limit > 0,
              (3...256).contains(key.utf8.count), controlFree(key) else { return [] }
        let cap = min(limit, 8)
        let sql = """
        SELECT p.id, p.phrase, p.def_en, p.search_key
        FROM phrasal_expressions p
        JOIN entries e ON e.id = p.base_entry_id AND e.lang = 'en'
        WHERE p.id > 0 AND p.base_entry_id > 0
          AND p.search_key >= ? AND p.search_key < ? || char(65535)
          AND (p.search_key = ? OR length(?) >= 4)
          AND length(p.phrase) BETWEEN 3 AND 256
          AND length(p.def_en) BETWEEN 1 AND 2048
        ORDER BY (p.search_key = ?) DESC, length(p.search_key) ASC, p.search_key ASC, p.id ASC
        LIMIT \(cap)
        """
        let bindings: [SQLiteValue] = [.text(key), .text(key), .text(key), .text(key), .text(key)]
        do {
            let hits: [SearchPhraseHit?] = try db.query(sql, bindings: bindings) { row in
                guard let phraseID = row.exactInt64(0), phraseID > 0,
                      let phrase = row.exactText(1), (3...256).contains(phrase.utf8.count),
                      controlFree(phrase), let definition = row.exactText(2),
                      (1...2048).contains(definition.utf8.count), controlFree(definition),
                      !definition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let phraseKey = row.exactText(3), phraseKey == TextNormalizer.searchKey(phrase),
                      phraseKey.contains(" "),
                      phraseKey == key || (key.utf8.count >= 4 && phraseKey.hasPrefix(key))
                else { return nil }
                return SearchPhraseHit(phraseId: phraseID, phrase: phrase,
                    definitionEn: definition, isExact: phraseKey == key)
            }
            var seen: Set<Int64> = []
            return hits.compactMap { $0 }.filter { seen.insert($0.phraseId).inserted }
        } catch {
            // Old packages without schema v5 still support ordinary lookup.
            return []
        }
    }

    /// Matches multi-word entries (`word_count >= 2`) containing every query token (in any order),
    /// using the `phrase_tokens` index plus Tajik izofat-stripped and stemmed variants.
    private func allTokensPhraseSearch(
        key: String,
        languages: Set<Language>,
        mode: DictionaryMode,
        limit: Int
    ) throws -> [SearchResult] {
        var rawTokens = key.split(separator: " ").map(String.init).filter { $0.count >= 2 }
        if languages == [.english] {
            let filtered = rawTokens.filter { !Self.englishPhraseStopwords.contains($0) }
            if filtered.count >= 2 { rawTokens = filtered }
        }
        guard rawTokens.count >= 2 else { return [] }
        let queryTokens = Array(rawTokens.prefix(6))

        let orderedLangs = languages.sorted { $0.rawValue < $1.rawValue }
        let langPlaceholders = orderedLangs.map { _ in "?" }.joined(separator: ",")
        var bindings: [SQLiteValue] = [.text(mode.partner.rawValue)]

        var intersectSelects: [String] = []
        for tok in queryTokens {
            var variants: [String] = [tok]
            var seen: Set<String> = [tok]
            if languages.contains(.tajik), tok.count >= 4, tok.hasSuffix("и") {
                let stem = String(tok.dropLast())
                if seen.insert(stem).inserted { variants.append(stem) }
            }
            for s in WordStemmer.candidateStems(for: tok, languages: languages) where s.count >= 2 {
                if seen.insert(s).inserted { variants.append(s) }
            }
            let ph = variants.map { _ in "?" }.joined(separator: ",")
            intersectSelects.append("SELECT entry_id FROM phrase_tokens WHERE token IN (\(ph))")
            variants.forEach { bindings.append(.text($0)) }
        }
        orderedLangs.forEach { bindings.append(.text($0.rawValue)) }

        let sql = """
        SELECT e.id, e.lang, e.headword, e.pos,
               \(Self.previewColumn(entry: "e", limit: 4, baseCode: mode.base.rawValue)) AS preview
        FROM (\(intersectSelects.joined(separator: " INTERSECT "))) m
        JOIN entries e ON e.id = m.entry_id
        WHERE e.lang IN (\(langPlaceholders))
          AND e.word_count >= 2
        ORDER BY e.frequency DESC, e.word_count ASC, length(e.headword) ASC, e.headword ASC
        LIMIT \(limit)
        """
        return try db.query(sql, bindings: bindings) { row in
            SearchResult(
                id: row.int64(0),
                language: Language(rawValue: row.string(1)) ?? .tajik,
                headword: row.string(2),
                pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                preview: row.stringOrNil(4) ?? ""
            )
        }
    }

    /// Returns up to `limit` multi-word phrases containing `token`, ranked by frequency.
    private func phrasesContaining(
        token: String,
        languages: Set<Language>,
        mode: DictionaryMode,
        excludingId: Int64?,
        limit: Int
    ) throws -> [SearchResult] {
        guard !token.contains(" "), token.count >= 2, !languages.isEmpty else { return [] }
        let orderedLangs = languages.sorted { $0.rawValue < $1.rawValue }
        let langPlaceholders = orderedLangs.map { _ in "?" }.joined(separator: ",")
        let excludeClause = excludingId == nil ? "" : "AND e.id != ?"
        let sql = """
        SELECT e.id, e.lang, e.headword, e.pos,
               \(Self.previewColumn(entry: "e", limit: 4, baseCode: mode.base.rawValue)) AS preview
        FROM phrase_tokens pt
        JOIN entries e ON e.id = pt.entry_id
        WHERE pt.token = ?
          AND e.lang IN (\(langPlaceholders))
          \(excludeClause)
        ORDER BY e.frequency DESC, e.word_count ASC, e.headword ASC
        LIMIT \(limit)
        """
        var bindings: [SQLiteValue] = [.text(mode.partner.rawValue), .text(token)]
        orderedLangs.forEach { bindings.append(.text($0.rawValue)) }
        if let excludingId { bindings.append(.int64(excludingId)) }
        return try db.query(sql, bindings: bindings) { row in
            SearchResult(
                id: row.int64(0),
                language: Language(rawValue: row.string(1)) ?? .tajik,
                headword: row.string(2),
                pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                preview: row.stringOrNil(4) ?? ""
            )
        }
    }

    /// Looks up each word of a multi-word key separately (exact form or base form first, then prefix),
    /// keeping query word order so a phrase reads left to right.
    private func wordByWordSearch(
        key: String,
        languages: Set<Language>,
        mode: DictionaryMode,
        limit: Int
    ) throws -> [SearchResult] {
        let words = key.split(separator: " ").map(String.init)
        guard words.count > 1 else { return [] }

        var seen: Set<Int64> = []
        var combined: [SearchResult] = []
        for word in words.prefix(8) where word.count >= 2 {
            var hits = try exactMatches(keys: [word], languages: languages, mode: mode, limit: 3)
            if hits.isEmpty {
                let stems = WordStemmer.candidateStems(for: word, languages: languages)
                if !stems.isEmpty {
                    hits = try exactMatches(keys: stems, languages: languages, mode: mode, limit: 2)
                }
            }
            if hits.isEmpty, word.count >= 3 {
                hits = try prefixSearch(key: word, languages: languages, mode: mode, limit: 2)
            }
            for hit in hits where seen.insert(hit.id).inserted {
                combined.append(hit)
            }
        }
        return Array(combined.prefix(limit))
    }

    /// Keep actual distinct stored lemma rows. For small result limits the
    /// first validated verb and one exact English adjective cannot crowd each
    /// other out; all remaining rows retain bounded deterministic order.
    nonisolated static func mergeInflectedVerbResults(
        verbs: [SearchResult], direct: [SearchResult],
        key: String, limit: Int
    ) -> [SearchResult] {
        guard limit > 0, let first = verbs.first else { return [] }
        let surface = direct.filter { TextNormalizer.searchKey($0.headword) == key }
        let preferred = surface.first { $0.language == .english && $0.pos == .adjective } ?? surface.first
        var seen: Set<Int64> = []
        var result: [SearchResult] = []
        func append(_ row: SearchResult) {
            guard result.count < limit, seen.insert(row.id).inserted else { return }
            result.append(row)
        }
        append(first)
        if let preferred { append(preferred) }
        surface.forEach(append)
        verbs.dropFirst().forEach(append)
        direct.forEach(append)
        return result
    }

    private func englishInflectedVerbMatches(root: String, mode: DictionaryMode, limit: Int) throws -> [SearchResult] {
        guard (1...8).contains(limit) else { return [] }
        let sql = """
        SELECT e.id, e.lang, e.headword, e.pos,
               \(Self.previewColumn(entry: "e", limit: 4, baseCode: mode.base.rawValue)) AS preview
        FROM entries e
        WHERE e.lang = 'en' AND e.search_key = ? AND e.pos = 'v'
          AND (e.headword = ? COLLATE NOCASE OR e.headword = ? COLLATE NOCASE)
        ORDER BY e.frequency DESC, e.headword ASC, e.id ASC
        LIMIT \(limit)
        """
        return try db.query(sql, bindings: [.text(mode.partner.rawValue), .text(root),
                                         .text(root), .text("to " + root)]) { row in
            SearchResult(id: row.int64(0), language: .english, headword: row.string(2),
                         pos: .verb, preview: row.stringOrNil(4) ?? "")
        }
    }

    private func exactMatches(
        keys: [String],
        languages: Set<Language>,
        mode: DictionaryMode,
        limit: Int
    ) throws -> [SearchResult] {
        let orderedLangs = languages.sorted { $0.rawValue < $1.rawValue }
        let langPlaceholders = orderedLangs.map { _ in "?" }.joined(separator: ",")
        let keyPlaceholders = keys.map { _ in "?" }.joined(separator: ",")
        let sql = """
        SELECT e.id, e.lang, e.headword, e.pos,
               \(Self.previewColumn(entry: "e", limit: 4, baseCode: mode.base.rawValue)) AS preview
        FROM entries e
        WHERE e.lang IN (\(langPlaceholders))
          AND e.search_key IN (\(keyPlaceholders))
        ORDER BY e.frequency DESC, e.headword ASC
        LIMIT \(limit)
        """

        var bindings: [SQLiteValue] = [.text(mode.partner.rawValue)]
        orderedLangs.forEach { bindings.append(.text($0.rawValue)) }
        keys.forEach { bindings.append(.text($0)) }

        return try db.query(sql, bindings: bindings) { row in
            SearchResult(
                id: row.int64(0),
                language: Language(rawValue: row.string(1)) ?? .tajik,
                headword: row.string(2),
                pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                preview: row.stringOrNil(4) ?? ""
            )
        }
    }

    private func prefixSearch(
        key: String,
        languages: Set<Language>,
        mode: DictionaryMode,
        limit: Int
    ) throws -> [SearchResult] {
        let orderedLangs = languages.sorted { $0.rawValue < $1.rawValue }
        let placeholders = orderedLangs.map { _ in "?" }.joined(separator: ",")
        let sql = """
        SELECT e.id, e.lang, e.headword, e.pos,
               \(Self.previewColumn(entry: "e", limit: 4, baseCode: mode.base.rawValue)) AS preview
        FROM entries e
        WHERE e.lang IN (\(placeholders))
          AND e.search_key >= ?
          AND e.search_key < ? || char(65535)
        ORDER BY (e.search_key = ?) DESC, e.frequency DESC, length(e.headword) ASC, e.headword ASC
        LIMIT \(limit)
        """

        var bindings: [SQLiteValue] = [.text(mode.partner.rawValue)]
        orderedLangs.forEach { bindings.append(.text($0.rawValue)) }
        bindings.append(.text(key))
        bindings.append(.text(key))
        bindings.append(.text(key))

        return try db.query(sql, bindings: bindings) { row in
            SearchResult(
                id: row.int64(0),
                language: Language(rawValue: row.string(1)) ?? .tajik,
                headword: row.string(2),
                pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                preview: row.stringOrNil(4) ?? ""
            )
        }
    }

    private func fuzzySearch(
        key: String,
        languages: Set<Language>,
        mode: DictionaryMode,
        limit: Int,
        maxDistanceOverride: Int? = nil
    ) throws -> [SearchResult] {
        let maxDist = maxDistanceOverride ?? (key.count >= 5 ? 2 : 1)
        let minLen = max(2, key.count - maxDist)
        let maxLen = key.count + maxDist
        let orderedLangs = languages.sorted { $0.rawValue < $1.rawValue }
        let placeholders = orderedLangs.map { _ in "?" }.joined(separator: ",")
        let sql = """
        SELECT e.id, e.lang, e.headword, e.pos, e.search_key, e.frequency,
               \(Self.previewColumn(entry: "e", limit: 4, baseCode: mode.base.rawValue)) AS preview
        FROM entries e
        WHERE e.lang IN (\(placeholders))
          AND length(e.search_key) BETWEEN ? AND ?
        ORDER BY e.frequency DESC
        LIMIT 1500
        """

        var bindings: [SQLiteValue] = [.text(mode.partner.rawValue)]
        orderedLangs.forEach { bindings.append(.text($0.rawValue)) }
        bindings.append(.int64(Int64(minLen)))
        bindings.append(.int64(Int64(maxLen)))

        struct Scored {
            let dist: Int
            let freq: Int
            let result: SearchResult
        }

        let rows = try db.query(sql, bindings: bindings) { row -> Scored? in
            let candidateKey = row.string(4)
            let dist = WordStemmer.editDistance(key, candidateKey, maxDistance: maxDist)
            guard dist <= maxDist else { return nil }
            let result = SearchResult(
                id: row.int64(0),
                language: Language(rawValue: row.string(1)) ?? .tajik,
                headword: row.string(2),
                pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                preview: row.stringOrNil(6) ?? ""
            )
            return Scored(dist: dist, freq: row.int(5), result: result)
        }
        .compactMap { $0 }
        .sorted {
            if $0.dist != $1.dist { return $0.dist < $1.dist }
            return $0.freq > $1.freq
        }

        return Array(rows.prefix(limit).map(\.result))
    }

    func topics(mode: DictionaryMode = .tjEn) throws -> [TopicCount] {
        try db.query(
            """
            SELECT topic, COUNT(*) AS cnt FROM entries
            WHERE lang = '\(mode.base.rawValue)' AND topic IS NOT NULL AND topic != ''
            GROUP BY topic ORDER BY cnt DESC, topic ASC
            """
        ) { row in
            TopicCount(topic: row.string(0), count: row.int(1))
        }
    }

    func entries(inTopic topic: String, mode: DictionaryMode) throws -> [SearchResult] {
        try db.query(
            """
            SELECT e.id, e.lang, e.headword, e.pos,
                   \(Self.previewColumn(entry: "e", limit: 4, fixedPartner: true)) AS preview
            FROM entries e
            WHERE e.lang = '\(mode.base.rawValue)' AND e.topic = ?
            ORDER BY e.frequency DESC, e.headword ASC
            """,
            bindings: [.text(mode.partner.rawValue), .text(topic)]
        ) { row in
            SearchResult(
                id: row.int64(0),
                language: Language(rawValue: row.string(1)) ?? .tajik,
                headword: row.string(2),
                pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                preview: row.stringOrNil(4) ?? ""
            )
        }
    }

    func fetchLearnerDetail(entryId: Int64, baseLang: Language) throws -> LearnerDetail? {
        guard let entry = try entry(id: entryId) else { return nil }

        var senses: [LexicalSense] = []
        var collocations: [CollocationRecord] = []
        var phrasals: [PhrasalExpressionRecord] = []
        var family: [WordFamilyLink] = []
        var warnings: [LexicalWarning] = []

        do {
            let sSQL = "SELECT id, order_seq, pos, register, domain, cefr_level, def_en, grammar_pattern FROM senses WHERE entry_id = ? ORDER BY order_seq ASC"
            let sensesRes = try db.query(sSQL, bindings: [.int64(entryId)]) { row -> LexicalSense in
                let sId = row.int64(0)
                var glosses: [String: SenseGloss] = [:]
                var examples: [SenseExample] = []

                let gSQL = "SELECT lang, gloss, usage_note FROM sense_translations WHERE sense_id = ?"
                let _ = try? db.query(gSQL, bindings: [.int64(sId)]) { grow in
                    glosses[grow.string(0)] = SenseGloss(gloss: grow.string(1), usageNote: grow.stringOrNil(2))
                }

                let exSQL = "SELECT tg_text, ru_text, en_text, uz_text, audio_key FROM sense_examples WHERE sense_id = ?"
                let _ = try? db.query(exSQL, bindings: [.int64(sId)]) { xrow in
                    examples.append(SenseExample(
                        tgText: xrow.stringOrNil(0),
                        ruText: xrow.stringOrNil(1),
                        enText: xrow.stringOrNil(2),
                        uzText: xrow.stringOrNil(3),
                        audioKey: xrow.stringOrNil(4)
                    ))
                }

                return LexicalSense(
                    id: sId,
                    order: Int(row.int64(1)),
                    pos: row.stringOrNil(2),
                    register: row.stringOrNil(3),
                    domain: row.stringOrNil(4),
                    cefrLevel: row.stringOrNil(5),
                    defEn: row.stringOrNil(6),
                    grammarPattern: row.stringOrNil(7),
                    glosses: glosses,
                    examples: examples
                )
            }
            senses = sensesRes

            let cSQL = "SELECT id, pattern_type, phrase, gloss_tg, gloss_ru, gloss_uz, example_en FROM collocations WHERE entry_id = ?"
            collocations = try db.query(cSQL, bindings: [.int64(entryId)]) { row in
                CollocationRecord(id: row.int64(0), patternType: row.string(1), phrase: row.string(2), glossTg: row.stringOrNil(3), glossRu: row.stringOrNil(4), glossUz: row.stringOrNil(5), exampleEn: row.stringOrNil(6))
            }

            let phSQL = "SELECT id, phrase, pos, def_en, gloss_tg, gloss_ru, gloss_uz, example_en, cefr_level FROM phrasal_expressions WHERE base_entry_id = ?"
            phrasals = try db.query(phSQL, bindings: [.int64(entryId)]) { row in
                PhrasalExpressionRecord(id: row.int64(0), phrase: row.string(1), pos: row.stringOrNil(2), defEn: row.stringOrNil(3), glossTg: row.stringOrNil(4), glossRu: row.stringOrNil(5), glossUz: row.stringOrNil(6), exampleEn: row.stringOrNil(7), cefrLevel: row.stringOrNil(8))
            }

            let wfSQL = "SELECT root_lemma, entry_id, headword, pos, cefr_level FROM word_families WHERE family_id IN (SELECT family_id FROM word_families WHERE entry_id = ?) ORDER BY headword ASC"
            family = try db.query(wfSQL, bindings: [.int64(entryId)]) { row in
                WordFamilyLink(rootLemma: row.string(0), entryId: row.int64(1) == 0 ? nil : row.int64(1), headword: row.string(2), pos: row.string(3), cefrLevel: row.stringOrNil(4))
            }

            let wSQL = "SELECT id, target_l1, warning_type, title, explanation FROM lexical_warnings WHERE entry_id = ? AND target_l1 = ?"
            warnings = try db.query(wSQL, bindings: [.int64(entryId), .text(baseLang.rawValue)]) { row in
                LexicalWarning(id: row.int64(0), targetL1: row.string(1), warningType: row.string(2), title: row.string(3), explanation: row.string(4))
            }

        } catch {
            // Schema v5 tables missing, return empty arrays.
        }

        return LearnerDetail(
            entry: entry,
            senses: senses,
            collocations: collocations,
            phrasalExpressions: phrasals,
            wordFamily: family,
            warnings: warnings
        )
    }

    func entry(id: Int64) throws -> Entry? {
        let sql = hasIpaExamCols
            ? "SELECT id, lang, headword, pos, frequency, topic, stressed_headword, cefr_level, ipa, exam_tag FROM entries WHERE id = ?"
            : "SELECT id, lang, headword, pos, frequency, topic, stressed_headword, cefr_level FROM entries WHERE id = ?"
        let withExtras = hasIpaExamCols
        let rows = try db.query(sql, bindings: [.int64(id)]) { row in
            Entry(
                id: row.int64(0),
                language: Language(rawValue: row.string(1)) ?? .tajik,
                headword: row.string(2),
                pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                frequency: row.int(4),
                topic: row.stringOrNil(5),
                stressedHeadword: row.stringOrNil(6),
                cefrLevel: row.stringOrNil(7),
                ipa: withExtras ? row.stringOrNil(8) : nil,
                examTag: withExtras ? row.stringOrNil(9) : nil
            )
        }
        return rows.first
    }

    func detail(id: Int64, mode: DictionaryMode = .tjRu) throws -> EntryDetail? {
        guard let entry = try entry(id: id) else { return nil }
        let translations = try db.query(
            """
            SELECT t2.id, t2.lang, t2.headword, t2.pos, t.note, t.position
            FROM translations t JOIN entries t2 ON t2.id = t.to_id
            WHERE t.from_id = ? ORDER BY t.position, t2.lang
            """,
            bindings: [.int64(id)]
        ) { row in
            Translation(
                entryId: row.int64(0),
                language: Language(rawValue: row.string(1)) ?? .tajik,
                headword: row.string(2),
                pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                note: row.stringOrNil(4),
                position: row.int(5)
            )
        }

        var index = 0
        var examples = try db.query(
            "SELECT tg, ru, en, uz FROM examples WHERE entry_id = ?",
            bindings: [.int64(id)]
        ) { row in
            defer { index += 1 }
            return Example(id: index, tg: row.string(0), ru: row.stringOrNil(1), en: row.stringOrNil(2), uz: row.stringOrNil(3))
        }

        if examples.isEmpty, entry.language != .tajik,
           let primaryTgId = translations.first(where: { $0.language == .tajik })?.entryId {
            examples = try db.query(
                "SELECT tg, ru, en, uz FROM examples WHERE entry_id = ? LIMIT 3",
                bindings: [.int64(primaryTgId)]
            ) { row in
                defer { index += 1 }
                return Example(id: index, tg: row.string(0), ru: row.stringOrNil(1), en: row.stringOrNil(2), uz: row.stringOrNil(3))
            }
        }

        let entryKey = TextNormalizer.searchKey(entry.headword)
        let previewPartner = mode.translationTarget(for: entry.language).rawValue
        let baseVerb: SearchResult?
        if entry.language == .english, mode.languages.contains(.english), entry.pos == .adjective,
           let root = WordStemmer.englishConsonantIedRoot(original: entry.headword) {
            baseVerb = try englishInflectedVerbMatches(root: root, mode: mode, limit: 1).first
        } else {
            baseVerb = nil
        }

        let homographs: [SearchResult] = entryKey.isEmpty ? [] : try db.query(
            """
            SELECT e2.id, e2.lang, e2.headword, e2.pos,
                   \(Self.previewColumn(entry: "e2", limit: 3, fixedPartner: true)) AS preview
            FROM entries e2
            WHERE e2.lang = ? AND e2.search_key = ? AND e2.id != ?
            ORDER BY e2.frequency DESC, e2.id ASC
            LIMIT 6
            """,
            bindings: [.text(previewPartner), .text(entry.language.rawValue), .text(entryKey), .int64(id)]
        ) { row in
            SearchResult(
                id: row.int64(0),
                language: Language(rawValue: row.string(1)) ?? .tajik,
                headword: row.string(2),
                pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                preview: row.stringOrNil(4) ?? ""
            )
        }

        let synonyms: [SearchResult] = try db.query(
            """
            SELECT e2.id, e2.lang, e2.headword, e2.pos,
                   \(Self.previewColumn(entry: "e2", limit: 2, fixedPartner: true)) AS preview,
                   COUNT(*) AS shared
            FROM translations t1
            JOIN translations t_rev ON t_rev.from_id = t1.to_id
            JOIN entries e2 ON e2.id = t_rev.to_id
            WHERE t1.from_id = ? AND e2.lang = ? AND e2.id != ? AND e2.search_key != ?
            GROUP BY e2.id
            ORDER BY shared DESC, e2.frequency DESC
            LIMIT 8
            """,
            bindings: [.text(previewPartner), .int64(id), .text(entry.language.rawValue), .int64(id), .text(entryKey)]
        ) { row in
            SearchResult(
                id: row.int64(0),
                language: Language(rawValue: row.string(1)) ?? .tajik,
                headword: row.string(2),
                pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                preview: row.stringOrNil(4) ?? ""
            )
        }

        let synonymIds = Set(synonyms.map(\.id))
        let homographIds = Set(homographs.map(\.id))
        let rootKey = entryKey.count >= 6 ? String(entryKey.dropLast()) : entryKey
        let relatedWords: [SearchResult]
        if rootKey.count >= 3 {
            let candidates = try db.query(
                """
                SELECT e2.id, e2.lang, e2.headword, e2.pos,
                       \(Self.previewColumn(entry: "e2", limit: 2, fixedPartner: true)) AS preview
                FROM entries e2
                WHERE e2.lang = ?
                  AND e2.search_key >= ?
                  AND e2.search_key < ? || char(65535)
                  AND e2.id != ?
                ORDER BY e2.frequency DESC, length(e2.headword) ASC
                LIMIT 12
                """,
                bindings: [.text(previewPartner), .text(entry.language.rawValue), .text(rootKey), .text(rootKey), .int64(id)]
            ) { row in
                SearchResult(
                    id: row.int64(0),
                    language: Language(rawValue: row.string(1)) ?? .tajik,
                    headword: row.string(2),
                    pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                    preview: row.stringOrNil(4) ?? ""
                )
            }
            relatedWords = Array(candidates.filter { !synonymIds.contains($0.id) && !homographIds.contains($0.id) }.prefix(8))
        } else {
            relatedWords = []
        }

        let phrases = entryKey.contains(" ")
            ? []
            : (try? phrasesContaining(
                token: entryKey,
                languages: [entry.language],
                mode: mode,
                excludingId: id,
                limit: 8
            )) ?? []

        let grouped = Dictionary(grouping: translations, by: \.language)
        return EntryDetail(
            entry: entry,
            translations: grouped,
            examples: examples,
            baseVerb: baseVerb,
            homographs: homographs,
            synonyms: synonyms,
            relatedWords: relatedWords,
            phrases: phrases
        )
    }

    func wordOfTheDay(date: Date = .now) throws -> Entry? {
        let counts = try db.query("SELECT COUNT(*) FROM entries WHERE lang = 'tg' AND frequency >= 50") { $0.int(0) }
        guard let count = counts.first, count > 0 else { return nil }

        let calendar = Calendar(identifier: .gregorian)
        let startOfDay = calendar.startOfDay(for: date)
        let daysSinceEpoch = Int(floor(startOfDay.timeIntervalSince1970 / 86_400))
        let offset = ((daysSinceEpoch % count) + count) % count

        let rows = try db.query(
            "SELECT id, lang, headword, pos, frequency, topic FROM entries WHERE lang = 'tg' AND frequency >= 50 ORDER BY id LIMIT 1 OFFSET ?",
            bindings: [.int64(Int64(offset))]
        ) { row in
            Entry(
                id: row.int64(0),
                language: Language(rawValue: row.string(1)) ?? .tajik,
                headword: row.string(2),
                pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                frequency: row.int(4),
                topic: row.stringOrNil(5)
            )
        }
        return rows.first
    }

    func illustratedWordOfTheDay(
        imageCatalog: WordImageCatalog = .shared,
        date: Date = .now
    ) throws -> Entry? {
        let pool = imageCatalog.dailyPool
        if !pool.isEmpty {
            let calendar = Calendar(identifier: .gregorian)
            let startOfDay = calendar.startOfDay(for: date)
            let daysSinceEpoch = Int(floor(startOfDay.timeIntervalSince1970 / 86_400))
            let start = ((daysSinceEpoch % pool.count) + pool.count) % pool.count
            for step in 0..<min(pool.count, 8) {
                let headword = pool[(start + step) % pool.count]
                if let entry = try preferredIllustratedTajikEntry(headword: headword) {
                    return entry
                }
            }
        }
        return try wordOfTheDay(date: date)
    }

    /// Read-only exact candidates in strict Explore order; no frequency-only fallback.
    func explorePictureCandidates(civilDay: Int, imageCatalog: WordImageCatalog = .shared) throws -> [Entry] {
        var entries: [Entry] = []
        for headword in imageCatalog.exploreDailyHeadwords(civilDay: civilDay) {
            try Task.checkCancellation()
            if imageCatalog.imageKey(for: .tajik, headword: headword) != nil,
               let entry = try preferredIllustratedTajikEntry(headword: headword) {
                entries.append(entry)
            }
        }
        return entries
    }

    private func preferredIllustratedTajikEntry(headword: String) throws -> Entry? {
        let rows = try db.query(
            """
            SELECT id, lang, headword, pos, frequency, topic FROM entries
            WHERE lang = 'tg' AND lower(headword) = lower(?)
            ORDER BY (pos = 'n') DESC, frequency DESC, id ASC
            LIMIT 1
            """,
            bindings: [.text(headword)]
        ) { row in
            Entry(
                id: row.int64(0),
                language: Language(rawValue: row.string(1)) ?? .tajik,
                headword: row.string(2),
                pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                frequency: row.int(4),
                topic: row.stringOrNil(5)
            )
        }
        return rows.first
    }

    func illustratedCandidates(
        mode: DictionaryMode,
        imageCatalog: WordImageCatalog = .shared,
        limit: Int = 450
    ) throws -> [WordCardCandidate] {
        let headwords = Array(Set(imageCatalog.headwords(for: mode.base).map { $0.lowercased() }))
        guard !headwords.isEmpty else { return [] }

        let chunkSize = 400
        var bestIdByHeadword: [String: Int64] = [:]
        for start in stride(from: 0, to: headwords.count, by: chunkSize) {
            let chunk = Array(headwords[start..<min(start + chunkSize, headwords.count)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            var bindings: [SQLiteValue] = [.text(mode.base.rawValue)]
            bindings.append(contentsOf: chunk.map { .text($0) })
            let rows = try db.query(
                """
                SELECT id, lower(headword) FROM entries
                WHERE lang = ? AND lower(headword) IN (\(placeholders))
                ORDER BY (pos = 'n') DESC, frequency DESC, id ASC
                """,
                bindings: bindings
            ) { row in
                (row.int64(0), row.string(1))
            }
            for (id, hw) in rows where bestIdByHeadword[hw] == nil {
                bestIdByHeadword[hw] = id
            }
        }

        let ids = Array(bestIdByHeadword.values)
        guard !ids.isEmpty else { return [] }
        return Array(try learningCandidates(forEntryIds: ids, mode: mode).prefix(limit))
    }

    func preview(id: Int64, mode: DictionaryMode) throws -> String {
        let rows = try db.query(
            "SELECT \(Self.previewColumn(entry: "e", limit: 4, baseCode: mode.base.rawValue)) FROM entries e WHERE e.id = ?",
            bindings: [.text(mode.partner.rawValue), .int64(id)]
        ) { $0.stringOrNil(0) ?? "" }
        return rows.first ?? ""
    }

    func spotlightEntries(mode: DictionaryMode, limit: Int = 250) throws -> [SearchResult] {
        try db.query(
            """
            SELECT e.id, e.lang, e.headword, e.pos,
                   \(Self.previewColumn(entry: "e", limit: 4)) AS preview
            FROM entries e
            WHERE e.lang = 'tg'
            ORDER BY e.frequency DESC, e.id ASC
            LIMIT ?
            """,
            bindings: [.text(mode.partner.rawValue), .int64(Int64(limit))]
        ) { row in
            SearchResult(
                id: row.int64(0),
                language: Language(rawValue: row.string(1)) ?? .tajik,
                headword: row.string(2),
                pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                preview: row.stringOrNil(4) ?? ""
            )
        }
    }

    func info() throws -> DictionaryInfo {
        let pairs = try db.query("SELECT key, value FROM metadata") { ($0.string(0), $0.string(1)) }
        let dict = Dictionary(pairs, uniquingKeysWith: { _, latest in latest })
        return DictionaryInfo(dataVersion: dict["data_version"] ?? "", stats: dict["stats"] ?? "")
    }

    /// Resolves the current entry ID for `(lang, headword)` after a `dictionary.sqlite` update.
    func backupEntryID(_ id: Int64, _ lang: String, _ headword: String, _ preview: String) throws -> Int64 {
        if let current = try entry(id: id), current.language.rawValue == lang,
           current.headword.caseInsensitiveCompare(headword) == .orderedSame { return id }
        guard let match = try resolveEntryId(lang: lang, headword: headword, preview: preview) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return match
    }

    func resolveEntryId(lang: String, headword: String) throws -> Int64? {
        try resolveEntryId(lang: lang, headword: headword, preview: nil)
    }

    /// Preview-aware resolution used when re-linking saved user data.
    ///
    /// A headword can be a homograph (same `(lang, headword)`, different senses). The stored
    /// preview disambiguates: the candidate whose translations overlap it most wins, so a saved
    /// word never jumps to a different homograph after a dictionary update.
    func resolveEntryId(lang: String, headword: String, preview: String?) throws -> Int64? {
        let trimmed = headword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let preview,
           !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let byPreview = try chooseByPreview(lang: lang, headword: trimmed, preview: preview) {
            return byPreview
        }

        if let direct = try queryIdByHeadwordOrKey(lang: lang, headword: trimmed) {
            return direct
        }

        if lang == Language.tajik.rawValue, Self.containsSovietTajikChars(trimmed) {
            let modernized = Self.modernizeSovietTajik(trimmed)
            if !modernized.isEmpty, modernized.caseInsensitiveCompare(trimmed) != .orderedSame {
                if let preview,
                   !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let byPreview = try chooseByPreview(lang: lang, headword: modernized, preview: preview) {
                    return byPreview
                }
                if let fallback = try queryIdByHeadwordOrKey(lang: lang, headword: modernized) {
                    return fallback
                }
            }
        }
        return nil
    }

    /// Picks the homograph whose translation headwords best overlap `preview`.
    private func chooseByPreview(lang: String, headword: String, preview: String) throws -> Int64? {
        let ids = try db.query(
            "SELECT id FROM entries WHERE lang = ? AND LOWER(headword) = LOWER(?) ORDER BY frequency DESC, id ASC",
            bindings: [.text(lang), .text(headword)]
        ) { $0.int64(0) }
        guard let first = ids.first else { return nil }
        if ids.count == 1 { return first }
        let wanted = Self.previewTokens(preview)
        guard !wanted.isEmpty else { return first }

        var bestId = first
        var bestScore = -1
        for id in ids {
            let score = Self.previewTokens(try translationHeadwords(entryId: id)).intersection(wanted).count
            if score > bestScore {
                bestScore = score
                bestId = id
            }
        }
        return bestId
    }

    private func translationHeadwords(entryId: Int64) throws -> String {
        let words = try db.query(
            "SELECT t2.headword FROM translations t JOIN entries t2 ON t2.id = t.to_id WHERE t.from_id = ? ORDER BY t.position",
            bindings: [.int64(entryId)]
        ) { $0.string(0) }
        return words.joined(separator: "; ")
    }

    private static func previewTokens(_ text: String) -> Set<String> {
        let pattern = try? NSRegularExpression(pattern: "[\\p{L}\\p{N}]+")
        let ns = text.lowercased() as NSString
        let matches = pattern?.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)) ?? []
        var tokens = Set<String>()
        for m in matches {
            let tok = ns.substring(with: m.range)
            if tok.count > 1 { tokens.insert(tok) }
        }
        return tokens
    }

    private func queryIdByHeadwordOrKey(lang: String, headword: String) throws -> Int64? {
        let exact = try db.query(
            "SELECT id FROM entries WHERE lang = ? AND LOWER(headword) = LOWER(?) ORDER BY frequency DESC, id ASC LIMIT 1",
            bindings: [.text(lang), .text(headword)]
        ) { $0.int64(0) }
        if let first = exact.first { return first }

        let key = TextNormalizer.searchKey(headword)
        guard !key.isEmpty else { return nil }
        let byKey = try db.query(
            "SELECT id FROM entries WHERE lang = ? AND search_key = ? ORDER BY frequency DESC, id ASC LIMIT 1",
            bindings: [.text(lang), .text(key)]
        ) { $0.int64(0) }
        return byKey.first
    }

    private static let sovietTajikChars = CharacterSet(charactersIn: "цщыьЦЩЫЬ")
    private static let tajikVowels = Set<Character>("аоуэиіїеёюяӯ")
    private static let explicitModernTajik: [String: String] = [
        "лыжа": "лижа",
        "лыжатозӣ": "лижатозӣ",
        "циркуль": "паргор",
        "цирк": "сирк",
        "цикл": "сикл",
        "цистерна": "систерна",
        "цитата": "иқтибос",
        "цемент": "семент",
        "цементӣ": "сементӣ",
        "цех": "сех",
        "центр": "марказ",
        "концерт": "консерт",
        "концертӣ": "консертӣ",
        "концерн": "консерн",
        "канцелярия": "канселярия",
        "канцеляриявӣ": "канселяриявӣ",
        "канцелярӣ": "канселярӣ",
        "рецензия": "тақриз",
        "офицер": "афсар",
        "принцип": "принсип",
        "медицина": "тиб",
        "медицинӣ": "тиббӣ",
        "дисциплина": "интизом",
        "лицей": "литсей",
        "социалист": "сотсиалист",
        "социалистӣ": "сотсиалистӣ",
        "социалӣ": "сотсиалӣ",
        "нацист": "натсист",
        "нацистӣ": "натсистӣ",
        "публицист": "публитсист",
        "публицистӣ": "публитсистӣ",
        "процент": "фоиз",
        "доцент": "дотсент",
        "акцент": "аксент",
        "абзац": "абзатс",
        "лоцман": "лотсман",
        "швейцариягӣ": "швейтсариягӣ",
        "швейцарӣ": "швейтсарӣ",
        "французӣ": "фаронсавӣ",
        "интернационал": "интернатсионал",
        "интернационалӣ": "интернатсионалӣ",
        "энциклопедия": "энсиклопедия",
        "энциклопедӣ": "энсиклопедӣ",
        "ассоциация": "ассотсиатсия",
        "концентрация": "консентратсия",
        "концентрационӣ": "консентратсионӣ",
        "концентрат": "консентрат",
        "милиционер": "милитсионер",
        "революционер": "револютсионер",
        "пьеса": "песа",
        "эскадрилья": "эскадриля",
        "батальон": "баталон",
        "интервью": "интервю",
        "судья": "судя",
        "фильм": "филм",
        "кинофильм": "кинофилм",
        "роль": "рол",
        "руль": "рул",
        "гриль": "грил",
        "пальто": "палто",
        "тюрьма": "маҳбас",
        "мадьюнӣ": "мадюнӣ",
    ]

    static func containsSovietTajikChars(_ text: String) -> Bool {
        text.rangeOfCharacter(from: sovietTajikChars) != nil
    }

    static func modernizeSovietTajik(_ raw: String) -> String {
        let w0 = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let explicit = explicitModernTajik[w0.lowercased()] {
            return explicit
        }
        var w = w0.replacingOccurrences(
            of: "([ғқҳҷзбдтсшрлнмвфкпг])ь([ие])",
            with: "$1й$2",
            options: [.regularExpression, .caseInsensitive]
        )
        w = w.replacingOccurrences(of: "ь", with: "").replacingOccurrences(of: "Ь", with: "")
        for v in tajikVowels {
            w = w.replacingOccurrences(of: "\(v)ция", with: "\(v)тсия", options: .caseInsensitive)
            w = w.replacingOccurrences(of: "\(v)цион", with: "\(v)тсион", options: .caseInsensitive)
        }
        w = w.replacingOccurrences(of: "ция", with: "сия", options: .caseInsensitive)
        w = w.replacingOccurrences(of: "цион", with: "сион", options: .caseInsensitive)
        w = w.replacingOccurrences(of: "ц", with: "тс").replacingOccurrences(of: "Ц", with: "Тс")
        w = w.replacingOccurrences(of: "щ", with: "ш").replacingOccurrences(of: "Щ", with: "Ш")
        w = w.replacingOccurrences(of: "ы", with: "и").replacingOccurrences(of: "Ы", with: "И")
        return w
    }

    struct CurriculumMeta: Equatable {
        let id: Int64
        let learnRank: Int
        let hasCloze: Bool
    }

    /// Stable bounded prefix of the old list selector. Every bucket can contribute
    /// at most limit rows, so at most four limit-sized prefixes are retained.
    struct CurriculumStreamSelector {
        private let excludingIDs: Set<Int64>
        private let offset: Int
        private let limit: Int
        private let preferCloze: Bool
        private var buckets: [[CurriculumMeta]]

        init(excludingIDs: Set<Int64>, offset: Int, limit: Int, preferCloze: Bool) {
            self.excludingIDs = excludingIDs
            self.offset = offset
            self.limit = limit
            self.preferCloze = preferCloze
            self.buckets = Array(repeating: [], count: offset <= 0 ? 1 : (preferCloze ? 4 : 2))
        }

        var isFull: Bool { limit <= 0 || buckets[0].count >= limit }

        mutating func consume(_ row: CurriculumMeta) {
            guard !isFull, !excludingIDs.contains(row.id) else { return }
            let index: Int
            if offset <= 0 {
                index = 0
            } else {
                let clozeBucket = preferCloze && !row.hasCloze ? 2 : 0
                index = clozeBucket + (row.learnRank > offset ? 0 : 1)
            }
            if buckets[index].count < limit {
                buckets[index].append(row)
            }
        }

        func selected() -> [CurriculumMeta] {
            guard limit > 0 else { return [] }
            var result: [CurriculumMeta] = []
            for bucket in buckets {
                for row in bucket {
                    result.append(row)
                    if result.count == limit { return result }
                }
            }
            return result
        }
    }

    private static func learnRankColumn(for mode: DictionaryMode) -> String {
        switch mode.partner {
        case .russian: return "learn_rank_ru"
        case .uzbek: return "learn_rank_uz"
        default: return "learn_rank_en"
        }
    }

    private static func splitAcceptedList(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        return raw.split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Returns frequency-ordered Tajik candidates (plus optional cloze card & example) for the word-teaching game,
    /// reading the build-time Zipf curriculum (`entries.learn_rank_en` / `entries.learn_rank_ru`).
    func learningCandidates(
        topic: String? = nil,
        mode: DictionaryMode,
        maxFrequency: Int = 100,
        startOffset: Int = 0,
        excludingIds: Set<Int64> = [],
        preferCloze: Bool = false,
        limit: Int = 450
    ) throws -> [WordCardCandidate] {
        guard limit > 0 else { return [] }
        let rankCol = Self.learnRankColumn(for: mode)
        let baseLang = mode.base.rawValue
        let bridge = Self.conceptBridge(base: mode.base)
        let clozeCol = mode.partner == .english ? "en_cloze" : "ru_cloze"
        let topicClause = topic == nil ? "" : "AND e.topic = ?"
        let freqClause = maxFrequency < 100 ? "AND e.frequency <= ?" : ""
        let clozeSelect = "EXISTS (SELECT 1 FROM cloze_cards cc WHERE cc.entry_id = \(bridge) AND cc.\(clozeCol) IS NOT NULL) AS has_cloze"
        let clozeOrder = preferCloze ? "has_cloze DESC, " : ""

        let curriculumSQL = """
        SELECT e.id, e.\(rankCol), \(clozeSelect)
        FROM entries e
        WHERE e.lang = '\(baseLang)'
          AND e.\(rankCol) IS NOT NULL
          \(topicClause)
          \(freqClause)
        ORDER BY \(clozeOrder)e.\(rankCol) ASC
        """
        var curriculumBindings: [SQLiteValue] = []
        if let topic {
            curriculumBindings.append(.text(topic))
        }
        if maxFrequency < 100 {
            curriculumBindings.append(.int64(Int64(maxFrequency)))
        }

        var selection = CurriculumStreamSelector(excludingIDs: excludingIds, offset: startOffset,
                                                   limit: limit, preferCloze: preferCloze)
        // Step the same ordered statement to completion even after the winning
        // prefix is full. A later SQLite error must still fail the original read.
        // Only selected metadata survives each callback, not the full curriculum.
        try db.visitRows(curriculumSQL, bindings: curriculumBindings) { row in
            if !selection.isFull {
                selection.consume(CurriculumMeta(id: row.int64(0), learnRank: row.int(1),
                                                 hasCloze: row.int(2) != 0))
            }
        }
        let selectedMeta = selection.selected()
        guard !selectedMeta.isEmpty else { return [] }

        let partnerCol = Self.exampleColumn(for: mode.partner)
        let baseExCol = Self.exampleColumn(for: mode.base)
        struct FetchedCandidateDetail {
            let entry: Entry
            let preview: String
            let exampleTg: String?
            let examplePartner: String?
            let previewRu: String?
            let clozeEn: String?
            let clozeRu: String?
            let clozeTgSentence: String?
            let clozeHintEn: String?
            let clozeHintRu: String?
            let clozeAcceptedEn: [String]
            let clozeAcceptedRu: [String]
            let clozeDifficulty: Int?
            let clozeUz: String?
            let clozeHintUz: String?
            let clozeAcceptedUz: [String]
        }
        var rowsById: [Int64: FetchedCandidateDetail] = [:]
        let selectedIds = selectedMeta.map(\.id)
        for chunkStart in stride(from: 0, to: selectedIds.count, by: 400) {
            let chunk = Array(selectedIds[chunkStart..<min(chunkStart + 400, selectedIds.count)])
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            let detailSQL = """
            SELECT e.id, e.lang, e.headword, e.pos, e.frequency, e.topic,
                   \(Self.previewColumn(entry: "e", limit: 4, fixedPartner: true)) AS preview,
                   (SELECT \(baseExCol) FROM examples ex WHERE ex.entry_id = \(bridge) LIMIT 1) AS ex_tg,
                   (SELECT \(partnerCol) FROM examples ex WHERE ex.entry_id = \(bridge) LIMIT 1) AS ex_partner,
                   \(Self.previewColumn(entry: "e", limit: 3, fixedPartner: true)) AS preview_ru,
                   cc.en_cloze, cc.ru_cloze, cc.tg_sentence, cc.hint_en, cc.hint_ru,
                   cc.accepted_en, cc.accepted_ru, cc.difficulty,
                   cc.uz_cloze, cc.hint_uz, cc.accepted_uz
            FROM entries e
            LEFT JOIN cloze_cards cc ON cc.id = (
                SELECT cc2.id FROM cloze_cards cc2
                WHERE cc2.entry_id = \(bridge) AND cc2.\(clozeCol) IS NOT NULL
                ORDER BY cc2.difficulty ASC, cc2.id ASC
                LIMIT 1
            )
            WHERE e.id IN (\(placeholders))
            """
            var detailBindings: [SQLiteValue] = [.text(mode.partner.rawValue), .text("ru")]
            chunk.forEach { detailBindings.append(.int64($0)) }

            let fetched = try db.query(detailSQL, bindings: detailBindings) { row -> FetchedCandidateDetail in
                let entry = Entry(
                    id: row.int64(0),
                    language: Language(rawValue: row.string(1)) ?? .tajik,
                    headword: row.string(2),
                    pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                    frequency: row.int(4),
                    topic: row.stringOrNil(5)
                )
                return FetchedCandidateDetail(
                    entry: entry,
                    preview: row.stringOrNil(6) ?? "",
                    exampleTg: row.stringOrNil(7),
                    examplePartner: row.stringOrNil(8),
                    previewRu: row.stringOrNil(9),
                    clozeEn: row.stringOrNil(10),
                    clozeRu: row.stringOrNil(11),
                    clozeTgSentence: row.stringOrNil(12),
                    clozeHintEn: row.stringOrNil(13),
                    clozeHintRu: row.stringOrNil(14),
                    clozeAcceptedEn: Self.splitAcceptedList(row.stringOrNil(15)),
                    clozeAcceptedRu: Self.splitAcceptedList(row.stringOrNil(16)),
                    clozeDifficulty: row.intOrNil(17),
                    clozeUz: row.stringOrNil(18),
                    clozeHintUz: row.stringOrNil(19),
                    clozeAcceptedUz: Self.splitAcceptedList(row.stringOrNil(20))
                )
            }
            for item in fetched {
                rowsById[item.entry.id] = item
            }
        }

        return selectedMeta.compactMap { meta in
            guard let row = rowsById[meta.id] else { return nil }
            let preview = row.preview
            guard !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return WordCardCandidate(
                entryId: row.entry.id,
                language: row.entry.language,
                headword: row.entry.headword,
                preview: preview,
                pos: row.entry.pos,
                frequency: row.entry.frequency,
                topic: row.entry.topic,
                exampleTg: row.exampleTg,
                examplePartner: row.examplePartner,
                partnerRank: meta.learnRank,
                isPrimaryConcept: true,
                curriculumRank: meta.learnRank,
                previewRu: row.previewRu,
                clozeEn: row.clozeEn,
                clozeRu: row.clozeRu,
                clozeTgSentence: row.clozeTgSentence,
                clozeHintEn: row.clozeHintEn,
                clozeHintRu: row.clozeHintRu,
                clozeAcceptedEn: row.clozeAcceptedEn,
                clozeAcceptedRu: row.clozeAcceptedRu,
                clozeDifficulty: row.clozeDifficulty,
                clozeUz: row.clozeUz,
                clozeHintUz: row.clozeHintUz,
                clozeAcceptedUz: row.clozeAcceptedUz
            )
        }
    }

    /// Eligible weekly-challenge pool (WEEKLY_CHALLENGES.md §2.1): Tajik entries with a build-time
    /// curriculum rank for the learner's partner language, ordered by id ASC (order is part of the
    /// cross-platform contract). `theme == nil` is the unfiltered Core Survival Mix (rank ≤ 6000);
    /// every other value is the literal `entries.topic` filter.
    func weeklyChallengePool(theme: String?, mode: DictionaryMode) throws -> [WeeklyDeckCandidate] {
        let rankCol = Self.learnRankColumn(for: mode)
        let baseLang = mode.base.rawValue
        let sql: String
        var bindings: [SQLiteValue] = []
        if let theme {
            sql = """
            SELECT id, \(rankCol) AS rank
            FROM entries
            WHERE lang = '\(baseLang)' AND topic = ? AND \(rankCol) IS NOT NULL
            ORDER BY id ASC
            """
            bindings.append(.text(theme))
        } else {
            sql = """
            SELECT id, \(rankCol) AS rank
            FROM entries
            WHERE lang = '\(baseLang)' AND topic IS NULL AND \(rankCol) IS NOT NULL AND \(rankCol) <= 6000
            ORDER BY id ASC
            """
        }
        return try db.query(sql, bindings: bindings) { row in
            WeeklyDeckCandidate(id: row.int64(0), rank: row.int(1))
        }
    }

    func lexiconStats() throws -> LexiconStats {
        try Self.readLexiconStats(from: db)
    }

    nonisolated static func readLexiconStats(from db: SQLiteDatabase) throws -> LexiconStats {
        let rows = try db.query(
            """
            SELECT COUNT(*),
                   SUM(CASE WHEN frequency >= 90 THEN 1 ELSE 0 END),
                   SUM(CASE WHEN frequency BETWEEN 80 AND 89 THEN 1 ELSE 0 END),
                   SUM(CASE WHEN frequency BETWEEN 70 AND 79 THEN 1 ELSE 0 END),
                   SUM(CASE WHEN frequency < 70 THEN 1 ELSE 0 END)
            FROM entries
            WHERE lang = 'tg'
            """
        ) { row in
            LexiconStats(
                totalTajik: row.int(0),
                tier90Count: row.int(1),
                tier80Count: row.int(2),
                tier70Count: row.int(3),
                tierOtherCount: row.int(4)
            )
        }
        return rows.first ?? .fallback
    }

    /// Samples stratified cloze-backed Tajik entries across all 4 curriculum frequency bands for the sentence placement test.
    func placementPool(mode: DictionaryMode) throws -> [WordCardCandidate] {
        let rankCol = Self.learnRankColumn(for: mode)
        let baseLang = mode.base.rawValue
        let bridge = Self.conceptBridge(base: mode.base)
        let clozeCol = mode.partner == .english ? "en_cloze" : "ru_cloze"
        let bands: [(Int, Int)] = [(1, 250), (251, 1000), (1001, 3000), (3001, 20000)]

        func queryBands(requireCloze: Bool) throws -> [WordCardCandidate] {
            let joinKeyword = requireCloze ? "JOIN" : "LEFT JOIN"
            let sql = """
            SELECT e.id, e.lang, e.headword, e.pos, e.frequency, e.topic,
                   \(Self.previewColumn(entry: "e", limit: 4, fixedPartner: true)) AS preview,
                   e.\(rankCol) AS learn_rank,
                   \(Self.previewColumn(entry: "e", limit: 3, fixedPartner: true)) AS preview_ru,
                   cc.en_cloze, cc.ru_cloze, cc.tg_sentence, cc.hint_en, cc.hint_ru,
                   cc.accepted_en, cc.accepted_ru, cc.difficulty,
                   cc.uz_cloze, cc.hint_uz, cc.accepted_uz
            FROM entries e
            \(joinKeyword) cloze_cards cc ON cc.id = (
                SELECT cc2.id FROM cloze_cards cc2
                WHERE cc2.entry_id = \(bridge) AND cc2.\(clozeCol) IS NOT NULL
                ORDER BY cc2.difficulty ASC, cc2.id ASC
                LIMIT 1
            )
            WHERE e.lang = '\(baseLang)'
              AND e.\(rankCol) BETWEEN ? AND ?
            ORDER BY RANDOM()
            LIMIT 25
            """

            var combined: [WordCardCandidate] = []
            for (lo, hi) in bands {
                let rows = try db.query(
                    sql,
                    bindings: [
                        .text(mode.partner.rawValue),
                        .text("ru"),
                        .int64(Int64(lo)),
                        .int64(Int64(hi)),
                    ]
                ) { row in
                    let rank = row.intOrNil(7)
                    return WordCardCandidate(
                        entryId: row.int64(0),
                        language: Language(rawValue: row.string(1)) ?? .tajik,
                        headword: row.string(2),
                        preview: row.stringOrNil(6) ?? "",
                        pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                        frequency: row.int(4),
                        topic: row.stringOrNil(5),
                        exampleTg: nil,
                        examplePartner: nil,
                        partnerRank: rank,
                        isPrimaryConcept: true,
                        curriculumRank: rank,
                        previewRu: row.stringOrNil(8),
                        clozeEn: row.stringOrNil(9),
                        clozeRu: row.stringOrNil(10),
                        clozeTgSentence: row.stringOrNil(11),
                        clozeHintEn: row.stringOrNil(12),
                        clozeHintRu: row.stringOrNil(13),
                        clozeAcceptedEn: Self.splitAcceptedList(row.stringOrNil(14)),
                        clozeAcceptedRu: Self.splitAcceptedList(row.stringOrNil(15)),
                        clozeDifficulty: row.intOrNil(16),
                        clozeUz: row.stringOrNil(17),
                        clozeHintUz: row.stringOrNil(18),
                        clozeAcceptedUz: Self.splitAcceptedList(row.stringOrNil(19))
                    )
                }
                combined.append(contentsOf: rows)
            }
            return combined
        }

        let clozeBacked = try queryBands(requireCloze: true)
        return clozeBacked.count >= 12 ? clozeBacked : try queryBands(requireCloze: false)
    }

    /// Fetches candidates for specific entry IDs (e.g. Favorites deck or active reviews) in partner mode,
    /// resolving any non-Tajik entry IDs to their primary Tajik entry.
    func learningCandidates(
        forEntryIds ids: [Int64],
        mode: DictionaryMode,
        canonicalizeToTajik: Bool = false
    ) throws -> [WordCardCandidate] {
        try candidates(ids: ids, mode: mode, canonicalize: canonicalizeToTajik, saved: nil)
    }

    /// Numeric IDs already stored as learner progress or explicit Reader
    /// receipts must identify the actual current base-language dictionary row.
    /// Unlike the legacy read-only resolver, never attach a translated alias
    /// headword to the alias's raw numeric ID.
    func storedPracticeCandidates(forEntryIds ids: [Int64], mode: DictionaryMode) throws -> [WordCardCandidate] {
        try candidates(ids: ids, mode: mode, canonicalize: false, saved: nil, exactBaseOnly: true)
    }

    func savedPracticeCandidates(_ sources: [SavedPracticeSource], mode: DictionaryMode) throws -> [WordCardCandidate] {
        let unique = Dictionary(grouping: sources, by: \.entryID).compactMapValues { $0.count == 1 ? $0.first : nil }
        return try candidates(ids: sources.map(\.entryID), mode: mode, canonicalize: true, saved: unique)
    }

    private func candidates(ids: [Int64], mode: DictionaryMode, canonicalize: Bool,
                            saved: [Int64: SavedPracticeSource]?, exactBaseOnly: Bool = false) throws -> [WordCardCandidate] {
        guard !ids.isEmpty else { return [] }
        let partnerCol = Self.exampleColumn(for: mode.partner)
        let baseExCol = Self.exampleColumn(for: mode.base)
        let baseLang = mode.base.rawValue
        let bridge = Self.conceptBridge(base: mode.base)
        let rankCol = Self.learnRankColumn(for: mode)
        let clozeCol = mode.partner == .english ? "en_cloze" : "ru_cloze"
        // Resolve the saved side and the practice side in the same read. Include the
        // extra projection only for Saved, leaving ordinary review queries unchanged.
        let savedColumns = saved == nil ? "" : """
            , req.lang, req.headword,
              \(Self.previewColumn(entry: "req", limit: 4, baseCode: baseLang))
            """
        let exactBaseClause = exactBaseOnly ? "AND req.lang = '\(baseLang)' AND req.id = e.id" : ""
        var allRows: [WordCardCandidate] = []
        var seenIds = Set<Int64>()

        for chunkStart in stride(from: 0, to: ids.count, by: 400) {
            let chunk = Array(ids[chunkStart..<min(chunkStart + 400, ids.count)])
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            let sql = """
            SELECT req.id, e.lang, e.headword, e.pos, e.frequency, e.topic,
                   \(Self.previewColumn(entry: "e", limit: 4, fixedPartner: true)) AS preview,
                   (SELECT \(baseExCol) FROM examples ex WHERE ex.entry_id = \(bridge) LIMIT 1) AS ex_tg,
                   (SELECT \(partnerCol) FROM examples ex WHERE ex.entry_id = \(bridge) LIMIT 1) AS ex_partner,
                   e.\(rankCol) AS learn_rank,
                   e.id AS canonical_tg_id,
                   \(Self.previewColumn(entry: "e", limit: 3, fixedPartner: true)) AS preview_ru,
                   cc.en_cloze, cc.ru_cloze, cc.tg_sentence, cc.hint_en, cc.hint_ru,
                   cc.accepted_en, cc.accepted_ru, cc.difficulty,
                   cc.uz_cloze, cc.hint_uz, cc.accepted_uz
                   \(savedColumns)
            FROM entries req
            JOIN entries e ON e.id = CASE
                WHEN req.lang = '\(baseLang)' THEN req.id
                ELSE (
                    SELECT t.to_id FROM translations t
                    JOIN entries pe ON pe.id = t.to_id
                    WHERE t.from_id = req.id AND pe.lang = '\(baseLang)'
                    ORDER BY t.position ASC LIMIT 1
                )
            END
            LEFT JOIN cloze_cards cc ON cc.id = (
                SELECT cc2.id FROM cloze_cards cc2
                WHERE cc2.entry_id = \(bridge) AND cc2.\(clozeCol) IS NOT NULL
                ORDER BY cc2.difficulty ASC, cc2.id ASC
                LIMIT 1
            )
            WHERE req.id IN (\(placeholders))
            \(exactBaseClause)
            ORDER BY (e.\(rankCol) IS NULL) ASC, e.\(rankCol) ASC, e.frequency DESC, req.id ASC
            """
            var bindings: [SQLiteValue] = [.text(mode.partner.rawValue), .text("ru")]
            if saved != nil { bindings.append(.text(mode.partner.rawValue)) }
            chunk.forEach { bindings.append(.int64($0)) }

            let rows = try db.query(sql, bindings: bindings) { row -> WordCardCandidate? in
                let requested = row.int64(0)
                let source = saved?[requested]
                if saved != nil {
                    guard let source, source.lang == row.string(23),
                          source.lang == baseLang || source.lang == mode.partner.rawValue,
                          source.headword.utf8.elementsEqual(row.string(24).utf8), !source.preview.isEmpty,
                          let exactPreview = row.stringOrNil(25),
                          source.preview.utf8.elementsEqual(exactPreview.utf8) else { return nil }
                }
                let resolvedId = canonicalize ? row.int64(10) : requested
                let rank = row.intOrNil(9)
                return WordCardCandidate(
                    entryId: resolvedId,
                    language: Language(rawValue: row.string(1)) ?? .tajik,
                    headword: row.string(2),
                    preview: row.stringOrNil(6) ?? "",
                    pos: row.stringOrNil(3).flatMap(PartOfSpeech.init(rawValue:)),
                    frequency: row.int(4),
                    topic: row.stringOrNil(5),
                    exampleTg: row.stringOrNil(7),
                    examplePartner: row.stringOrNil(8),
                    partnerRank: rank,
                    isPrimaryConcept: true,
                    curriculumRank: rank,
                    previewRu: row.stringOrNil(11),
                    clozeEn: row.stringOrNil(12),
                    clozeRu: row.stringOrNil(13),
                    clozeTgSentence: row.stringOrNil(14),
                    clozeHintEn: row.stringOrNil(15),
                    clozeHintRu: row.stringOrNil(16),
                    clozeAcceptedEn: Self.splitAcceptedList(row.stringOrNil(17)),
                    clozeAcceptedRu: Self.splitAcceptedList(row.stringOrNil(18)),
                    clozeDifficulty: row.intOrNil(19),
                    clozeUz: row.stringOrNil(20),
                    clozeHintUz: row.stringOrNil(21),
                    clozeAcceptedUz: Self.splitAcceptedList(row.stringOrNil(22)),
                    savedSource: source
                )
            }
            for case let row? in rows {
                guard !row.preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                if seenIds.insert(row.entryId).inserted {
                    allRows.append(row)
                }
            }
        }
        return allRows.sorted(by: WordGameEngine.trainerOrder)
    }

    /// Curated exam pack deck (`ielts`, `toefl`, `torfl_patent`) resolved into `mode` cards.
    func examPackCandidates(examTag: String, mode: DictionaryMode, limit: Int = 150,
                            canonicalizeToBase: Bool = false) throws -> [WordCardCandidate] {
        guard hasIpaExamCols, limit > 0 else { return [] }
        let ids = try db.query(
            """
            SELECT id FROM entries
            WHERE exam_tag = ?
            ORDER BY (rank IS NULL) ASC, rank ASC, frequency DESC, id ASC
            LIMIT ?
            """,
            bindings: [.text(examTag), .int64(Int64(limit * 2))]
        ) { $0.int64(0) }
        guard !ids.isEmpty else { return [] }
        return Array(try learningCandidates(forEntryIds: ids, mode: mode, canonicalizeToTajik: canonicalizeToBase).prefix(limit))
    }

    func topTajikHeadwords(limit: Int = 50) throws -> [String] {
        try db.query(
            "SELECT headword FROM entries WHERE lang = 'tg' ORDER BY frequency DESC, id ASC LIMIT ?",
            bindings: [.int64(Int64(limit))]
        ) { $0.string(0) }
    }
}
