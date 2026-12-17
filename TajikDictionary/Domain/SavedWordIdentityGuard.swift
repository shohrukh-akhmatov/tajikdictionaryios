import Foundation

/// Authoritative snapshot of the active learner profile generation in `SettingsStore`.
/// Used to fence asynchronous and UI saved-word actions against profile switches (including `A -> B -> A`).
struct ProfileActivationToken: Codable, Equatable, Hashable, Sendable {
    let storeInstanceID: String
    let profileID: String
    let generation: Int64

    var isWellFormed: Bool {
        generation > 0 && !profileID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Candidate row from the live dictionary database evaluated against a saved word snapshot.
struct SavedWordCandidate: Equatable, Sendable {
    let entryID: Int64
    let lang: String
    let headword: String
    let preview: String
    let meanings: [String]

    init(
        entryID: Int64,
        lang: String,
        headword: String,
        preview: String,
        meanings: [String] = []
    ) {
        self.entryID = entryID
        self.lang = lang
        self.headword = headword
        self.preview = preview
        self.meanings = meanings
    }
}

/// Read-only snapshot of a saved word's preserved flashcard review progress.
struct SavedWordReviewSummary: Equatable, Sendable {
    let repetitions: Int
    let intervalDays: Int
    let nextReviewAt: Date
    let masteryStage: Int
    let lapses: Int
    let isKnownSkipped: Bool

    init(
        repetitions: Int,
        intervalDays: Int,
        nextReviewAt: Date,
        masteryStage: Int = 0,
        lapses: Int = 0,
        isKnownSkipped: Bool = false
    ) {
        self.repetitions = repetitions
        self.intervalDays = intervalDays
        self.nextReviewAt = nextReviewAt
        self.masteryStage = masteryStage
        self.lapses = lapses
        self.isKnownSkipped = isKnownSkipped
    }
}

/// Saved word metadata captured from `FavoriteItem` / `FlashcardProgress` for identity verification.
struct SavedWordSnapshotInput: Equatable, Sendable {
    let entryID: Int64
    let lang: String
    let headword: String
    let preview: String
    let reviewSummary: SavedWordReviewSummary?

    init(
        entryID: Int64,
        lang: String,
        headword: String,
        preview: String,
        reviewSummary: SavedWordReviewSummary? = nil
    ) {
        self.entryID = entryID
        self.lang = lang
        self.headword = headword
        self.preview = preview
        self.reviewSummary = reviewSummary
    }
}

/// Reason a saved word could not be safely verified against the live dictionary.
enum UnresolvedSavedWordReason: Equatable, Sendable {
    case missingEntry
    case senseMismatch
    case ambiguousHomograph
    case missingSavedMeaning
}

/// Read-only snapshot presented when opening a saved word cannot prove the exact same dictionary sense.
struct UnresolvedSavedWordSnapshot: Identifiable, Equatable, Sendable {
    var id: Int64 { entryID }
    let entryID: Int64
    let lang: String
    let headword: String
    let savedMeaning: String
    let reason: UnresolvedSavedWordReason
    let reviewSummary: SavedWordReviewSummary?
}

/// Outcome of verifying a saved word against live dictionary candidates.
enum SavedWordResolution: Equatable, Sendable {
    case verified(entryID: Int64)
    case unresolvedSnapshot(UnresolvedSavedWordSnapshot)
}

/// Outcome of evaluating a user tap on a saved word fenced by `ProfileActivationToken`.
enum SavedWordTapDecision: Equatable, Sendable {
    case openVerified(entryID: Int64)
    case showUnresolvedSnapshot(UnresolvedSavedWordSnapshot)
    case rejectedStaleProfile
}

/// Pure-Foundation identity verifier and profile-generation fence for saved words.
enum SavedWordIdentityGuard {
    static func canonicalLanguage(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Canonicalizes a headword or gloss while preserving distinct alphabet letters (such as Tajik `қ`/`к`, `ғ`/`г`).
    static func canonicalHeadword(_ raw: String) -> String {
        raw.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }

    static func meaningClauses(_ raw: String) -> Set<String> {
        let separators = CharacterSet(charactersIn: ",;")
        let parts = raw.components(separatedBy: separators)
        var clauses = Set<String>()
        for part in parts {
            let normalized = canonicalHeadword(part)
            if !normalized.isEmpty {
                clauses.insert(normalized)
            }
        }
        return clauses
    }

    /// Verifies whether `saved.entryID` still proves the exact same sense among `candidates`.
    /// Requires canonical headword match, language/direction match, saved meaning match, and no ambiguous homograph collision.
    static func resolve(
        saved: SavedWordSnapshotInput,
        candidates: [SavedWordCandidate]
    ) -> SavedWordResolution {
        let savedLang = canonicalLanguage(saved.lang)
        let savedHeadword = canonicalHeadword(saved.headword)
        let savedFullMeaning = canonicalHeadword(saved.preview)
        let savedClauses = meaningClauses(saved.preview)

        guard !savedLang.isEmpty, !savedHeadword.isEmpty, !savedClauses.isEmpty else {
            return .unresolvedSnapshot(
                makeSnapshot(saved: saved, reason: .missingSavedMeaning)
            )
        }

        let idMatches = candidates.filter { $0.entryID == saved.entryID }
        guard !idMatches.isEmpty else {
            return .unresolvedSnapshot(
                makeSnapshot(saved: saved, reason: .missingEntry)
            )
        }
        guard idMatches.count == 1, let direct = idMatches.first else {
            return .unresolvedSnapshot(
                makeSnapshot(saved: saved, reason: .ambiguousHomograph)
            )
        }

        guard canonicalLanguage(direct.lang) == savedLang,
              canonicalHeadword(direct.headword) == savedHeadword,
              meaningMatches(savedClauses: savedClauses, savedFull: savedFullMeaning, candidate: direct) else {
            return .unresolvedSnapshot(
                makeSnapshot(saved: saved, reason: .senseMismatch)
            )
        }

        let competingMatches = candidates.filter { candidate in
            candidate.entryID != saved.entryID
                && canonicalLanguage(candidate.lang) == savedLang
                && canonicalHeadword(candidate.headword) == savedHeadword
                && meaningMatches(savedClauses: savedClauses, savedFull: savedFullMeaning, candidate: candidate)
        }
        if !competingMatches.isEmpty {
            return .unresolvedSnapshot(
                makeSnapshot(saved: saved, reason: .ambiguousHomograph)
            )
        }

        return .verified(entryID: saved.entryID)
    }

    /// Evaluates a saved-word tap fenced by a captured `ProfileActivationToken`.
    /// Stale taps (including after an `A -> B -> A` switch) return `.rejectedStaleProfile`.
    static func evaluateTap(
        saved: SavedWordSnapshotInput,
        candidates: [SavedWordCandidate],
        capturedToken: ProfileActivationToken,
        currentToken: ProfileActivationToken
    ) -> SavedWordTapDecision {
        guard capturedToken == currentToken else {
            return .rejectedStaleProfile
        }
        switch resolve(saved: saved, candidates: candidates) {
        case .verified(let entryID):
            return .openVerified(entryID: entryID)
        case .unresolvedSnapshot(let snapshot):
            return .showUnresolvedSnapshot(snapshot)
        }
    }

    private static func meaningMatches(
        savedClauses: Set<String>,
        savedFull: String,
        candidate: SavedWordCandidate
    ) -> Bool {
        guard !savedClauses.isEmpty, !savedFull.isEmpty else { return false }
        let candidatePreviewFull = canonicalHeadword(candidate.preview)
        if !candidatePreviewFull.isEmpty && candidatePreviewFull == savedFull {
            return true
        }
        var candidateClauses = meaningClauses(candidate.preview)
        for meaning in candidate.meanings {
            candidateClauses.formUnion(meaningClauses(meaning))
        }
        guard !candidateClauses.isEmpty else { return false }
        return savedClauses.isSubset(of: candidateClauses)
    }

    private static func makeSnapshot(
        saved: SavedWordSnapshotInput,
        reason: UnresolvedSavedWordReason
    ) -> UnresolvedSavedWordSnapshot {
        UnresolvedSavedWordSnapshot(
            entryID: saved.entryID,
            lang: saved.lang,
            headword: saved.headword,
            savedMeaning: saved.preview,
            reason: reason,
            reviewSummary: saved.reviewSummary
        )
    }
}
