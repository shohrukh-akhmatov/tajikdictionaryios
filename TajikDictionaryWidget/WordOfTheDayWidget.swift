import AppIntents
import Foundation
import SQLite3
import SwiftUI
import WidgetKit

struct WordOfTheDayWidgetEntry: TimelineEntry {
    let date: Date
    let entryId: Int64
    let headword: String
    let previewRu: String
    let previewEn: String
    let previewUz: String
    /// Interactive card only: translation side is showing.
    var revealed: Bool = false
}

/// Tiny shared state for the iOS 17 interactive card widget (flip / next buttons).
/// Intents run inside the widget extension process, so `UserDefaults.standard` is sufficient.
enum WidgetCardState {
    static let revealedKey = "widget_card_revealed"
    static let offsetKey = "widget_card_offset"
    static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: "group.com.shohlabs.langlearn") ?? .standard
    }

    static var revealed: Bool {
        get { sharedDefaults.bool(forKey: revealedKey) }
        set { sharedDefaults.set(newValue, forKey: revealedKey) }
    }

    static var offset: Int {
        get { sharedDefaults.integer(forKey: offsetKey) }
        set { sharedDefaults.set(newValue, forKey: offsetKey) }
    }

}

struct FlipWidgetCardIntent: AppIntent {
    static let title: LocalizedStringResource = "Flip card"
    static let description = IntentDescription("Reveal or hide the translation on the word card.")

    func perform() async throws -> some IntentResult {
        WidgetCardState.revealed.toggle()
        WidgetCenter.shared.reloadTimelines(ofKind: "InteractiveWordCardWidget")
        return .result()
    }
}

struct NextWidgetCardIntent: AppIntent {
    static let title: LocalizedStringResource = "Next card"
    static let description = IntentDescription("Show the next word on the card.")

    func perform() async throws -> some IntentResult {
        WidgetCardState.offset += 1
        WidgetCardState.revealed = false
        WidgetCenter.shared.reloadTimelines(ofKind: "InteractiveWordCardWidget")
        return .result()
    }
}

private enum WidgetDictionaryLoader {
    static func wordOfTheDay(for date: Date = .now, cardOffset: Int = 0) -> WordOfTheDayWidgetEntry {
        let fallback = WordOfTheDayWidgetEntry(
            date: date,
            entryId: 1,
            headword: "салом",
            previewRu: "привет",
            previewEn: "hello",
            previewUz: "salom"
        )
        guard let url = Bundle.main.url(forResource: "dictionary", withExtension: "sqlite") else {
            return fallback
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            return fallback
        }
        defer { sqlite3_close(db) }

        var countStmt: OpaquePointer?
        var count = 0
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM entries WHERE lang = 'tg' AND frequency >= 50", -1, &countStmt, nil) == SQLITE_OK {
            if sqlite3_step(countStmt) == SQLITE_ROW {
                count = Int(sqlite3_column_int64(countStmt, 0))
            }
        }
        sqlite3_finalize(countStmt)
        guard count > 0 else { return fallback }

        let calendar = Calendar(identifier: .gregorian)
        let startOfDay = calendar.startOfDay(for: date)
        let daysSinceEpoch = Int(floor(startOfDay.timeIntervalSince1970 / 86_400))
        let offset = (((daysSinceEpoch + cardOffset) % count) + count) % count

        var entryId: Int64 = 1
        var headword = "салом"
        var entryStmt: OpaquePointer?
        if sqlite3_prepare_v2(
            db,
            "SELECT id, headword FROM entries WHERE lang = 'tg' AND frequency >= 50 ORDER BY id LIMIT 1 OFFSET ?",
            -1,
            &entryStmt,
            nil
        ) == SQLITE_OK {
            sqlite3_bind_int64(entryStmt, 1, Int64(offset))
            if sqlite3_step(entryStmt) == SQLITE_ROW {
                entryId = sqlite3_column_int64(entryStmt, 0)
                if let cStr = sqlite3_column_text(entryStmt, 1) {
                    headword = String(cString: cStr)
                }
            }
        }
        sqlite3_finalize(entryStmt)

        let ru = preview(db: db, entryId: entryId, partnerLang: "ru")
        let en = preview(db: db, entryId: entryId, partnerLang: "en")
        let uz = preview(db: db, entryId: entryId, partnerLang: "uz")
        return WordOfTheDayWidgetEntry(date: date, entryId: entryId, headword: headword, previewRu: ru, previewEn: en, previewUz: uz)
    }

    private static func preview(db: OpaquePointer, entryId: Int64, partnerLang: String) -> String {
        let sql = """
        SELECT group_concat(h, ', ') FROM (
            SELECT t2.headword AS h FROM translations t
            JOIN entries t2 ON t2.id = t.to_id
            WHERE t.from_id = ? AND t2.lang = ?
            ORDER BY t.position LIMIT 3)
        """
        var stmt: OpaquePointer?
        var out = ""
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, entryId)
            sqlite3_bind_text(stmt, 2, partnerLang, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            if sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) {
                out = String(cString: cStr)
            }
        }
        sqlite3_finalize(stmt)
        return out
    }
}

struct WordOfTheDayProvider: TimelineProvider {
    func placeholder(in context: Context) -> WordOfTheDayWidgetEntry {
        WordOfTheDayWidgetEntry(date: .now, entryId: 1, headword: "салом", previewRu: "привет", previewEn: "hello", previewUz: "salom")
    }

    func getSnapshot(in context: Context, completion: @escaping (WordOfTheDayWidgetEntry) -> Void) {
        completion(WidgetDictionaryLoader.wordOfTheDay())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WordOfTheDayWidgetEntry>) -> Void) {
        let now = Date()
        let entry = WidgetDictionaryLoader.wordOfTheDay(for: now)
        let nextDay = Calendar.current.startOfDay(for: now.addingTimeInterval(86_400))
        completion(Timeline(entries: [entry], policy: .after(nextDay)))
    }
}

struct InteractiveCardProvider: TimelineProvider {
    func placeholder(in context: Context) -> WordOfTheDayWidgetEntry {
        WordOfTheDayWidgetEntry(date: .now, entryId: 1, headword: "салом", previewRu: "привет", previewEn: "hello", previewUz: "salom")
    }

    private func currentEntry(now: Date = .now) -> WordOfTheDayWidgetEntry {
        var entry = WidgetDictionaryLoader.wordOfTheDay(for: now, cardOffset: WidgetCardState.offset)
        entry.revealed = WidgetCardState.revealed
        return entry
    }

    func getSnapshot(in context: Context, completion: @escaping (WordOfTheDayWidgetEntry) -> Void) {
        completion(currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WordOfTheDayWidgetEntry>) -> Void) {
        let now = Date()
        let nextDay = Calendar.current.startOfDay(for: now.addingTimeInterval(86_400))
        completion(Timeline(entries: [currentEntry(now: now)], policy: .after(nextDay)))
    }
}

struct WordOfTheDayWidgetView: View {
    var entry: WordOfTheDayWidgetEntry

    private var widgetHeaderLabel: String {
        let code = Locale.preferredLanguages.first?.prefix(2).lowercased() ?? "en"
        switch code {
        case "ru": return "СЛОВО ДНЯ"
        case "tg": return "КАЛИМАИ РӮЗ"
        case "uz": return "KUN SOʻZI"
        default: return "WORD OF THE DAY"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(widgetHeaderLabel)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.teal)
                Spacer()
                Text("TJ")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.teal.opacity(0.15), in: Capsule())
                    .foregroundStyle(.teal)
            }

            Text(entry.headword)
                .font(.title3.weight(.bold))
                .lineLimit(1)

            if !entry.previewRu.isEmpty {
                Text(entry.previewRu).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if !entry.previewEn.isEmpty {
                Text(entry.previewEn).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(URL(string: "zabonomuz://entry/\(entry.entryId)"))
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct InteractiveWordCardWidgetView: View {
    @Environment(\.widgetFamily) private var family
    var entry: WordOfTheDayWidgetEntry

    private var practiceLabel: String {
        let code = Locale.preferredLanguages.first?.prefix(2).lowercased() ?? "en"
        switch code {
        case "ru": return "Практика"
        case "tg": return "Машқ"
        case "uz": return "Mashq"
        default: return "Practice"
        }
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            // The extension has no current learner/privacy authority. Keep
            // the lock-screen affordance neutral, never read shared progress.
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 2) {
                    Image(systemName: "book.closed")
                        .font(.title3)
                    Text(practiceLabel)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(practiceLabel))
            .widgetURL(URL(string: "zabonomuz://practice"))
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.headword).font(.headline).lineLimit(1)
                Text(entry.previewEn.isEmpty ? entry.previewRu : entry.previewEn)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .widgetURL(URL(string: "zabonomuz://entry/\(entry.entryId)"))
        default:
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.headword).font(.headline.bold()).lineLimit(1)
                Text(entry.revealed ? (entry.previewEn.isEmpty ? entry.previewRu : entry.previewEn) : "• • •")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Button(intent: FlipWidgetCardIntent()) {
                        Text(entry.revealed ? "Hide" : "Flip")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.teal.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Button(intent: NextWidgetCardIntent()) {
                        Text("Next")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.teal.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Link(destination: URL(string: "zabonomuz://practice")!) {
                        Text("Practice 1m")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.teal.opacity(0.18), in: Capsule())
                    }
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .containerBackground(.fill.tertiary, for: .widget)
        }
    }
}

struct TajikWordOfTheDayWidget: Widget {
    let kind = "TajikWordOfTheDayWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: WordOfTheDayProvider()) { entry in
            WordOfTheDayWidgetView(entry: entry)
        }
        .configurationDisplayName("Word of the Day")
        .description("Learn a new Tajik word offline every day.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct InteractiveWordCardWidget: Widget {
    let kind = "InteractiveWordCardWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: InteractiveCardProvider()) { entry in
            InteractiveWordCardWidgetView(entry: entry)
        }
        .configurationDisplayName("Quick Practice")
        .description("Flip or browse words and open practice.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

@main
struct ZabonomuzWidgetBundle: WidgetBundle {
    var body: some Widget {
        TajikWordOfTheDayWidget()
        InteractiveWordCardWidget()
    }
}
