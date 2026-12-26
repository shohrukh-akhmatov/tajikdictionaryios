import SwiftData
import SwiftUI
import UIKit

/// Photo identity belongs to one exact loaded dictionary entry and visit.
struct DetailWordPhoto {
    let entry: Entry
    let visit: UUID
    let image: UIImage

    static func resolve(entry: Entry, visit: UUID, catalog: WordImageCatalog = .shared,
                        decode: (String) -> UIImage?) -> Self? {
        guard let key = catalog.imageKey(for: entry.language, headword: entry.headword),
              let image = decode(key) else { return nil }
        return Self(entry: entry, visit: visit, image: image)
    }

    func matches(entry: Entry, visit: UUID) -> Bool {
        self.entry == entry && self.visit == visit
    }
}

/// Public headword prefill only; no submission or authority is established here.
enum ContributionLink {
    static func blankURL(appLanguage: AppLanguage) -> URL {
        // Only the selected public UI locale is included in the HTTP query.
        // Word and direction are kept in the existing fragment.
        let code: String
        switch appLanguage {
        case .english: code = "en"
        case .russian: code = "ru"
        case .tajik: code = "tg"
        case .uzbek: code = "uz"
        }
        return URL(string: "https://jahon.web.app/contributions/?lang=\(code)")!
    }
    static func admitsPublicRoute(renderedVisit: UUID, currentVisit: UUID,
                                  sameLoad: Bool, sameDetail: Bool, foreground: Bool) -> Bool {
        renderedVisit == currentVisit && sameLoad && sameDetail && foreground
    }

    static func url(word: String, source: String, target: String, appLanguage: AppLanguage) -> URL? {
        let languages = Set(["en", "ru", "tg", "uz"])
        guard languages.contains(source), languages.contains(target), source != target,
              !word.isEmpty, word.unicodeScalars.count <= 120, word.utf8.count <= 480,
              word.utf8.elementsEqual(word.precomposedStringWithCanonicalMapping.utf8) else { return nil }
        var needsLetter = true
        for scalar in word.unicodeScalars {
            guard !scalar.properties.isDefaultIgnorableCodePoint else { return nil }
            let separator = [32, 39, 45, 0x2018, 0x2019, 0x02BB, 0x02BC].contains(Int(scalar.value))
            let letter: Bool
            let mark: Bool
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
                letter = !separator
                mark = false
            case .nonspacingMark, .spacingMark, .enclosingMark:
                letter = false
                mark = true
            default:
                letter = false
                mark = false
            }
            if needsLetter {
                guard letter else { return nil }
                needsLetter = false
            } else if separator {
                needsLetter = true
            } else if !letter && !mark { return nil }
        }
        guard !needsLetter else { return nil }
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encoded = word.addingPercentEncoding(withAllowedCharacters: safe) else { return nil }
        return URL(string: "\(blankURL(appLanguage: appLanguage).absoluteString)#word=\(encoded)&source=\(source)&target=\(target)")
    }
}

/// Related-entry previews come from the selected-pair query. Do not show
/// translated text in an unrevealed immersion/bridge view or invent a fallback.
enum EntryDetailRelatedPreview {
    static func text(_ value: String, translationsVisible: Bool) -> String? {
        guard translationsVisible else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func selectedTranslations(_ translations: [Language: [Translation]], target: Language) -> [Translation] {
        (translations[target] ?? []).filter { $0.language == target }.sorted { $0.position < $1.position }
    }

    /// A selected-language gloss can be useful even when it was not aligned to
    /// a particular meaning. Offer it once as a general hint only if the
    /// ordinary selected-target translation group is absent.
    static func generalHints(senses: [LexicalSense], target: Language,
                             hasSelectedTranslations: Bool) -> [String] {
        guard !hasSelectedTranslations else { return [] }
        var seen = Set<Data>()
        var hints: [String] = []
        for sense in senses {
            guard let raw = sense.glosses[target.rawValue]?.gloss,
                  let hint = text(raw, translationsVisible: true),
                  seen.insert(Data(hint.utf8)).inserted else { continue }
            hints.append(hint)
            if hints.count == 6 { break }
        }
        return hints
    }
}

private struct ExplainSentenceTarget: Identifiable {
    let id = UUID()
    let text: String
    let language: Language
}

enum EntryDetailWriteError: Error, Equatable, Sendable {
    case notAttempted
    case saveUnconfirmed
}

enum EntryDetailFavoriteResult: Equatable, Sendable {
    case saved
    case removed
}

enum EntryDetailQueueResult: Equatable, Sendable {
    case queued(WordProgressSnapshot)
    case alreadyQueuedPreserved(WordProgressSnapshot)
}

enum EntryDetailMarkKnownResult: Equatable, Sendable {
    case markedKnown(WordProgressSnapshot)
    case alreadyKnown(WordProgressSnapshot)
}

/// Immutable owner/store/mode/route receipt captured at action time.
/// Uses registered container identity only; never opens a store or reads bindings.
struct EntryDetailActionReceipt: Equatable, Sendable {
    let settingsID: ObjectIdentifier
    let profileIDBytes: Data
    let profileCreatedAtMs: Int64
    let role: ProfileKind
    let activation: UUID
    let contextID: ObjectIdentifier
    let containerID: ObjectIdentifier
    let dictionaryMode: DictionaryMode
    let dictionaryModeActivation: UUID
    let studyMode: DictionaryMode
    let practiceSessionID: UUID
    let routeEntryID: Int64
    let routeVisitID: UUID

    var profileID: String { String(decoding: profileIDBytes, as: UTF8.self) }

    @MainActor
    static func capture(
        settings: SettingsStore,
        context: ModelContext,
        mountedOrigin: SavedWordProfileOrigin?,
        routeEntryID: Int64,
        routeVisitID: UUID
    ) -> Self? {
        let matches = settings.profiles.filter { $0.id.utf8.elementsEqual(settings.activeProfileId.utf8) }
        guard matches.count == 1,
              let profile = matches.first,
              let mountedOrigin,
              mountedOrigin.profileID.utf8.elementsEqual(profile.id.utf8),
              mountedOrigin.activation == settings.savedWordActivation,
              mountedOrigin.containerID == ObjectIdentifier(context.container),
              settings.registeredModelContainerID(for: profile.id) == mountedOrigin.containerID
        else { return nil }
        return .init(
            settingsID: ObjectIdentifier(settings),
            profileIDBytes: Data(profile.id.utf8),
            profileCreatedAtMs: profile.createdAtMs,
            role: profile.kind,
            activation: mountedOrigin.activation,
            contextID: ObjectIdentifier(context),
            containerID: mountedOrigin.containerID,
            dictionaryMode: settings.mode,
            dictionaryModeActivation: settings.dictionaryModeActivation,
            studyMode: settings.studyMode,
            practiceSessionID: settings.practiceSessionID,
            routeEntryID: routeEntryID,
            routeVisitID: routeVisitID
        )
    }

    @MainActor
    func isCurrent(
        settings: SettingsStore,
        context: ModelContext,
        mountedOrigin: SavedWordProfileOrigin?,
        routeEntryID: Int64,
        routeVisitID: UUID
    ) -> Bool {
        self == Self.capture(
            settings: settings,
            context: context,
            mountedOrigin: mountedOrigin,
            routeEntryID: routeEntryID,
            routeVisitID: routeVisitID
        )
    }
}

/// Only admission for displaying a non-actionable notice. There is no
/// submission capability: even a matching local store receipt does not
/// establish a trusted feedback provider, consent or delivery.
enum EntryDetailExampleSuggestionNotice {
    static func isVisible(loaded: EntryDetailActionReceipt?, current: EntryDetailActionReceipt?,
                          entryID: Int64, hasExamples: Bool, foreground: Bool) -> Bool {
        guard foreground, !hasExamples, entryID > 0, let loaded, let current else { return false }
        return loaded.role == .adult && loaded.routeEntryID == entryID && loaded == current
    }
}

struct EntryDetailWriteUIOutcome: Equatable, Sendable {
    let showsGreenSavedState: Bool
    let allowsNavigation: Bool
    let error: EntryDetailWriteError?

    static let confirmed = Self(showsGreenSavedState: true, allowsNavigation: true, error: nil)

    static func failed(_ error: EntryDetailWriteError) -> Self {
        Self(showsGreenSavedState: false, allowsNavigation: false, error: error)
    }
}

extension EntryDetailOwnedWriter {
    /// Produces a Save & Learn → Today handoff receipt ONLY after a confirmed owned write.
    static func makeLookupToUseReceipt(
        from receipt: EntryDetailActionReceipt,
        outcome: EntryDetailWriteUIOutcome,
        lessonKey: LookupToUseLessonKey,
        confirmedAt: Date = Date()
    ) -> LookupToUseSaveReceipt? {
        guard outcome.showsGreenSavedState, outcome.allowsNavigation, outcome.error == nil else {
            return nil
        }
        return LookupToUseSaveReceipt(
            ownerID: receipt.profileID,
            storeIncarnation: receipt.activation.uuidString,
            lessonKey: lessonKey,
            confirmed: true,
            confirmedAt: confirmedAt
        )
    }
}

/// Isolated throwing writer + fresh readback boundary for `EntryDetailView`.
/// Never mutates or saves unrelated dirty changes on the mounted `ModelContext`,
/// never resets an existing card's schedule, and never remaps numeric entry IDs.
@MainActor
enum EntryDetailOwnedWriter {
    private static func transaction<Value>(
        container: ModelContainer,
        authorize: () -> Bool,
        beforeSave: () throws -> Void = {},
        stage: (ModelContext) throws -> (value: Value, needsSave: Bool)
    ) throws -> Value {
        guard authorize() else { throw EntryDetailWriteError.notAttempted }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let staged: (value: Value, needsSave: Bool)
        do {
            staged = try stage(context)
            if staged.needsSave {
                try beforeSave()
                guard authorize() else { throw EntryDetailWriteError.notAttempted }
            }
        } catch {
            context.rollback()
            throw EntryDetailWriteError.notAttempted
        }
        guard staged.needsSave else {
            guard authorize() else { throw EntryDetailWriteError.notAttempted }
            return staged.value
        }
        do {
            try context.save()
            return staged.value
        } catch {
            context.rollback()
            throw EntryDetailWriteError.saveUnconfirmed
        }
    }

    private static func freshReader(container: ModelContainer) -> ModelContext {
        let reader = ModelContext(container)
        reader.autosaveEnabled = false
        return reader
    }

    static func toggleFavorite(
        entryId: Int64,
        lang: String,
        headword: String,
        preview: String,
        expectedSaved: Bool? = nil,
        container: ModelContainer,
        authorize: () -> Bool,
        beforeSave: () throws -> Void = {}
    ) throws -> EntryDetailFavoriteResult {
        guard entryId > 0, !lang.isEmpty,
              !headword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw EntryDetailWriteError.notAttempted
        }
        let result = try transaction(container: container, authorize: authorize, beforeSave: beforeSave) { context in
            let id = entryId
            var descriptor = FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == id })
            descriptor.fetchLimit = 2
            let rows = try context.fetch(descriptor)
            guard rows.count <= 1, expectedSaved == nil || expectedSaved == !rows.isEmpty else {
                throw EntryDetailWriteError.notAttempted
            }
            if let existing = rows.first {
                guard existing.lang == lang, existing.headword == headword, existing.preview == preview else {
                    throw EntryDetailWriteError.notAttempted
                }
                context.delete(existing)
                return (EntryDetailFavoriteResult.removed, true)
            } else {
                context.insert(FavoriteItem(entryId: entryId, lang: lang, headword: headword, preview: preview))
                return (EntryDetailFavoriteResult.saved, true)
            }
        }
        let reader = freshReader(container: container)
        let id = entryId
        do {
            var descriptor = FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == id })
            descriptor.fetchLimit = 2
            let rows = try reader.fetch(descriptor)
            guard authorize() else { throw EntryDetailWriteError.saveUnconfirmed }
            switch result {
            case .saved:
                guard rows.count == 1, let saved = rows.first,
                      saved.lang == lang, saved.headword == headword, saved.preview == preview
                else { throw EntryDetailWriteError.saveUnconfirmed }
            case .removed:
                guard rows.isEmpty else { throw EntryDetailWriteError.saveUnconfirmed }
            }
            guard authorize() else { throw EntryDetailWriteError.saveUnconfirmed }
            return result
        } catch {
            throw EntryDetailWriteError.saveUnconfirmed
        }
    }

    static func queueForPractice(
        entryId: Int64,
        lang: String,
        headword: String,
        preview: String,
        saveFavorite: Bool = false,
        now: Date = .now,
        container: ModelContainer,
        authorize: () -> Bool,
        beforeSave: () throws -> Void = {}
    ) throws -> EntryDetailQueueResult {
        guard entryId > 0, !lang.isEmpty,
              !headword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw EntryDetailWriteError.notAttempted
        }
        let result = try transaction(container: container, authorize: authorize, beforeSave: beforeSave) { context in
            let id = entryId
            var insertedFavorite = false
            if saveFavorite {
                guard !preview.isEmpty else { throw EntryDetailWriteError.notAttempted }
                var favorites = FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == id })
                favorites.fetchLimit = 2
                let saved = try context.fetch(favorites)
                if let item = saved.first {
                    guard saved.count == 1, item.lang == lang, item.headword == headword, item.preview == preview
                    else { throw EntryDetailWriteError.notAttempted }
                } else {
                    context.insert(FavoriteItem(entryId: id, lang: lang, headword: headword, preview: preview))
                    insertedFavorite = true
                }
            }
            var descriptor = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == id })
            descriptor.fetchLimit = 2
            let rows = try context.fetch(descriptor)
            guard rows.count <= 1 else { throw EntryDetailWriteError.notAttempted }
            if let existing = rows.first {
                guard existing.lang == lang, existing.headword == headword, existing.preview == preview else {
                    throw EntryDetailWriteError.notAttempted
                }
                // Never reset an existing card's schedule, mastery, stability, or reps.
                return (EntryDetailQueueResult.alreadyQueuedPreserved(existing.snapshot), insertedFavorite)
            }
            let created = FlashcardProgress(
                entryId: entryId,
                lang: lang,
                headword: headword,
                preview: preview,
                repetitions: 0,
                intervalDays: 0,
                easeFactor: 2.5,
                nextReviewAt: now,
                masteryStage: 0,
                stabilityDays: 0.25,
                lapses: 0,
                lastReviewedAt: nil,
                isKnownSkipped: false
            )
            context.insert(created)
            return (EntryDetailQueueResult.queued(created.snapshot), true)
        }
        let expected: WordProgressSnapshot
        switch result {
        case .queued(let snapshot), .alreadyQueuedPreserved(let snapshot): expected = snapshot
        }
        let reader = freshReader(container: container)
        let id = entryId
        do {
            if saveFavorite {
                let favorites = try reader.fetch(FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == id }))
                guard favorites.count == 1, let favorite = favorites.first, favorite.lang == lang,
                      favorite.headword == headword, favorite.preview == preview else {
                    throw EntryDetailWriteError.saveUnconfirmed
                }
            }
            var descriptor = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == id })
            descriptor.fetchLimit = 2
            let rows = try reader.fetch(descriptor)
            guard authorize(),
                  rows.count == 1,
                  let saved = rows.first,
                  saved.lang == lang,
                  saved.headword == headword,
                  saved.preview == preview,
                  saved.snapshot == expected,
                  authorize()
            else { throw EntryDetailWriteError.saveUnconfirmed }
            return result
        } catch {
            throw EntryDetailWriteError.saveUnconfirmed
        }
    }

    static func markKnown(
        entryId: Int64,
        lang: String,
        headword: String,
        preview: String,
        now: Date = .now,
        container: ModelContainer,
        authorize: () -> Bool,
        beforeSave: () throws -> Void = {}
    ) throws -> EntryDetailMarkKnownResult {
        guard entryId > 0, !lang.isEmpty,
              !headword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw EntryDetailWriteError.notAttempted
        }
        let future = now.addingTimeInterval(180 * WordGameEngine.daySeconds)
        let result = try transaction(container: container, authorize: authorize, beforeSave: beforeSave) { context in
            let id = entryId
            var descriptor = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == id })
            descriptor.fetchLimit = 2
            let rows = try context.fetch(descriptor)
            guard rows.count <= 1 else { throw EntryDetailWriteError.notAttempted }
            if let existing = rows.first {
                guard existing.lang == lang, existing.headword == headword, existing.preview == preview else {
                    throw EntryDetailWriteError.notAttempted
                }
                if existing.isKnownSkipped && existing.masteryStage == 4 {
                    return (EntryDetailMarkKnownResult.alreadyKnown(existing.snapshot), false)
                }
                existing.isKnownSkipped = true
                existing.masteryStage = 4
                existing.stabilityDays = max(existing.stabilityDays, 180)
                existing.nextReviewAt = max(existing.nextReviewAt, future)
                return (EntryDetailMarkKnownResult.markedKnown(existing.snapshot), true)
            }
            let created = FlashcardProgress(
                entryId: entryId,
                lang: lang,
                headword: headword,
                preview: preview,
                repetitions: 0,
                intervalDays: 180,
                easeFactor: 2.5,
                nextReviewAt: future,
                masteryStage: 4,
                stabilityDays: 180,
                lapses: 0,
                lastReviewedAt: nil,
                isKnownSkipped: true
            )
            context.insert(created)
            return (EntryDetailMarkKnownResult.markedKnown(created.snapshot), true)
        }
        guard case .markedKnown(let expected) = result else {
            return result
        }
        let reader = freshReader(container: container)
        let id = entryId
        do {
            var descriptor = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == id })
            descriptor.fetchLimit = 2
            let rows = try reader.fetch(descriptor)
            guard authorize(),
                  rows.count == 1,
                  let saved = rows.first,
                  saved.lang == lang,
                  saved.headword == headword,
                  saved.preview == preview,
                  saved.snapshot == expected,
                  authorize()
            else { throw EntryDetailWriteError.saveUnconfirmed }
            return result
        } catch {
            throw EntryDetailWriteError.saveUnconfirmed
        }
    }

    static func recordHistory(
        entryId: Int64,
        lang: String,
        headword: String,
        preview: String,
        now: Date = .now,
        container: ModelContainer,
        authorize: () -> Bool,
        beforeSave: () throws -> Void = {}
    ) throws {
        guard entryId > 0, !lang.isEmpty,
              !headword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw EntryDetailWriteError.notAttempted
        }
        let expectedCount = try transaction(container: container, authorize: authorize, beforeSave: beforeSave) { context in
            let id = entryId
            var descriptor = FetchDescriptor<HistoryItem>(predicate: #Predicate { $0.entryId == id })
            descriptor.fetchLimit = 2
            let rows = try context.fetch(descriptor)
            guard rows.count <= 1 else { throw EntryDetailWriteError.notAttempted }
            let count: Int
            if let existing = rows.first {
                guard existing.lang == lang, existing.headword == headword else {
                    throw EntryDetailWriteError.notAttempted
                }
                existing.viewedAt = now
                existing.preview = preview
                existing.lookupCount += 1
                count = existing.lookupCount
            } else {
                context.insert(HistoryItem(
                    entryId: entryId,
                    lang: lang,
                    headword: headword,
                    preview: preview,
                    viewedAt: now,
                    lookupCount: 1
                ))
                count = 1
            }
            let allDesc = FetchDescriptor<HistoryItem>(sortBy: [SortDescriptor(\.viewedAt, order: .reverse)])
            let all = try context.fetch(allDesc)
            if all.count > HistoryItem.maxItems {
                for extra in all.dropFirst(HistoryItem.maxItems) {
                    context.delete(extra)
                }
            }
            return (count, true)
        }
        let reader = freshReader(container: container)
        let id = entryId
        do {
            var descriptor = FetchDescriptor<HistoryItem>(predicate: #Predicate { $0.entryId == id })
            descriptor.fetchLimit = 2
            let rows = try reader.fetch(descriptor)
            guard authorize(),
                  rows.count == 1,
                  let saved = rows.first,
                  saved.lang == lang,
                  saved.headword == headword,
                  saved.lookupCount == expectedCount,
                  authorize()
            else { throw EntryDetailWriteError.saveUnconfirmed }
        } catch {
            throw EntryDetailWriteError.saveUnconfirmed
        }
    }
}

private struct EntryDetailLoadKey: Equatable {
    let entryId: Int64
    let activeProfileId: String
    let savedWordActivation: UUID
    let dictionaryMode: DictionaryMode
    let dictionaryModeActivation: UUID
}

struct EntryDetailView: View {
    @ScaledMetric(relativeTo: .title) private var textSize34: CGFloat = 34
    let entryId: Int64

    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var savedWordOrigin
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openContributionURL
    @Environment(SettingsStore.self) private var settings

    @Query private var favorites: [FavoriteItem]
    @Query private var progressItems: [FlashcardProgress]
    @State private var detail: EntryDetail?
    @State private var detailPhoto: DetailWordPhoto?
    @State private var learnerDetail: LearnerDetail?
    @State private var isLoading = true
    @State private var copied = false
    @State private var showAiSheet = false
    @State private var exampleNoticeOrigin: EntryDetailActionReceipt?
    @State private var entryDetailVisible = false
    @State private var revealedL1 = false
    @State private var contributionUnavailable = false
    @State private var contributionLoad: EntryDetailLoadKey?
    @State private var contributionVisitID = UUID()
    @State private var sentenceToExplain: ExplainSentenceTarget?
    @State private var routeVisitID = UUID()
    @State private var saveError: EntryDetailWriteError?
    @State private var queuedNotice: String?

    init(entryId: Int64) {
        self.entryId = entryId
        _favorites = Query(filter: #Predicate<FavoriteItem> { $0.entryId == entryId })
        _progressItems = Query(filter: #Predicate<FlashcardProgress> { $0.entryId == entryId })
    }

    private var isFavorite: Bool {
        guard let detail, favorites.count == 1, let favorite = favorites.first else { return false }
        return favorite.lang == detail.entry.language.rawValue && favorite.headword == detail.entry.headword
            && favorite.preview == previewString(for: detail)
    }
    private var cardProgress: FlashcardProgress? { progressItems.first }

    private var currentContributionLoad: EntryDetailLoadKey {
        EntryDetailLoadKey(entryId: entryId, activeProfileId: settings.activeProfileId,
            savedWordActivation: settings.savedWordActivation, dictionaryMode: settings.mode,
            dictionaryModeActivation: settings.dictionaryModeActivation)
    }

    /// Use the receipt captured before the detail load, never a new receipt
    /// minted from a later owner or a reused numeric dictionary ID.
    @MainActor
    private func currentBannerDetail(_ rendered: EntryDetail, renderedReceipt: EntryDetailActionReceipt?) -> Bool {
        guard entryDetailVisible, !isLoading, detail?.entry.id == rendered.entry.id,
              rendered.entry.id == entryId, !showAiSheet, sentenceToExplain == nil,
              saveError == nil, queuedNotice == nil,
              let loaded = renderedReceipt, exampleNoticeOrigin == loaded,
              loaded.role == .adult else { return false }
        return loaded.isCurrent(settings: settings, context: modelContext,
            mountedOrigin: savedWordOrigin, routeEntryID: entryId, routeVisitID: routeVisitID)
    }

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
            } else if let detail {
                detailScrollView(detail)
            } else {
                ContentUnavailableView(AppLanguage.localized( "Word not found"), systemImage: "book.closed")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
            }
        }
        .onAppear {
            entryDetailVisible = true
            contributionVisitID = UUID()
        }
        .onDisappear {
            entryDetailVisible = false
            contributionVisitID = UUID()
            exampleNoticeOrigin = nil
            SpeechSpeaker.shared.stop()
        }
        .onChange(of: scenePhase) { _, _ in contributionVisitID = UUID() }
        .navigationTitle(detail?.entry.headword ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let detail {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        toggleFavorite(detail)
                    } label: {
                        Image(systemName: isFavorite ? "star.fill" : "star")
                            .foregroundStyle(isFavorite ? AppTheme.accent : AppTheme.textSecondary)
                    }
                    .accessibilityLabel(
                        isFavorite
                            ? AppLanguage.localized("Remove from saved words")
                            : AppLanguage.localized("Save word")
                    )
                    .disabled(saveError == .saveUnconfirmed)
                }
            }
        }
        .task(id: EntryDetailLoadKey(
            entryId: entryId,
            activeProfileId: settings.activeProfileId,
            savedWordActivation: settings.savedWordActivation,
            dictionaryMode: settings.mode,
            dictionaryModeActivation: settings.dictionaryModeActivation
        )) {
            let visitID = UUID()
            routeVisitID = visitID
            let publicLoad = currentContributionLoad
            contributionLoad = nil
            exampleNoticeOrigin = nil
            saveError = nil
            queuedNotice = nil
            recordedEntryID = nil
            detail = nil
            detailPhoto = nil
            learnerDetail = nil
            isLoading = true
            revealedL1 = false
            contributionUnavailable = false
            let capturedReceipt = EntryDetailActionReceipt.capture(
                settings: settings,
                context: modelContext,
                mountedOrigin: savedWordOrigin,
                routeEntryID: entryId,
                routeVisitID: visitID
            )
            let loadMode = settings.mode
            let loaded = try? await repository?.detail(id: entryId, mode: loadMode)
            let learner = try? await repository?.fetchLearnerDetail(entryId: entryId, baseLang: loadMode.base)
            guard !Task.isCancelled, routeVisitID == visitID, settings.mode == loadMode else { return }
            if let capturedReceipt,
               !capturedReceipt.isCurrent(
                   settings: settings,
                   context: modelContext,
                   mountedOrigin: savedWordOrigin,
                   routeEntryID: entryId,
                   routeVisitID: visitID
               ) {
                return
            }
            detail = loaded
            if let loaded, loaded.entry.id == entryId, publicLoad == currentContributionLoad {
                contributionLoad = publicLoad
                detailPhoto = DetailWordPhoto.resolve(entry: loaded.entry, visit: visitID) {
                    WordImageCatalog.shared.decodedExploreImage(forKey: $0)
                }
            }
            learnerDetail = learner
            isLoading = false
            if entryDetailVisible, let loaded, loaded.entry.id == entryId {
                exampleNoticeOrigin = capturedReceipt
            }
            if let loaded, let capturedReceipt {
                recordHistory(loaded, receipt: capturedReceipt)
            }
        }
        .sheet(isPresented: $showAiSheet) {
            if let detail {
                AiExplainSheet(detail: detail, preferredLanguage: settings.mode.translationTarget(for: detail.entry.language))
            }
        }
        .sheet(item: $sentenceToExplain) { target in
            SentenceExplainerSheet(sentenceText: target.text, sourceLanguage: target.language, onClose: {
                if sentenceToExplain?.id == target.id { sentenceToExplain = nil }
            })
        }
        .safeAreaInset(edge: .bottom) {
            if let detail {
                VStack(spacing: 0) {
                    Divider()
                    if let saveError {
                        Text(AppLanguage.localized(
                            saveError == .saveUnconfirmed
                                ? "Could not confirm saved change. Please reopen this word."
                                : "Could not save this change."
                        ))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.error)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                    } else if let queuedNotice {
                        Text(queuedNotice)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.top, 8)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 8)], spacing: 8) {
                        Button {
                            if SpeechSpeaker.shared.canSpeak(detail.entry.language) {
                                SpeechSpeaker.shared.speak(detail.entry.headword, language: detail.entry.language, rate: settings.avSpeechRate)
                            }
                        } label: {
                            Label(AppLanguage.localized("Listen"), systemImage: "speaker.wave.2.fill")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)
                        .disabled(!SpeechSpeaker.shared.canSpeak(detail.entry.language))

                        Button {
                            toggleFavorite(detail)
                        } label: {
                            Label(
                                isFavorite ? AppLanguage.localized("Word saved status") : AppLanguage.localized("Save"),
                                systemImage: isFavorite ? "star.fill" : "star"
                            )
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)
                        .disabled(saveError == .saveUnconfirmed)
                        .accessibilityLabel(
                            isFavorite
                                ? AppLanguage.localized("Remove from saved words")
                                : AppLanguage.localized("Save word")
                        )

                        Button {
                            queueForPractice(detail)
                        } label: {
                            Label(AppLanguage.localized("Study"), systemImage: "graduationcap")
                                .font(.caption.weight(.bold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .disabled(saveError == .saveUnconfirmed)

                        ShareLink(item: shareText(for: detail)) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.caption.weight(.semibold))
                                .padding(8)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel(AppLanguage.localized("Share"))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial)
                }
            }
        }
    }

    private struct LanguageSenseGroup: Identifiable {
        var id: String { language.rawValue }
        let language: Language
        let translations: [Translation]
    }

    @ViewBuilder
    private func detailScrollView(_ detail: EntryDetail) -> some View {
        let renderedBannerReceipt = exampleNoticeOrigin
        let renderedContributionVisit = contributionVisitID
        let renderedContributionRoute = routeVisitID
        let renderedContributionLoad = contributionLoad
        let preferred = settings.mode.translationTarget(for: detail.entry.language)
        let relatedTranslationsVisible = revealedL1 || settings.immersionMode == .support
        let relatedSynonyms = detail.synonyms.filter { $0.id != detail.baseVerb?.id }
        let relatedSpellings = detail.relatedWords.filter { $0.id != detail.baseVerb?.id }
        let hasRelatedTranslations = detail.baseVerb.flatMap {
            EntryDetailRelatedPreview.text($0.preview, translationsVisible: true)
        } != nil || relatedSynonyms.prefix(8).contains {
            EntryDetailRelatedPreview.text($0.preview, translationsVisible: true) != nil
        } || relatedSpellings.prefix(8).contains {
            EntryDetailRelatedPreview.text($0.preview, translationsVisible: true) != nil
        }
        let selectedTranslations = EntryDetailRelatedPreview.selectedTranslations(detail.translations, target: preferred)
        let languageGroups: [LanguageSenseGroup] = selectedTranslations.isEmpty ? [] :
            [LanguageSenseGroup(language: preferred, translations: selectedTranslations)]
        let generalHints = EntryDetailRelatedPreview.generalHints(
            senses: learnerDetail?.senses ?? [], target: preferred,
            hasSelectedTranslations: languageGroups.contains { $0.language == preferred && !$0.translations.isEmpty }
        )

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Hero Word Card
                AppCard(cornerRadius: 20) {
                    VStack(alignment: .leading, spacing: 12) {
                        if let photo = detailPhoto, photo.matches(entry: detail.entry, visit: routeVisitID),
                           contributionLoad == currentContributionLoad {
                            Image(uiImage: photo.image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: 216, maxHeight: 216)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .frame(maxWidth: .infinity)
                                .accessibilityHidden(true)
                        }
                        HStack(spacing: 8) {
                            LanguageTag(language: detail.entry.language)
                            if let pos = detail.entry.pos {
                                PosBadge(label: pos.label)
                            }
                            if let cefr = detail.entry.cefrLevel, !cefr.isEmpty {
                                PosBadge(label: cefr)
                            }
                            if let tag = detail.entry.examTag, !tag.isEmpty {
                                PosBadge(label: Self.examBadgeLabel(tag))
                            }
                            if let topic = detail.entry.topic {
                                NavigationLink {
                                    TopicEntriesView(topic: topic)
                                } label: {
                                    Text(TopicLocalization.displayName(for: topic))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(AppTheme.onAccentSoft)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Text(detail.entry.stressedHeadword ?? detail.entry.headword)
                            .font(.system(size: textSize34 * settings.fontScale.multiplier, weight: .bold))
                            .foregroundStyle(AppTheme.textPrimary)
                            .textSelection(.enabled)

                        if let ipa = detail.entry.ipa, !ipa.isEmpty {
                            Text(ipa)
                                .font(.headline)
                                .foregroundStyle(AppTheme.accent)
                                .textSelection(.enabled)
                        }

                        if detail.entry.language == .tajik {
                            let latin = TajikTransliterator.toLatin(detail.entry.headword)
                            if !latin.isEmpty {
                                Text("/\(latin)/")
                                    .font(.headline.italic())
                                    .foregroundStyle(AppTheme.accent)
                            }
                        }

                        FlowLayout(spacing: 8) {
                            if SpeechSpeaker.shared.canSpeak(detail.entry.language) {
                                Button {
                                    SpeechSpeaker.shared.speak(detail.entry.headword, language: detail.entry.language, rate: settings.avSpeechRate)
                                } label: {
                                    Label(AppLanguage.localized( "Listen"), systemImage: "speaker.wave.2.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.onAccentSoft)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.adaptivePlain)

                                Button {
                                    SpeechSpeaker.shared.speakSlow(detail.entry.headword, language: detail.entry.language)
                                } label: {
                                    Label(AppLanguage.localized("Slow 0.65×"), systemImage: "tortoise.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.textPrimary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.adaptivePlain)
                            }

                            Button {
                                showAiSheet = true
                            } label: {
                                Label(AppLanguage.localized("Study assistant"), systemImage: "sparkles")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.secondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(AppTheme.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.adaptivePlain)

                            Button {
                                UIPasteboard.general.string = shareText(for: detail)
                                copied = true
                            } label: {
                                Label(
                                    copied ? AppLanguage.localized( "Copied") : AppLanguage.localized( "Copy"),
                                    systemImage: copied ? "checkmark" : "doc.on.doc"
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.textPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.adaptivePlain)
                        }

                        if SpeechSpeaker.shared.canSpeak(detail.entry.language) {
                            Text(AppLanguage.localized("Synthetic speech"))
                                .font(.caption2)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                    .padding(18)
                }

                InlineBannerAd(placement: .wordDetailCard, admitted: {
                    currentBannerDetail(detail, renderedReceipt: renderedBannerReceipt)
                })

                // Homographs / Other parts of speech (e.g. соҳибӣ n. vs adj.)
                if !detail.homographs.isEmpty {
                    SectionHeader(title: AppLanguage.localized( "Other meanings & parts of speech"))
                    AppCard(backgroundColor: AppTheme.cardSubtle) {
                        ForEach(Array(detail.homographs.enumerated()), id: \.element.id) { idx, item in
                            NavigationLink(value: item.id) {
                                HStack(spacing: 10) {
                                    if let pos = item.pos {
                                        PosBadge(label: pos.label)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.headword)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                        if !item.preview.isEmpty {
                                            Text(item.preview)
                                                .font(.subheadline)
                                                .foregroundStyle(AppTheme.textSecondary)
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.65)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(AppTheme.textSecondary.opacity(0.6))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if idx < detail.homographs.count - 1 {
                                Divider().padding(.horizontal, 16)
                            }
                        }
                    }
                }

                // Schema v5 Learner Senses: keep distinct English definitions, not unverified sense-specific glosses/examples.
                if let learnerDetail, !learnerDetail.senses.isEmpty {
                    SectionHeader(title: AppLanguage.localized("Learner Senses"))
                    AppCard {
                        ForEach(Array(learnerDetail.senses.enumerated()), id: \.element.id) { idx, sense in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Text("\(sense.order)")
                                        .font(.caption.bold())
                                        .foregroundStyle(AppTheme.onAccentSoft)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(AppTheme.accentSoft, in: Capsule())
                                    if let pat = sense.grammarPattern, !pat.isEmpty {
                                        PosBadge(label: pat)
                                    }
                                    if let cefr = sense.cefrLevel, !cefr.isEmpty {
                                        PosBadge(label: cefr)
                                    }
                                }
                                if let defEn = sense.defEn, !defEn.isEmpty {
                                    Text(defEn)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(AppTheme.textPrimary)
                                }
                                // The source generator can attach a base-word gloss and
                                // a generic corpus/template example to every sense.
                                // The runtime records lack per-sense alignment provenance.
                                // Keep general translations and examples in their own sections.
                            }
                            .padding(14)

                            if idx < learnerDetail.senses.count - 1 {
                                Divider().padding(.horizontal, 14)
                            }
                        }
                    }
                }

                // Language-Grouped Translations
                if !languageGroups.isEmpty {
                    AppCard {
                        ForEach(Array(languageGroups.enumerated()), id: \.element.id) { groupIdx, group in
                            VStack(alignment: .leading, spacing: 0) {
                                if languageGroups.count > 1 {
                                    HStack(spacing: 8) {
                                        LanguageTag(language: group.language)
                                        Text(group.language.displayName)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(AppTheme.accent)
                                        Spacer()
                                        if settings.immersionMode != .support && !revealedL1 {
                                            Button("Tap to reveal L1") {
                                                revealedL1 = true
                                            }
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(AppTheme.accent)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(AppTheme.cardSubtle.opacity(0.7))
                                }

                                let shouldBlurL1 = !revealedL1 && (
                                    settings.immersionMode == .immersion ||
                                    (settings.immersionMode == .bridge && groupIdx > 0)
                                )

                                ForEach(Array(group.translations.enumerated()), id: \.element.id) { idx, tr in
                                    let blurThisRow = shouldBlurL1 && !(settings.immersionMode == .bridge && idx == 0 && groupIdx == 0)
                                    HStack(spacing: 12) {
                                        NavigationLink(value: tr.entryId) {
                                            HStack(spacing: 12) {
                                                LanguageTag(language: tr.language)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    let translationTitle = HStack(spacing: 6) {
                                                        Text(tr.headword)
                                                            .font(.body.weight(.medium))
                                                            .foregroundStyle(AppTheme.textPrimary)
                                                            .blur(radius: blurThisRow ? 6 : 0)
                                                        if let pos = tr.pos {
                                                            PosBadge(label: pos.label)
                                                        }
                                                    }
                                                    .contentShape(Rectangle())
                                                    // Only a hidden L1 title consumes a reveal tap.
                                                    // Unblurred content belongs to the full-width NavigationLink.
                                                    if blurThisRow {
                                                        translationTitle.onTapGesture { revealedL1 = true }
                                                    } else {
                                                        translationTitle
                                                    }
                                                    if tr.language == .tajik {
                                                        let latin = TajikTransliterator.toLatin(tr.headword)
                                                        if !latin.isEmpty {
                                                            Text("/\(latin)/")
                                                                .font(.caption.italic())
                                                                .foregroundStyle(AppTheme.accent)
                                                        }
                                                    }
                                                    if let note = tr.note {
                                                        Text("(\(note))")
                                                            .font(.caption)
                                                            .foregroundStyle(AppTheme.textSecondary)
                                                    }
                                                }
                                                Spacer(minLength: 0)
                                            }
                                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)

                                        if SpeechSpeaker.shared.canSpeak(tr.language) {
                                            Button {
                                                SpeechSpeaker.shared.speak(tr.headword, language: tr.language, rate: settings.avSpeechRate)
                                            } label: {
                                                Image(systemName: "speaker.wave.2.fill")
                                                    .font(.caption)
                                                    .foregroundStyle(AppTheme.accent)
                                                    .frame(width: 30, height: 30)
                                            }
                                            .buttonStyle(.adaptivePlain)
                                            .accessibilityLabel(AppLanguage.localized( "Listen"))
                                        }

                                        NavigationLink(value: tr.entryId) {
                                            Image(systemName: "chevron.right")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(AppTheme.textSecondary.opacity(0.6))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)

                                    if idx < group.translations.count - 1 {
                                        Divider().padding(.horizontal, 16)
                                    }
                                }
                            }

                            if groupIdx < languageGroups.count - 1 {
                                Divider()
                            }
                        }
                    }
                    if settings.immersionMode != .support && !revealedL1 {
                        Button {
                            revealedL1 = true
                        } label: {
                            Label("Immersion Mode Active — Tap to Reveal L1", systemImage: "eye")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)
                    }
                }

                if languageGroups.isEmpty && generalHints.isEmpty {
                    Text(AppLanguage.localized("No translation in the selected language."))
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)
                }

                // General fallback only: the source gloss is not certified
                // against an individual sense, so it must not sit under a definition.
                if !generalHints.isEmpty && (relatedTranslationsVisible || languageGroups.isEmpty) {
                    SectionHeader(title: AppLanguage.localized("General translation hints (not aligned to individual meanings)"))
                    if relatedTranslationsVisible {
                        AppCard {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(Array(generalHints.enumerated()), id: \.offset) { _, hint in
                                    HStack(alignment: .top, spacing: 8) {
                                        LanguageTag(language: preferred)
                                        Text(hint)
                                            .font(.subheadline)
                                            .foregroundStyle(AppTheme.textPrimary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .accessibilityElement(children: .combine)
                                }
                            }
                            .padding(14)
                        }
                    } else {
                        Button {
                            revealedL1 = true
                        } label: {
                            Label(AppLanguage.localized("Tap to reveal L1"), systemImage: "eye")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)
                    }
                }

                if let verb = detail.baseVerb {
                    SectionHeader(title: AppLanguage.localized("Possible base form"))
                    relatedChip(verb, target: preferred, translationsVisible: relatedTranslationsVisible)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        guard ContributionLink.admitsPublicRoute(
                            renderedVisit: renderedContributionVisit, currentVisit: contributionVisitID,
                            sameLoad: renderedContributionLoad != nil && renderedContributionLoad == contributionLoad
                                && renderedContributionLoad == currentContributionLoad,
                            sameDetail: !isLoading && renderedContributionRoute == routeVisitID && entryId == detail.entry.id &&
                                self.detail?.entry.id == detail.entry.id &&
                                self.detail?.entry.headword == detail.entry.headword &&
                                self.detail?.entry.language == detail.entry.language &&
                                settings.mode.translationTarget(for: detail.entry.language) == preferred,
                            foreground: entryDetailVisible && scenePhase == .active
                        ) else { return }
                        let appLanguage = settings.appLanguage
                        let url = ContributionLink.url(word: detail.entry.headword,
                            source: detail.entry.language.rawValue, target: preferred.rawValue, appLanguage: appLanguage)
                            ?? ContributionLink.blankURL(appLanguage: appLanguage)
                        contributionUnavailable = false
                        let visit = contributionVisitID
                        let route = routeVisitID
                        let load = contributionLoad
                        openContributionURL(url) { accepted in
                            if !accepted {
                                Task { @MainActor in
                                    if entryDetailVisible && scenePhase == .active &&
                                        contributionVisitID == visit && routeVisitID == route &&
                                        load != nil && contributionLoad == load && currentContributionLoad == load {
                                        contributionUnavailable = true
                                    }
                                }
                            }
                        }
                    } label: {
                        Text(AppLanguage.localized("Suggest correction or translation"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBordered)
                    .disabled(renderedContributionLoad == nil || renderedContributionLoad != currentContributionLoad || !entryDetailVisible || scenePhase != .active)
                    if renderedContributionLoad == nil || contributionUnavailable {
                        Text(AppLanguage.localized(contributionUnavailable ? "Could not open the contribution page." : "Contribution page is not available yet."))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }

                // Examples
                if !detail.examples.isEmpty {
                    let leadWithUzbek = detail.entry.language == .uzbek || settings.mode.base == .uzbek
                    SectionHeader(title: AppLanguage.localized( "Examples"))
                    ForEach(detail.examples) { ex in
                        let useUzbekLead = leadWithUzbek && !(ex.uz ?? "").isEmpty
                        let leadText = useUzbekLead ? (ex.uz ?? ex.tg) : ex.tg
                        let leadLang: Language = useUzbekLead ? .uzbek : .tajik
                        AppCard {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(leadText)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                        if leadLang == .tajik {
                                            let exLatin = TajikTransliterator.toLatin(leadText)
                                            if !exLatin.isEmpty {
                                                Text("/\(exLatin)/")
                                                    .font(.caption.italic())
                                                    .foregroundStyle(AppTheme.accent)
                                            }
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    if SpeechSpeaker.shared.canSpeak(leadLang) {
                                        Button {
                                            SpeechSpeaker.shared.speak(leadText, language: leadLang, rate: settings.avSpeechRate)
                                        } label: {
                                            Image(systemName: "speaker.wave.2.fill")
                                                .font(.caption)
                                                .foregroundStyle(AppTheme.accent)
                                        }
                                        .buttonStyle(.adaptivePlain)
                                    }
                                }

                                if let ru = ex.ru {
                                    exampleLine(language: .russian, text: ru)
                                }
                                if let en = ex.en {
                                    exampleLine(language: .english, text: en)
                                }
                                if !useUzbekLead, detail.entry.language != .tajik, leadWithUzbek, let uz = ex.uz {
                                    exampleLine(language: .uzbek, text: uz)
                                }

                                let explainInEnglish = ex.en?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                                let explainTarget = explainInEnglish ? (ex.en ?? leadText) : leadText
                                let explainLanguage: Language = explainInEnglish ? .english : leadLang
                                Button {
                                    sentenceToExplain = ExplainSentenceTarget(text: explainTarget, language: explainLanguage)
                                } label: {
                                    Label("Break down sentence", systemImage: "text.magnifyingglass")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.accent)
                                }
                                .buttonStyle(.adaptivePlain)
                                .padding(.top, 2)
                            }
                            .padding(16)
                        }
                    }
                } else if EntryDetailExampleSuggestionNotice.isVisible(
                    loaded: exampleNoticeOrigin,
                    current: EntryDetailActionReceipt.capture(settings: settings, context: modelContext,
                        mountedOrigin: savedWordOrigin, routeEntryID: entryId, routeVisitID: routeVisitID),
                    entryID: detail.entry.id, hasExamples: !detail.examples.isEmpty,
                    foreground: entryDetailVisible && scenePhase == .active
                ) {
                    Label(AppLanguage.localized("Example suggestions are unavailable."), systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Common phrases
                if !detail.phrases.isEmpty {
                    SectionHeader(title: AppLanguage.localized( "Common phrases"))
                    AppCard {
                        ForEach(Array(detail.phrases.enumerated()), id: \.element.id) { idx, item in
                            NavigationLink(value: item.id) {
                                HStack {
                                    WordRowView(
                                        language: item.language,
                                        headword: item.headword,
                                        pos: item.pos,
                                        preview: item.preview
                                    )
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(AppTheme.textSecondary.opacity(0.6))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if idx < detail.phrases.count - 1 {
                                Divider().padding(.horizontal, 16)
                            }
                        }
                    }
                }

                // These entries share translations, not necessarily the same sense.
                if !relatedSynonyms.isEmpty {
                    SectionHeader(title: AppLanguage.localized("Words with shared translations"))
                    FlowLayout(spacing: 8) {
                        ForEach(relatedSynonyms.prefix(8)) { item in
                            relatedChip(item, target: preferred, translationsVisible: relatedTranslationsVisible)
                        }
                    }
                }

                // Prefix-matched dictionary entries may have no semantic relationship.
                if !relatedSpellings.isEmpty {
                    SectionHeader(title: AppLanguage.localized("Similar spellings"))
                    FlowLayout(spacing: 8) {
                        ForEach(relatedSpellings.prefix(8)) { item in
                            relatedChip(item, target: preferred, translationsVisible: relatedTranslationsVisible)
                        }
                    }
                }
                if languageGroups.isEmpty && generalHints.isEmpty && hasRelatedTranslations && !relatedTranslationsVisible {
                    Button {
                        revealedL1 = true
                    } label: {
                        Label(AppLanguage.localized("Tap to reveal L1"), systemImage: "eye")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBordered)
                }

                // Schema v5 Lexical Enrichment (when available)
                if let learnerDetail {
                    if !learnerDetail.warnings.isEmpty {
                        SectionHeader(title: AppLanguage.localized("Usage & L1 Warnings"))
                        ForEach(learnerDetail.warnings) { w in
                            AppCard(backgroundColor: Color.orange.opacity(0.08)) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(w.title).font(.subheadline.weight(.bold)).foregroundStyle(.orange)
                                    Text(w.explanation).font(.caption).foregroundStyle(AppTheme.textPrimary)
                                }
                                .padding(14)
                            }
                        }
                    }

                    if !learnerDetail.collocations.isEmpty {
                        SectionHeader(title: AppLanguage.localized("Common Collocations"))
                        AppCard {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(learnerDetail.collocations.prefix(6)) { col in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(col.phrase).font(.subheadline.weight(.semibold))
                                        if let ex = col.exampleEn, !ex.isEmpty {
                                            Text(ex).font(.caption).foregroundStyle(AppTheme.textSecondary)
                                        }
                                    }
                                    Divider()
                                }
                            }
                            .padding(14)
                        }
                    }

                    if !learnerDetail.phrasalExpressions.isEmpty {
                        SectionHeader(title: AppLanguage.localized("Phrasal Verbs & Idioms"))
                        AppCard {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(learnerDetail.phrasalExpressions.prefix(6)) { phr in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(phr.phrase).font(.subheadline.weight(.semibold))
                                        if let defEn = phr.defEn, !defEn.isEmpty {
                                            Text(defEn).font(.caption).foregroundStyle(AppTheme.textSecondary)
                                        }
                                    }
                                    Divider()
                                }
                            }
                            .padding(14)
                        }
                    }

                    if !learnerDetail.wordFamily.isEmpty {
                        // The source family builder uses heuristic spelling variants.
                        SectionHeader(title: AppLanguage.localized("Possible word family"))
                        FlowLayout(spacing: 8) {
                            ForEach(learnerDetail.wordFamily) { link in
                                if let targetId = link.entryId, targetId != detail.entry.id {
                                    NavigationLink(value: targetId) {
                                        PosBadge(label: "\(link.headword) (\(link.pos))")
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    PosBadge(label: "\(link.headword) (\(link.pos))")
                                }
                            }
                        }
                    }
                }

                // Integrated Word Trainer Learning Card
                if [Language.tajik, .uzbek, .russian].contains(detail.entry.language) {
                    let isMastered = cardProgress?.isKnownSkipped == true || (cardProgress?.masteryStage ?? 0) >= 4
                    let stage = isMastered ? 4 : min(4, max(0, cardProgress?.masteryStage ?? 0))

                    AppCard(borderColor: AppTheme.accent.opacity(0.25)) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                HStack(spacing: 8) {
                                    Image(systemName: "graduationcap.fill")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.accent)
                                        .frame(width: 28, height: 28)
                                        .background(AppTheme.accentSoft, in: Circle())
                                    Text(AppLanguage.localized( "Word Trainer"))
                                        .font(.headline)
                                        .foregroundStyle(AppTheme.textPrimary)
                                }
                                Spacer()
                                Text(learningStatusLabel(for: cardProgress))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(isMastered ? AppTheme.onAccentSoft : AppTheme.textSecondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(isMastered ? AppTheme.accentSoft : AppTheme.cardSubtle, in: Capsule())
                            }

                            HStack(spacing: 6) {
                                ForEach(1...4, id: \.self) { step in
                                    Capsule()
                                        .fill(step <= stage ? AppTheme.accent : AppTheme.cardSubtle)
                                        .frame(height: 6)
                                }
                            }

                            HStack(spacing: 8) {
                                Button {
                                    queueForPractice(detail)
                                } label: {
                                    Label(
                                        cardProgress == nil
                                            ? AppLanguage.localized( "Add to Learning Queue")
                                            : AppLanguage.localized( "Practice Again"),
                                        systemImage: "plus.circle"
                                    )
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                                .disabled(saveError == .saveUnconfirmed)

                                if !isMastered {
                                    Button {
                                        markKnown(detail)
                                    } label: {
                                        Label(AppLanguage.localized( "Mark as Known"), systemImage: "checkmark.circle")
                                            .font(.subheadline.weight(.semibold))
                                            .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.adaptiveBordered)
                                    .disabled(saveError == .saveUnconfirmed)
                                }
                            }
                        }
                        .padding(16)
                    }
                }
                if !detail.examples.isEmpty || EntryDetailExampleSuggestionNotice.isVisible(
                    loaded: exampleNoticeOrigin,
                    current: EntryDetailActionReceipt.capture(settings: settings, context: modelContext,
                        mountedOrigin: savedWordOrigin, routeEntryID: entryId, routeVisitID: routeVisitID),
                    entryID: detail.entry.id, hasExamples: !detail.examples.isEmpty,
                    foreground: entryDetailVisible && scenePhase == .active
                ) {
                    InlineBannerAd(placement: .wordDetailExamples, admitted: {
                        currentBannerDetail(detail, renderedReceipt: renderedBannerReceipt)
                    })
                }
            }
            .padding(16)
        }
        .background(AppTheme.background)
    }

    @ViewBuilder
    private func exampleLine(language: Language, text: String) -> some View {
        HStack(spacing: 8) {
            LanguageTag(language: language)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(AppTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if SpeechSpeaker.shared.canSpeak(language) {
                Button {
                    SpeechSpeaker.shared.speak(text, language: language, rate: settings.avSpeechRate)
                } label: {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                .buttonStyle(.adaptivePlain)
            }
        }
    }

    private func relatedChip(_ item: SearchResult, target: Language, translationsVisible: Bool) -> some View {
        NavigationLink(value: item.id) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.headword)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.textPrimary)
                    if let pos = item.pos {
                        Text(pos.label)
                            .font(.caption2)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
                if let preview = EntryDetailRelatedPreview.text(item.preview, translationsVisible: translationsVisible) {
                    HStack(alignment: .top, spacing: 6) {
                        LanguageTag(language: target)
                        Text(preview)
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                            .lineLimit(2)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(AppTheme.border.opacity(0.7), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func previewString(for detail: EntryDetail, mode: DictionaryMode? = nil) -> String {
        let activeMode = mode ?? settings.mode
        let target = activeMode.translationTarget(for: detail.entry.language)
        return (detail.translations[target] ?? [])
            .prefix(4)
            .map(\.headword)
            .joined(separator: ", ")
    }

    private func currentReceipt() -> EntryDetailActionReceipt? {
        EntryDetailActionReceipt.capture(
            settings: settings,
            context: modelContext,
            mountedOrigin: savedWordOrigin,
            routeEntryID: entryId,
            routeVisitID: routeVisitID
        )
    }

    private func toggleFavorite(_ detail: EntryDetail) {
        guard saveError != .saveUnconfirmed,
              let receipt = currentReceipt(),
              detail.entry.id == receipt.routeEntryID else {
            saveError = saveError == .saveUnconfirmed ? .saveUnconfirmed : .notAttempted
            queuedNotice = nil
            return
        }
        let preview = previewString(for: detail, mode: receipt.dictionaryMode)
        do {
            let result = try EntryDetailOwnedWriter.toggleFavorite(
                entryId: detail.entry.id,
                lang: detail.entry.language.rawValue,
                headword: detail.entry.headword,
                preview: preview,
                expectedSaved: isFavorite,
                container: modelContext.container,
                authorize: {
                    receipt.isCurrent(
                        settings: settings,
                        context: modelContext,
                        mountedOrigin: savedWordOrigin,
                        routeEntryID: entryId,
                        routeVisitID: routeVisitID
                    ) && !modelContext.hasChanges
                }
            )
            saveError = nil
            queuedNotice = nil
            guard receipt.isCurrent(
                settings: settings,
                context: modelContext,
                mountedOrigin: savedWordOrigin,
                routeEntryID: entryId,
                routeVisitID: routeVisitID
            ) else { return }
            switch result {
            case .removed:
                settings.recordDeletedFavoriteId(detail.entry.id, profileId: receipt.profileID)
            case .saved:
                settings.clearDeletedFavoriteId(detail.entry.id, profileId: receipt.profileID)
            }
        } catch {
            saveError = (error as? EntryDetailWriteError) ?? .notAttempted
            queuedNotice = nil
        }
    }

    @State private var recordedEntryID: Int64?

    private func recordHistory(_ detail: EntryDetail, receipt: EntryDetailActionReceipt) {
        guard recordedEntryID != detail.entry.id,
              detail.entry.id == receipt.routeEntryID,
              receipt.isCurrent(
                  settings: settings,
                  context: modelContext,
                  mountedOrigin: savedWordOrigin,
                  routeEntryID: entryId,
                  routeVisitID: routeVisitID
              ) else { return }
        let preview = previewString(for: detail, mode: receipt.dictionaryMode)
        do {
            try EntryDetailOwnedWriter.recordHistory(
                entryId: detail.entry.id,
                lang: detail.entry.language.rawValue,
                headword: detail.entry.headword,
                preview: preview,
                container: modelContext.container,
                authorize: {
                    receipt.isCurrent(
                        settings: settings,
                        context: modelContext,
                        mountedOrigin: savedWordOrigin,
                        routeEntryID: entryId,
                        routeVisitID: routeVisitID
                    ) && !modelContext.hasChanges
                }
            )
            recordedEntryID = detail.entry.id
        } catch {
            // History write failure never fakes success or mutates the mounted context.
        }
    }

    private func shareText(for detail: EntryDetail) -> String {
        var lines = ["\(detail.entry.headword) [\(detail.entry.language.tag)]"]
        for (lang, list) in detail.translations.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            lines.append("\(lang.tag): \(list.map(\.headword).joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }

    private func learningStatusLabel(for item: FlashcardProgress?) -> String {
        guard let item else { return AppLanguage.localized( "Not studied yet") }
        if item.isKnownSkipped || item.masteryStage >= 4 {
            return AppLanguage.localized( "Mastered / Known")
        }
        return "\(AppLanguage.localized( "Learning")) · \(AppLanguage.localized( "Stage")) \(item.masteryStage)/4"
    }

    private static func examBadgeLabel(_ tag: String) -> String {
        switch tag {
        case "ielts": return "IELTS"
        case "toefl": return "TOEFL"
        case "torfl_patent": return "TORFL"
        default: return tag.uppercased()
        }
    }

    private func queueForPractice(_ detail: EntryDetail) {
        guard saveError != .saveUnconfirmed,
              let receipt = currentReceipt(),
              detail.entry.id == receipt.routeEntryID else {
            saveError = saveError == .saveUnconfirmed ? .saveUnconfirmed : .notAttempted
            queuedNotice = nil
            return
        }
        let studyPreview = previewString(for: detail, mode: receipt.studyMode)
        let preview = studyPreview.isEmpty ? previewString(for: detail, mode: receipt.dictionaryMode) : studyPreview
        do {
            let result = try EntryDetailOwnedWriter.queueForPractice(
                entryId: detail.entry.id,
                lang: detail.entry.language.rawValue,
                headword: detail.entry.headword,
                preview: preview,
                now: .now,
                container: modelContext.container,
                authorize: {
                    receipt.isCurrent(
                        settings: settings,
                        context: modelContext,
                        mountedOrigin: savedWordOrigin,
                        routeEntryID: entryId,
                        routeVisitID: routeVisitID
                    ) && !modelContext.hasChanges
                }
            )
            saveError = nil
            switch result {
            case .queued:
                queuedNotice = AppLanguage.localized("Added to learning queue.")
            case .alreadyQueuedPreserved:
                queuedNotice = AppLanguage.localized("Already in your learning queue.")
            }
        } catch {
            saveError = (error as? EntryDetailWriteError) ?? .notAttempted
            queuedNotice = nil
        }
    }

    private func markKnown(_ detail: EntryDetail) {
        guard saveError != .saveUnconfirmed,
              let receipt = currentReceipt(),
              detail.entry.id == receipt.routeEntryID else {
            saveError = saveError == .saveUnconfirmed ? .saveUnconfirmed : .notAttempted
            queuedNotice = nil
            return
        }
        let studyPreview = previewString(for: detail, mode: receipt.studyMode)
        let preview = studyPreview.isEmpty ? previewString(for: detail, mode: receipt.dictionaryMode) : studyPreview
        do {
            let result = try EntryDetailOwnedWriter.markKnown(
                entryId: detail.entry.id,
                lang: detail.entry.language.rawValue,
                headword: detail.entry.headword,
                preview: preview,
                now: .now,
                container: modelContext.container,
                authorize: {
                    receipt.isCurrent(
                        settings: settings,
                        context: modelContext,
                        mountedOrigin: savedWordOrigin,
                        routeEntryID: entryId,
                        routeVisitID: routeVisitID
                    ) && !modelContext.hasChanges
                }
            )
            saveError = nil
            switch result {
            case .markedKnown, .alreadyKnown:
                queuedNotice = AppLanguage.localized("Marked as known.")
            }
        } catch {
            saveError = (error as? EntryDetailWriteError) ?? .notAttempted
            queuedNotice = nil
        }
    }
}
