import Foundation
import Observation
import UIKit

struct ExplorePicturedWord {
    struct Scope: Equatable {
        let entryID: Int64
        let civilDay: Int
        let mode: DictionaryMode
    }

    let entry: Entry
    let image: UIImage
    let preview: String
    let civilDay: Int
    let mode: DictionaryMode

    var scope: Scope { Scope(entryID: entry.id, civilDay: civilDay, mode: mode) }

    // DictionaryRepository.preview uses the partner language for the exact Tajik entry.
    var previewLanguage: Language { mode.partner }

    static func allowsMeaning(immersion: ImmersionMode, language: Language, revealed: Bool) -> Bool {
        immersion != .immersion || language == .english || revealed
    }

    /// Pair the exact selected dictionary entry with the actual decoded picture.
    static func firstDecoded(
        candidates: [Entry],
        catalog: WordImageCatalog,
        decode: (String) -> UIImage?
    ) -> (entry: Entry, image: UIImage)? {
        for entry in candidates where entry.language == .tajik {
            if let key = catalog.imageKey(for: .tajik, headword: entry.headword),
               let image = decode(key) {
                return (entry, image)
            }
        }
        return nil
    }
}

/// A completed result is actionable only for this exact query, mode activation, and request.
struct SearchFrameReceipt: Equatable {
    static let maximumQueryBytes = DictionarySearchQueryBudget.maximumBytes

    static func permitsQuery(_ query: String) -> Bool {
        DictionarySearchQueryBudget.admits(query)
    }

    let generation: UUID
    let queryBytes: Data
    let mode: DictionaryMode
    let modeActivation: UUID

    func matches(query: String, mode: DictionaryMode, modeActivation: UUID) -> Bool {
        Self.permitsQuery(query) && queryBytes == Data(query.utf8) && self.mode == mode && self.modeActivation == modeActivation
    }
}

struct CompletedSearchFrame {
    let receipt: SearchFrameReceipt
    let outcome: SearchOutcome
}

/// A read-only phrase disclosure belongs to an exact search/frame/visit.
/// Neither the expression ID nor the optional base witness can navigate.
struct SearchPhraseSelection: Equatable {
    let visit: UUID
    let receipt: SearchFrameReceipt
    let hit: SearchPhraseHit

    func admits(frame: CompletedSearchFrame?, currentVisit: UUID) -> Bool {
        guard currentVisit == visit, let frame, frame.receipt == receipt else { return false }
        return frame.outcome.phraseHits.contains(hit)
    }
}

@MainActor
@Observable
final class SearchViewModel {
    private let repository: DictionaryRepository
    private(set) var request: SearchFrameReceipt?
    private(set) var completedFrame: CompletedSearchFrame?
    private(set) var failedReceipt: SearchFrameReceipt?

    func isRepository(_ current: DictionaryRepository?) -> Bool {
        guard let current else { return false }
        return repository === current
    }

    func currentFrame(query: String, mode: DictionaryMode, modeActivation: UUID) -> CompletedSearchFrame? {
        guard let frame = completedFrame, frame.receipt == request,
              frame.receipt.matches(query: query, mode: mode, modeActivation: modeActivation) else { return nil }
        return frame
    }

    func admits(_ receipt: SearchFrameReceipt, query: String, mode: DictionaryMode, modeActivation: UUID) -> Bool {
        currentFrame(query: query, mode: mode, modeActivation: modeActivation)?.receipt == receipt
    }
    private(set) var wordOfTheDay: ExplorePicturedWord?
    private var wordRevision = 0
    private var cachedDay: Int?
    private var cachedWordOfTheDay: (entry: Entry, image: UIImage, previews: [DictionaryMode: String])?

    init(repository: DictionaryRepository) {
        self.repository = repository
    }

    func refreshWordOfTheDay(mode: DictionaryMode) async {
        guard !Task.isCancelled else { return }
        wordRevision += 1
        let revision = wordRevision
        let day = SettingsStore.todayEpochDay()
        if cachedDay == day, let cached = cachedWordOfTheDay {
            wordOfTheDay = ExplorePicturedWord(
                entry: cached.entry, image: cached.image, preview: cached.previews[mode] ?? "",
                civilDay: day, mode: mode
            )
            return
        }
        // Don't leave a prior-day or prior-direction card actionable while the new pair loads.
        wordOfTheDay = nil
        do {
            let catalog = WordImageCatalog.shared
            let candidates = try await repository.explorePictureCandidates(civilDay: day, imageCatalog: catalog)
            guard revision == wordRevision, !Task.isCancelled, SettingsStore.todayEpochDay() == day else { return }
            guard let pictured = ExplorePicturedWord.firstDecoded(
                candidates: candidates, catalog: catalog, decode: catalog.decodedExploreImage(forKey:)
            ) else { return }
            var previews: [DictionaryMode: String] = [:]
            for m in DictionaryMode.allCases {
                guard revision == wordRevision, !Task.isCancelled else { return }
                previews[m] = (try? await repository.preview(id: pictured.entry.id, mode: m)) ?? ""
            }
            guard revision == wordRevision, !Task.isCancelled, SettingsStore.todayEpochDay() == day else { return }
            cachedDay = day
            cachedWordOfTheDay = (pictured.entry, pictured.image, previews)
            wordOfTheDay = ExplorePicturedWord(
                entry: pictured.entry, image: pictured.image, preview: previews[mode] ?? "",
                civilDay: day, mode: mode
            )
        } catch {
            // This optional card cannot suppress rest of Explore on a missing database.
            guard revision == wordRevision, !Task.isCancelled else { return }
            wordOfTheDay = nil
        }
    }

    /// Call before the debounce, even if the next query is empty.
    func beginSearch(query: String, mode: DictionaryMode, modeActivation: UUID) -> SearchFrameReceipt {
        let admitted = SearchFrameReceipt.permitsQuery(query)
        let receipt = SearchFrameReceipt(generation: UUID(), queryBytes: admitted ? Data(query.utf8) : Data(),
                                         mode: mode, modeActivation: modeActivation)
        // Oversized edits retire the previous frame before any copy, normalization or SQL.
        // The rejected placeholder receipt is never current and cannot run a query.
        request = admitted ? receipt : nil
        completedFrame = nil
        failedReceipt = nil
        return receipt
    }

    func runSearchNow(_ receipt: SearchFrameReceipt) async {
        guard !Task.isCancelled, receipt == request,
              receipt.queryBytes.count <= SearchFrameReceipt.maximumQueryBytes,
              let query = String(data: receipt.queryBytes, encoding: .utf8),
              !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            let res = try await repository.search(query: query, mode: receipt.mode)
            guard receipt == request, !Task.isCancelled else { return }
            completedFrame = CompletedSearchFrame(receipt: receipt, outcome: res)
        } catch {
            guard receipt == request, !Task.isCancelled else { return }
            failedReceipt = receipt
        }
    }
}
