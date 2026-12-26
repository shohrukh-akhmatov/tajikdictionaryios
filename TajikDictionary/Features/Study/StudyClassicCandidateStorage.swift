import Foundation
import SwiftData

/// Read only the vetted dictionary candidates for this mount. A missing row
/// is eligible for creation by the separate owned writer only after every
/// relevant bounded read succeeds. Duplicate IDs are never treated as absent.
@MainActor
enum StudyClassicCandidateStorage {
    static let maximumCandidates = 450
    static let batchSize = 32

    enum ReadError: Error, Equatable {
        case invalidCandidates
        case incompleteRead
    }

    struct CandidateRows: Equatable {
        let progress: StudyStoredProgress?
        let favorite: StudyStoredFavorite?
    }

    struct Snapshot {
        fileprivate let candidates: [Int64: CandidateRows]

        /// Nil means excluded (duplicate in either table) or never queried.
        /// Only a nonnil value can establish that its optional rows are absent.
        func rows(for entryID: Int64) -> CandidateRows? {
            candidates[entryID]
        }
    }

    private static func validate(_ ids: [Int64]) throws {
        guard ids.count <= maximumCandidates, Set(ids).count == ids.count,
              ids.allSatisfy(FavoriteEntryFingerprint.isValidID) else {
            throw ReadError.invalidCandidates
        }
    }

    static func read(container: ModelContainer, candidateIDs: [Int64]) throws -> Snapshot {
        try validate(candidateIDs)
        guard !candidateIDs.isEmpty else { return Snapshot(candidates: [:]) }

        // No ambient context changes, autosave, writes, model objects in the
        // result, or query beyond the bounded candidate ID sets.
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return try read(candidateIDs: candidateIDs, fetchProgress: { ids, limit in
            var query = FetchDescriptor<FlashcardProgress>(
                predicate: #Predicate<FlashcardProgress> { row in ids.contains(row.entryId) })
            query.fetchLimit = limit
            let rows = try context.fetch(query)
            guard rows.count < limit else { throw ReadError.incompleteRead }
            return rows.map(StudyStoredProgress.init)
        }, fetchFavorites: { ids, limit in
            var query = FetchDescriptor<FavoriteItem>(
                predicate: #Predicate<FavoriteItem> { row in ids.contains(row.entryId) })
            query.fetchLimit = limit
            let rows = try context.fetch(query)
            guard rows.count < limit else { throw ReadError.incompleteRead }
            return rows.map(StudyStoredFavorite.init)
        })
    }

    /// Same bounded assembly used by the real queries. The injected read
    /// boundary allows testing ambiguous legacy rows even though new SwiftData
    /// stores declare entryId unique and may upsert duplicate inserts.
    static func read(candidateIDs: [Int64],
                     fetchProgress: ([Int64], Int) throws -> [StudyStoredProgress],
                     fetchFavorites: ([Int64], Int) throws -> [StudyStoredFavorite]) throws -> Snapshot {
        try validate(candidateIDs)
        var result: [Int64: CandidateRows] = [:]
        for offset in stride(from: 0, to: candidateIDs.count, by: batchSize) {
            let ids = Array(candidateIDs[offset..<min(offset + batchSize, candidateIDs.count)])
            let requested = Set(ids)

            // Include one sentinel beyond two rows per requested ID. If
            // saturated, a truncated batch cannot prove absence for any ID.
            let limit = 2 * ids.count + 1
            let progress = try fetchProgress(ids, limit)
            guard progress.count < limit else { throw ReadError.incompleteRead }
            let favorites = try fetchFavorites(ids, limit)
            guard favorites.count < limit else { throw ReadError.incompleteRead }

            var excluded = Set<Int64>()
            var progressByID: [Int64: StudyStoredProgress] = [:]
            var favoriteByID: [Int64: StudyStoredFavorite] = [:]
            for row in progress {
                let id = row.evidence.entryID
                guard requested.contains(id) else { throw ReadError.incompleteRead }
                if progressByID[id] != nil { excluded.insert(id) }
                else { progressByID[id] = row }
            }
            for row in favorites {
                let id = row.entryID
                guard requested.contains(id) else { throw ReadError.incompleteRead }
                if favoriteByID[id] != nil { excluded.insert(id) }
                else { favoriteByID[id] = row }
            }

            for id in ids where !excluded.contains(id) {
                result[id] = CandidateRows(progress: progressByID[id], favorite: favoriteByID[id])
            }
        }
        // No partial snapshot escapes when any batch is undecidable.
        return Snapshot(candidates: result)
    }
}
