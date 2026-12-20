import SwiftUI

struct ReadingTarget: Identifiable {
    let id = UUID()
    let word: String
}

struct ReaderAllowanceLabel: View {
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if let left = settings.remaining(.translations, now: context.date) {
                Text("Tap to translate · \(left) of 20 left today")
            } else {
                Text("Tap to translate · Unlimited")
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(AppTheme.accent)
    }
}

extension DictionaryRepository {
    // Search also returns prefix and fuzzy suggestions. Only translate exact words
    // or recognized inflections, so an unrelated suggestion never costs a tap.
    static func readingHit(_ outcome: SearchOutcome) -> SearchResult? {
        let key = TextNormalizer.searchKey(outcome.query)
        if let exact = outcome.results.first(where: { TextNormalizer.searchKey($0.headword) == key }) {
            return exact
        }
        return outcome.matchType == .stem ? outcome.results.first : nil
    }

    func readingTranslation(_ query: String, mode: DictionaryMode) throws -> (EntryDetail, String)? {
        var modes = [mode]
        if !mode.languages.contains(.english), query.contains(where: { $0.isASCII && $0.isLetter }) {
            modes.append(mode.base == .uzbek ? .uzEn : .tjEn)
        }
        let initial = try search(query: query, mode: mode, limit: 5)
        if let suggested = initial.suggestedMode, !modes.contains(suggested) {
            modes.append(suggested)
        }
        for candidate in modes {
            let outcome = candidate == mode ? initial : try search(query: query, mode: candidate, limit: 5)
            guard let hit = Self.readingHit(outcome),
                  let detail = try detail(id: hit.id, mode: candidate) else { continue }
            let target = candidate.translationTarget(for: hit.language)
            let summary = (detail.translations[target] ?? []).map(\.headword)
                .filter { !$0.isEmpty }.prefix(4).joined(separator: ", ")
            if !summary.isEmpty { return (detail, summary) }
        }
        return nil
    }
}
