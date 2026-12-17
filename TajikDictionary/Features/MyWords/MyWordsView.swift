import SwiftData
import SwiftUI

private enum MyWordsFilter: String, CaseIterable, Identifiable {
    case saved, learning, known, lookedUp
    var id: String { rawValue }
    var title: String {
        switch self {
        case .saved: return AppLanguage.localized("Saved")
        case .learning: return AppLanguage.localized("Learning")
        case .known: return AppLanguage.localized("Known")
        case .lookedUp: return AppLanguage.localized("Looked up")
        }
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
}

struct MyWordsView: View {
    var body: some View {
        NavigationStack {
            SavedWordsPane(embeddedInSearch: false)
                .navigationTitle(AppLanguage.localized("My Words"))
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: Int64.self) { EntryDetailView(entryId: $0) }
        }
    }
}

/// Reusable Saved / Learning / Known / Looked-up pane embedded inside Dictionary -> Saved.
struct SavedWordsPane: View {
    var embeddedInSearch: Bool = true
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query(sort: \FavoriteItem.addedAt, order: .reverse) private var favorites: [FavoriteItem]
    @Query(sort: \FlashcardProgress.nextReviewAt) private var flashcards: [FlashcardProgress]
    @Query(sort: \HistoryItem.viewedAt, order: .reverse) private var history: [HistoryItem]

    @State private var filter: MyWordsFilter = .saved
    @State private var searchText = ""
    @State private var studyIds: [Int64] = []
    @State private var showStudy = false
    @State private var selectedEntryId: Int64?
    @State private var unresolvedSnapshot: UnresolvedSavedWordSnapshot?
    @State private var tapTask: Task<Void, Never>?

    private var rows: [MyWordDisplayRow] {
        let base: [MyWordDisplayRow]
        switch filter {
        case .saved:
            base = favorites.map {
                MyWordDisplayRow(id: $0.entryId, language: $0.language, headword: $0.headword, preview: $0.preview, badge: nil, hasCard: false, isSuspended: false)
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
                        isSuspended: $0.isSuspended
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
                        isSuspended: $0.isSuspended
                    )
                }
        case .lookedUp:
            base = history.map {
                MyWordDisplayRow(
                    id: $0.entryId,
                    language: $0.language,
                    headword: $0.headword,
                    preview: $0.preview,
                    badge: $0.lookupCount >= 2 ? "\($0.lookupCount)×" : nil,
                    hasCard: false,
                    isSuspended: false
                )
            }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return base }
        return base.filter { $0.headword.lowercased().contains(q) || $0.preview.lowercased().contains(q) }
    }

    private var exportCsvText: String {
        var lines = ["headword\tmeaning\tlanguage\tstate"]
        for row in rows {
            lines.append("\(row.headword)\t\(row.preview)\t\(row.language.rawValue)\t\(row.badge ?? "")")
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if rows.contains(where: { !$0.isSuspended }) {
                    Button {
                        studyIds = rows.filter { !$0.isSuspended }.map(\.id)
                        showStudy = true
                    } label: {
                        Label(AppLanguage.localized("Study"), systemImage: "play.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                }
                Spacer()
                if !rows.isEmpty {
                    ShareLink(item: exportCsvText) {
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

            if rows.isEmpty {
                ContentUnavailableView(
                    AppLanguage.localized("My Words"),
                    systemImage: "bookmark",
                    description: Text(AppLanguage.localized("Tap the star on any word to save it for quick access and flashcard practice."))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.background)
            } else {
                List {
                    ForEach(rows) { row in
                        Button {
                            openRow(row)
                        } label: {
                            HStack(spacing: 8) {
                                WordRowView(
                                    language: row.language,
                                    headword: row.badge != nil ? "\(row.headword) · \(row.badge!)" : row.headword,
                                    pos: nil,
                                    preview: row.preview
                                )
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.textSecondary.opacity(0.6))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            if row.hasCard {
                                Button(row.isSuspended ? "Resume" : "Pause") {
                                    toggleSuspended(entryId: row.id)
                                }
                                .tint(.orange)
                            } else if filter == .saved {
                                Button(AppLanguage.localized("Remove"), role: .destructive) {
                                    removeFavorite(entryId: row.id)
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(AppTheme.background)
            }
        }
        .fullScreenCover(isPresented: $showStudy) {
            WordGameView(source: filter == .saved ? .saved : .smartMix, priorityCardIds: studyIds)
        }
        .navigationDestination(item: $selectedEntryId) { entryId in
            EntryDetailView(entryId: entryId)
        }
        .sheet(item: $unresolvedSnapshot) { snapshot in
            UnresolvedSavedWordSheet(snapshot: snapshot)
        }
        .onChange(of: settings.profileActivationGeneration) { _, _ in
            tapTask?.cancel()
            tapTask = nil
            selectedEntryId = nil
            unresolvedSnapshot = nil
        }
        .onDisappear {
            tapTask?.cancel()
            tapTask = nil
        }
    }

    private func openRow(_ row: MyWordDisplayRow) {
        let capturedToken = settings.currentActivationToken
        let reviewSummary = FavoritesView.reviewSummary(for: row.id, in: modelContext)
        let input = SavedWordSnapshotInput(
            entryID: row.id,
            lang: row.language.rawValue,
            headword: row.headword,
            preview: row.preview,
            reviewSummary: reviewSummary
        )
        tapTask?.cancel()
        tapTask = Task { @MainActor in
            let decision = await FavoritesView.evaluateSavedWordTap(
                input: input,
                capturedToken: capturedToken,
                settings: settings,
                repository: repository
            )
            switch decision {
            case .openVerified(let entryID):
                selectedEntryId = entryID
            case .showUnresolvedSnapshot(let snapshot):
                unresolvedSnapshot = snapshot
            case .rejectedStaleProfile:
                break
            }
        }
    }

    private func toggleSuspended(entryId: Int64) {
        let capturedToken = settings.currentActivationToken
        guard settings.isTokenLive(capturedToken) else { return }
        let desc = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == entryId })
        guard let card = try? modelContext.fetch(desc).first else { return }
        card.isSuspended.toggle()
        card.vocabState = card.isSuspended ? VocabState.suspended.rawValue : VocabState.review.rawValue
        try? modelContext.save()
    }

    private func removeFavorite(entryId: Int64) {
        let capturedToken = settings.currentActivationToken
        guard settings.isTokenLive(capturedToken) else { return }
        let desc = FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == entryId })
        if let item = try? modelContext.fetch(desc).first {
            modelContext.delete(item)
            try? modelContext.save()
            settings.recordDeletedFavoriteId(entryId)
        }
    }
}
