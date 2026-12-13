import Foundation
import Observation

@MainActor
@Observable
final class SearchViewModel {
    private let repository: DictionaryRepository
    private var searchTask: Task<Void, Never>?

    var query: String = "" {
        didSet { scheduleSearch() }
    }

    var outcome: SearchOutcome = .empty
    var wordOfTheDay: (entry: Entry, preview: String)?
    private var cachedWordOfTheDay: (entry: Entry, previews: [DictionaryMode: String])?

    init(repository: DictionaryRepository) {
        self.repository = repository
    }

    func refreshWordOfTheDay(mode: DictionaryMode) async {
        if let cached = cachedWordOfTheDay {
            wordOfTheDay = (cached.entry, cached.previews[mode] ?? "")
            return
        }
        do {
            guard let entry = try await repository.wordOfTheDay() else {
                wordOfTheDay = nil
                return
            }
            var previews: [DictionaryMode: String] = [:]
            for m in DictionaryMode.allCases {
                previews[m] = (try? await repository.preview(id: entry.id, mode: m)) ?? ""
            }
            cachedWordOfTheDay = (entry, previews)
            wordOfTheDay = (entry, previews[mode] ?? "")
        } catch {
            wordOfTheDay = nil
        }
    }

    func runSearchNow(mode: DictionaryMode) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            outcome = .empty
            return
        }
        let activeQuery = query
        do {
            let res = try await repository.search(query: activeQuery, mode: mode)
            if query == activeQuery {
                outcome = res
            }
        } catch {
            if query == activeQuery {
                outcome = .empty
            }
        }
    }

    func onModeChanged(_ mode: DictionaryMode) {
        scheduleSearch(currentMode: mode)
        Task { await refreshWordOfTheDay(mode: mode) }
    }

    private func scheduleSearch(currentMode: DictionaryMode? = nil) {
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
