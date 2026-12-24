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

@MainActor
@Observable
final class SearchViewModel {
    private let repository: DictionaryRepository
    private var searchTask: Task<Void, Never>?

    var query: String = "" {
        didSet { scheduleSearch() }
    }

    var outcome: SearchOutcome = .empty
    private var completedAdQuery: String?
    private var completedAdMode: DictionaryMode?

    func hasCurrentPopulatedResults(query: String, mode: DictionaryMode) -> Bool {
        completedAdQuery == query && completedAdMode == mode &&
            outcome.suggestedMode == nil && !outcome.results.isEmpty
    }
    private(set) var wordOfTheDay: ExplorePicturedWord?
    private var searchRevision = 0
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

    func runSearchNow(mode: DictionaryMode) async {
        guard !Task.isCancelled else { return }
        searchRevision += 1
        completedAdQuery = nil
        completedAdMode = nil
        let revision = searchRevision
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            outcome = .empty
            return
        }
        let activeQuery = query
        do {
            let res = try await repository.search(query: activeQuery, mode: mode)
            if revision == searchRevision, !Task.isCancelled, query == activeQuery {
                outcome = res
                completedAdQuery = activeQuery
                completedAdMode = mode
            }
        } catch {
            if revision == searchRevision, !Task.isCancelled, query == activeQuery {
                outcome = .empty
            }
        }
    }

    func onModeChanged(_ mode: DictionaryMode) {
        scheduleSearch(currentMode: mode)
        Task { await refreshWordOfTheDay(mode: mode) }
    }

    private func scheduleSearch(currentMode: DictionaryMode? = nil) {
        searchRevision += 1
        completedAdQuery = nil
        completedAdMode = nil
        searchTask?.cancel()
        let currentQuery = query
        if currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            outcome = .empty
            return
        }
        guard let mode = currentMode else { return }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await runSearchNow(mode: mode)
        }
    }
}
