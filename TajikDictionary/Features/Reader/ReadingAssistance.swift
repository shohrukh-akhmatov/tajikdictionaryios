import SwiftUI

struct ReadingTarget: Identifiable {
    let id = UUID()
    let word: String
}

struct ReaderAllowanceLabel: View {
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if settings.allowanceStorageUnavailable(.translations, now: context.date) {
                Text(AppLanguage.localized("Today's translation allowance is unavailable."))
            } else if let left = settings.remaining(.translations, now: context.date) {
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
    static func readingHit(_ outcome: SearchOutcome, mode: DictionaryMode,
                           sourceLanguage: Language? = nil) -> SearchResult? {
        ReaderPairLookup.hit(outcome, mode: mode, sourceLanguage: sourceLanguage)
    }

    func readingTranslation(_ query: String, mode: DictionaryMode,
                            sourceLanguage: Language? = nil) throws -> (EntryDetail, String)? {
        let initial = try search(query: query, mode: mode, limit: 5)
        guard let hit = Self.readingHit(initial, mode: mode, sourceLanguage: sourceLanguage),
              let detail = try detail(id: hit.id, mode: mode),
              let summary = ReaderPairLookup.translation(for: detail, hit: hit, mode: mode) else { return nil }
        return (detail, summary)
    }
}
