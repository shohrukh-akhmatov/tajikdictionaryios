import SwiftData
import SwiftUI
import UIKit

/// A saved row has no verified dictionary revision or sense identity. Carry only the
/// stored display fields; never forward its numeric identifier to a live dictionary lookup.
struct SavedWordSnapshot: Equatable, Sendable {
    let languageCode: String
    let headword: String
    let preview: String

    @MainActor
    init(_ item: FavoriteItem) {
        languageCode = item.lang
        headword = item.headword
        preview = item.preview
    }

    @MainActor
    init(_ card: FlashcardProgress) {
        languageCode = card.lang
        headword = card.headword
        preview = card.preview
    }

    var hasSavedMeaning: Bool {
        !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Captured together with the authoritative container, not reconstructed from a tapped row.
struct SavedWordProfileOrigin: Hashable, Sendable {
    let profileID: String
    let activation: UUID
    let containerID: ObjectIdentifier

    func matches(profileID: String, activation: UUID, containerID: ObjectIdentifier) -> Bool {
        self.profileID == profileID && self.activation == activation && self.containerID == containerID
    }

    @MainActor
    func isCurrent(settings: SettingsStore, context: ModelContext) -> Bool {
        matches(profileID: settings.activeProfile.id, activation: settings.savedWordActivation,
                containerID: ObjectIdentifier(context.container))
    }
}

private struct SavedWordProfileOriginKey: EnvironmentKey {
    static let defaultValue: SavedWordProfileOrigin? = nil
}

extension EnvironmentValues {
    var savedWordProfileOrigin: SavedWordProfileOrigin? {
        get { self[SavedWordProfileOriginKey.self] }
        set { self[SavedWordProfileOriginKey.self] = newValue }
    }
}

struct SavedWordPresentation: Identifiable {
    let id = UUID()
    let snapshot: SavedWordSnapshot
    let origin: SavedWordProfileOrigin

    @MainActor
    static func admit(
        _ snapshot: SavedWordSnapshot,
        from origin: SavedWordProfileOrigin?,
        settings: SettingsStore,
        context: ModelContext
    ) -> SavedWordPresentation? {
        guard let origin else { return nil }
        let presentation = SavedWordPresentation(snapshot: snapshot, origin: origin)
        return presentation.isCurrent(settings: settings, context: context) ? presentation : nil
    }

    @MainActor
    func isCurrent(settings: SettingsStore, context: ModelContext) -> Bool {
        origin.isCurrent(settings: settings, context: context)
    }
}

/// Separate from the read-only presentation. A swipe/remove acts on the captured local row,
/// not just its dictionary ID, and never adopts the profile that happens to be active at the tap.
struct StoredWordMutationTarget {
    let entryID: Int64
    let persistentID: PersistentIdentifier
    let snapshot: SavedWordSnapshot
    let origin: SavedWordProfileOrigin?
    let contextID: ObjectIdentifier

    @MainActor
    func removeFavorite(settings: SettingsStore, context: ModelContext) {
        guard let origin, isCurrent(settings: settings, context: context) else { return }
        let id = entryID
        let desc = FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == id })
        guard let item = try? context.fetch(desc).first,
              item.persistentModelID == persistentID,
              SavedWordSnapshot(item) == snapshot,
              isCurrent(settings: settings, context: context), !context.hasChanges else { return }
        context.delete(item)
        guard saveOrRollback(context), isCurrent(settings: settings, context: context) else { return }
        settings.recordDeletedFavoriteId(id, profileId: origin.profileID)
    }

    @MainActor
    func toggleSuspended(wasSuspended: Bool, vocabState: String,
                         settings: SettingsStore, context: ModelContext) {
        guard isCurrent(settings: settings, context: context) else { return }
        let id = entryID
        let desc = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == id })
        guard let card = try? context.fetch(desc).first,
              card.persistentModelID == persistentID,
              SavedWordSnapshot(card) == snapshot,
              card.isSuspended == wasSuspended, card.vocabState == vocabState,
              isCurrent(settings: settings, context: context), !context.hasChanges else { return }
        card.isSuspended = !wasSuspended
        card.vocabState = card.isSuspended ? VocabState.suspended.rawValue : VocabState.review.rawValue
        _ = saveOrRollback(context)
    }

    @MainActor
    private func isCurrent(settings: SettingsStore, context: ModelContext) -> Bool {
        contextID == ObjectIdentifier(context) && origin?.isCurrent(settings: settings, context: context) == true
    }

    /// Call only on a clean context. These MainActor operations have no suspension points;
    /// rollback on failure therefore discards only the action above, not other user edits.
    @MainActor
    private func saveOrRollback(_ context: ModelContext) -> Bool {
        do {
            try context.save()
            return true
        } catch {
            context.rollback()
            return false
        }
    }
}

struct SavedWordSnapshotSheet: View {
    let presentation: SavedWordPresentation
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                // A stale presentation must not keep displaying a previous profile's row.
                if presentation.isCurrent(settings: settings, context: modelContext) {
                    let snapshot = presentation.snapshot
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            let label = Language(rawValue: snapshot.languageCode)?.tag ?? snapshot.languageCode
                            if !label.isEmpty {
                                Text(verbatim: label)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            if !snapshot.headword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(verbatim: snapshot.headword)
                                    .font(.title2.bold())
                                    .accessibilityAddTraits(.isHeader)
                            }
                            if snapshot.hasSavedMeaning {
                                Text(verbatim: snapshot.preview)
                                    .font(.body)
                                    .textSelection(.enabled)
                            } else {
                                Text(AppLanguage.localized("No saved meaning"))
                                    .font(.body)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(20)
                    }
                } else {
                    Color.clear.accessibilityHidden(true)
                }
            }
            .background(AppTheme.background)
            .navigationTitle(AppLanguage.localized("Saved entry"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Close")) { dismiss() }
                }
            }
        }
    }
}

enum MyWordsFilter: String, CaseIterable, Identifiable {
    case saved, learning, known
    var id: String { rawValue }
    var title: String {
        switch self {
        case .saved: return AppLanguage.localized("Saved")
        case .learning: return AppLanguage.localized("Learning")
        case .known: return AppLanguage.localized("Known")
        }
    }

    // Only the whole, unfiltered Saved deck uses the established saved-source
    // admission route. Legacy Learning/Known lists are not qualified batches.
    func permitsWholeSavedPractice(searchText: String, hasSavedRows: Bool) -> Bool {
        self == .saved && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && hasSavedRows
    }
}

private struct MyWordDisplayRow: Identifiable {
    let id: Int64
    let language: Language
    let headword: String
    let preview: String
    let badge: String?
    let hasCard: Bool
    let isSuspended: Bool
    var savedSnapshot: SavedWordSnapshot? = nil
    var persistentID: PersistentIdentifier? = nil
    var vocabState: String? = nil

    func mutationTarget(origin: SavedWordProfileOrigin?, contextID: ObjectIdentifier) -> StoredWordMutationTarget? {
        guard let persistentID, let savedSnapshot else { return nil }
        return StoredWordMutationTarget(entryID: id, persistentID: persistentID,
                                        snapshot: savedSnapshot, origin: origin, contextID: contextID)
    }
}

struct MyWordsView: View {
    @Environment(\.savedWordProfileOrigin) private var origin
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false
    @State private var showHistory = false
    @State private var historyOwner: WordGameMountedOwner?
    var body: some View {
        let renderedOwner = WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: origin)
        NavigationStack {
            SavedWordsPane(embeddedInSearch: false)
                .id(origin)
                .navigationTitle(AppLanguage.localized("My Words"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(AppLanguage.localized("History")) {
                            guard visible, scenePhase == .active, UIApplication.shared.applicationState == .active,
                                  let renderedOwner, renderedOwner == WordGameMountedOwner.capture(
                                    settings: settings, context: modelContext, origin: origin) else { return }
                            historyOwner = renderedOwner
                            showHistory = true
                        }
                        .disabled(renderedOwner == nil)
                    }
                }
                .sheet(isPresented: $showHistory, onDismiss: { historyOwner = nil }) {
                    if let historyOwner, historyOwner == WordGameMountedOwner.capture(
                        settings: settings, context: modelContext, origin: origin) {
                        HistoryView()
                    } else {
                        Button(AppLanguage.localized("Close")) { showHistory = false }
                    }
                }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

/// Reusable Saved / Learning / Known pane embedded inside Dictionary -> Saved.
/// Lookup history belongs exclusively to the verified HistoryPane.
struct SavedWordsPane: View {
    var embeddedInSearch: Bool = true
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var origin
    @Environment(SettingsStore.self) private var settings
    @Query(sort: \FavoriteItem.addedAt, order: .reverse) private var favorites: [FavoriteItem]
    @Query(sort: \FlashcardProgress.nextReviewAt) private var flashcards: [FlashcardProgress]
    @Environment(\.scenePhase) private var scenePhase

    @State private var filter: MyWordsFilter = .saved
    @State private var searchText = ""
    @State private var studyReceipt: WordGameLaunchReceipt?
    @State private var savedPresentation: SavedWordPresentation?
    @State private var savedPaneVisible = false

    private var rows: [MyWordDisplayRow] {
        let base: [MyWordDisplayRow]
        switch filter {
        case .saved:
            base = favorites.map {
                MyWordDisplayRow(id: $0.entryId, language: $0.language, headword: $0.headword, preview: $0.preview,
                                 badge: nil, hasCard: false, isSuspended: false, savedSnapshot: SavedWordSnapshot($0),
                                 persistentID: $0.persistentModelID)
            }
        case .learning:
            base = flashcards
                .filter { !$0.isKnownSkipped && $0.vocabState != VocabState.known.rawValue }
                .map {
                    MyWordDisplayRow(
                        id: $0.entryId,
                        language: Language(rawValue: $0.lang) ?? .tajik,
                        headword: $0.headword,
                        preview: $0.preview,
                        badge: $0.isSuspended ? AppLanguage.localized("Paused") : "\($0.masteryStage)/4",
                        hasCard: true,
                        isSuspended: $0.isSuspended,
                        savedSnapshot: SavedWordSnapshot($0),
                        persistentID: $0.persistentModelID,
                        vocabState: $0.vocabState
                    )
                }
        case .known:
            base = flashcards
                .filter { $0.isKnownSkipped || $0.vocabState == VocabState.known.rawValue || $0.masteryStage >= 4 }
                .map {
                    MyWordDisplayRow(
                        id: $0.entryId,
                        language: Language(rawValue: $0.lang) ?? .tajik,
                        headword: $0.headword,
                        preview: $0.preview,
                        badge: AppLanguage.localized("Known"),
                        hasCard: true,
                        isSuspended: $0.isSuspended,
                        savedSnapshot: SavedWordSnapshot($0),
                        persistentID: $0.persistentModelID,
                        vocabState: $0.vocabState
                    )
                }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return base }
        return base.filter { $0.headword.lowercased().contains(q) || $0.preview.lowercased().contains(q) }
    }

    private func hasPossibleSavedSource(in mode: DictionaryMode) -> Bool {
        let byID = Dictionary(grouping: favorites, by: \.entryId)
        return byID.values.contains { matches in
            guard matches.count == 1, let item = matches.first,
                  item.modelContext === modelContext, !item.isDeleted, item.entryId > 0,
                  let language = Language(rawValue: item.lang), mode.languages.contains(language) else { return false }
            return !item.headword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !item.preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func exportCsvText(for rows: [MyWordDisplayRow]) -> String {
        var lines = ["headword\tmeaning\tlanguage\tstate"]
        for row in rows {
            lines.append("\(row.headword)\t\(row.preview)\t\(row.language.rawValue)\t\(row.badge ?? "")")
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        let capturedOrigin = origin
        let capturedContextID = ObjectIdentifier(modelContext)
        let renderedOrigin = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: capturedOrigin)
        let renderedFilter = filter
        let renderedMode = settings.mode
        // Project the current list once per render. Live action/admission checks
        // below intentionally re-read rows rather than trusting this snapshot.
        let renderedRows = renderedOrigin != nil && savedPaneVisible ? rows : []
        let savedStudyEligible = renderedFilter.permitsWholeSavedPractice(
            searchText: searchText, hasSavedRows: !renderedRows.isEmpty && hasPossibleSavedSource(in: renderedMode)
        )
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if savedStudyEligible, let renderedOrigin {
                    Button {
                        guard studyReceipt == nil, savedPresentation == nil, savedPaneVisible,
                              scenePhase == .active, UIApplication.shared.applicationState == .active,
                              filter == renderedFilter,
                              filter.permitsWholeSavedPractice(searchText: searchText,
                                  hasSavedRows: hasPossibleSavedSource(in: renderedMode)),
                              let selected = renderedOrigin.selectingDictionaryMode(renderedMode, settings: settings,
                                                                                   context: modelContext, origin: capturedOrigin)
                        else { return }
                        studyReceipt = selected.receipt(source: .saved)
                    } label: {
                        Label(AppLanguage.localized("Practice"), systemImage: "play.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                }
                Spacer()
                if !renderedRows.isEmpty {
                    ShareLink(item: exportCsvText(for: renderedRows)) {
                        Label(AppLanguage.localized("Export"), systemImage: "square.and.arrow.up")
                            .font(.caption.weight(.semibold))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MyWordsFilter.allCases) { item in
                        Button {
                            filter = item
                        } label: {
                            Text(item == .saved ? "\(item.title) (\(favorites.count))" : item.title)
                                .font(.subheadline.weight(filter == item ? .bold : .medium))
                                .foregroundStyle(filter == item ? .white : AppTheme.textPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(filter == item ? AppTheme.accent : AppTheme.cardSubtle, in: Capsule())
                        }
                        .buttonStyle(.adaptivePlain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            if embeddedInSearch {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                    TextField(AppLanguage.localized("Search any word…"), text: $searchText)
                        .font(.subheadline)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            if renderedRows.isEmpty {
                ContentUnavailableView(
                    AppLanguage.localized("My Words"),
                    systemImage: "bookmark",
                    description: Text(AppLanguage.localized("Tap the star on any word to save it for quick access and flashcard practice."))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.background)
            } else {
                List {
                    ForEach(renderedRows) { row in
                        Group {
                            if let snapshot = row.savedSnapshot {
                                Button {
                                    if let presentation = SavedWordPresentation.admit(
                                        snapshot, from: capturedOrigin, settings: settings, context: modelContext
                                    ) {
                                        savedPresentation = presentation
                                    }
                                } label: {
                                    rowLabel(row)
                                }
                                .buttonStyle(.plain)
                            } else {
                                // No legacy numeric ID is a live dictionary identity.
                                rowLabel(row)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            if let target = row.mutationTarget(origin: capturedOrigin, contextID: capturedContextID) {
                                if row.hasCard, let vocabState = row.vocabState {
                                    Button(row.isSuspended ? AppLanguage.localized("Resume") : AppLanguage.localized("Pause")) {
                                        target.toggleSuspended(wasSuspended: row.isSuspended, vocabState: vocabState,
                                                               settings: settings, context: modelContext)
                                    }
                                    .tint(.orange)
                                } else if !row.hasCard {
                                    Button(AppLanguage.localized("Remove"), role: .destructive) {
                                        target.removeFavorite(settings: settings, context: modelContext)
                                    }
                                }
                            }
                        }
                    }
                    if AdConfig.canLoadBanners, renderedOrigin != nil, studyReceipt == nil,
                       savedPresentation == nil {
                        InlineBannerAd(placement: .savedList, admitted: {
                            savedPaneVisible && studyReceipt == nil && savedPresentation == nil &&
                                !rows.isEmpty && renderedOrigin?.isCurrent(settings: settings,
                                    context: modelContext, origin: capturedOrigin) == true
                        })
                        .environment(\.defaultMinListRowHeight, 0)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(AppTheme.background)
            }
        }
        .onAppear { savedPaneVisible = true }
        .onDisappear { savedPaneVisible = false }
        .sheet(item: $savedPresentation) { presentation in
            SavedWordSnapshotSheet(presentation: presentation)
        }
        .fullScreenCover(item: $studyReceipt) { receipt in
            WordGameLaunchPresentation(receipt: receipt).id(receipt.id)
        }
    }

    private func rowLabel(_ row: MyWordDisplayRow) -> some View {
        WordRowView(
            language: row.language,
            headword: row.badge.map { "\(row.headword) · \($0)" } ?? row.headword,
            pos: nil,
            preview: row.preview
        )
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

}
