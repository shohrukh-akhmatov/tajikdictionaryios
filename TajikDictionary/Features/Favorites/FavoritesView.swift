import SwiftData
import SwiftUI

struct FavoritesView: View {
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query(sort: \FavoriteItem.addedAt, order: .reverse) private var favorites: [FavoriteItem]
    @State private var showGame = false
    @State private var selectedEntryId: Int64?
    @State private var unresolvedSnapshot: UnresolvedSavedWordSnapshot?
    @State private var tapTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Group {
                if favorites.isEmpty {
                    ContentUnavailableView(
                        AppLanguage.localized("No saved words"),
                        systemImage: "star",
                        description: Text(AppLanguage.localized("Tap the star on any word to save it here for quick offline review."))
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
                } else {
                    ScrollView {
                        AppCard {
                            ForEach(Array(favorites.enumerated()), id: \.element.entryId) { idx, item in
                                HStack(spacing: 8) {
                                    Button {
                                        openFavorite(item)
                                    } label: {
                                        WordRowView(
                                            language: item.language,
                                            headword: item.headword,
                                            pos: nil,
                                            preview: item.preview
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        let capturedToken = settings.currentActivationToken
                                        guard settings.isTokenLive(capturedToken) else { return }
                                        let deletedId = item.entryId
                                        modelContext.delete(item)
                                        settings.recordDeletedFavoriteId(deletedId)
                                    } label: {
                                        Image(systemName: "star.fill")
                                            .foregroundStyle(AppTheme.accent)
                                            .frame(width: 32, height: 32)
                                    }
                                    .buttonStyle(.adaptivePlain)
                                    .accessibilityLabel(AppLanguage.localized("Remove"))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)

                                if idx < favorites.count - 1 {
                                    Divider().padding(.horizontal, 16)
                                }
                            }
                        }
                        .padding(16)
                    }
                    .background(AppTheme.background)
                }
            }
            .navigationTitle(AppLanguage.localized("Saved"))
            .toolbar {
                if !favorites.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            settings.studyMode = settings.mode
                            showGame = true
                        } label: {
                            Label(AppLanguage.localized("Practice"), systemImage: "play.fill")
                        }
                    }
                }
            }
            .fullScreenCover(isPresented: $showGame) {
                WordGameView(source: .saved)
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
    }

    private func openFavorite(_ item: FavoriteItem) {
        let capturedToken = settings.currentActivationToken
        let reviewSummary = Self.reviewSummary(for: item.entryId, in: modelContext)
        let input = SavedWordSnapshotInput(
            entryID: item.entryId,
            lang: item.lang,
            headword: item.headword,
            preview: item.preview,
            reviewSummary: reviewSummary
        )
        tapTask?.cancel()
        tapTask = Task { @MainActor in
            let decision = await Self.evaluateSavedWordTap(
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

    @MainActor
    static func reviewSummary(for entryId: Int64, in context: ModelContext) -> SavedWordReviewSummary? {
        let desc = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == entryId })
        guard let card = try? context.fetch(desc).first else { return nil }
        return SavedWordReviewSummary(
            repetitions: card.repetitions,
            intervalDays: card.intervalDays,
            nextReviewAt: card.nextReviewAt,
            masteryStage: card.masteryStage,
            lapses: card.lapses,
            isKnownSkipped: card.isKnownSkipped
        )
    }

    @MainActor
    static func evaluateSavedWordTap(
        input: SavedWordSnapshotInput,
        capturedToken: ProfileActivationToken,
        settings: SettingsStore,
        repository: DictionaryRepository?
    ) async -> SavedWordTapDecision {
        let candidates = (try? await repository?.savedWordCandidates(
            entryID: input.entryID,
            lang: input.lang,
            headword: input.headword,
            mode: settings.mode
        )) ?? []
        guard !Task.isCancelled else { return .rejectedStaleProfile }
        return SavedWordIdentityGuard.evaluateTap(
            saved: input,
            candidates: candidates,
            capturedToken: capturedToken,
            currentToken: settings.currentActivationToken
        )
    }
}

/// Strictly read-only sheet shown when a saved word's live dictionary identity cannot be proved.
struct UnresolvedSavedWordSheet: View {
    let snapshot: UnresolvedSavedWordSnapshot
    @Environment(\.dismiss) private var dismiss

    private var reasonText: String {
        switch snapshot.reason {
        case .ambiguousHomograph:
            return AppLanguage.localized("Multiple dictionary entries share this spelling and meaning, so it cannot be matched automatically. Your saved word and study progress are preserved here safely.")
        case .missingSavedMeaning:
            return AppLanguage.localized("This saved word does not have enough saved meaning details to verify its dictionary entry safely. Your saved record and study progress remain intact.")
        case .missingEntry, .senseMismatch:
            return AppLanguage.localized("This saved word no longer matches the live dictionary entry for its original meaning. Your saved word and study progress are preserved here safely without opening a different word.")
        }
    }

    private func dueStateLabel(for review: SavedWordReviewSummary) -> String {
        if review.isKnownSkipped {
            return AppLanguage.localized("Known")
        }
        if review.nextReviewAt <= Date() {
            return AppLanguage.localized("Due now")
        }
        return review.nextReviewAt.formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    AppCard(backgroundColor: AppTheme.cardSubtle) {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "shield.lefthalf.filled")
                                .font(.title3)
                                .foregroundStyle(AppTheme.warning)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(AppLanguage.localized("Dictionary entry changed"))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.textPrimary)
                                Text(reasonText)
                                    .font(.footnote)
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(16)
                    }

                    AppCard {
                        VStack(alignment: .leading, spacing: 10) {
                            LanguageTag(language: Language(rawValue: snapshot.lang) ?? .tajik)
                            Text(snapshot.headword)
                                .font(.title2.weight(.bold))
                                .foregroundStyle(AppTheme.textPrimary)
                            Divider()
                            Text(AppLanguage.localized("Saved meaning"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.textSecondary)
                            Text(
                                snapshot.savedMeaning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? AppLanguage.localized("No saved meaning recorded")
                                    : snapshot.savedMeaning
                            )
                            .font(.body)
                            .foregroundStyle(AppTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(16)
                    }

                    if let review = snapshot.reviewSummary {
                        AppCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(AppLanguage.localized("Preserved Study Progress"))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.textPrimary)
                                Divider()
                                summaryRow(
                                    label: AppLanguage.localized("Reviews"),
                                    value: "\(review.repetitions)"
                                )
                                summaryRow(
                                    label: AppLanguage.localized("Interval"),
                                    value: "\(review.intervalDays) \(AppLanguage.localized("days"))"
                                )
                                summaryRow(
                                    label: AppLanguage.localized("Next review"),
                                    value: dueStateLabel(for: review)
                                )
                                summaryRow(
                                    label: AppLanguage.localized("Mastery"),
                                    value: "\(review.masteryStage)/4"
                                )
                            }
                            .padding(16)
                        }
                    } else {
                        AppCard {
                            Text(AppLanguage.localized("No flashcard review progress recorded yet."))
                                .font(.footnote)
                                .foregroundStyle(AppTheme.textSecondary)
                                .padding(16)
                        }
                    }
                }
                .padding(16)
            }
            .background(AppTheme.background)
            .navigationTitle(AppLanguage.localized("Saved Word Snapshot"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Close")) {
                        dismiss()
                    }
                }
            }
        }
    }

    private func summaryRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(AppTheme.textSecondary)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
        }
    }
}
