import SwiftData
import SwiftUI

struct StudyCard: Identifiable {
    var id: Int64 { entryId }
    let entryId: Int64
    let language: Language
    let headword: String
    let preview: String
    let imageKey: String?

    init(entryId: Int64, language: Language, headword: String, preview: String, imageKey: String? = nil) {
        self.entryId = entryId
        self.language = language
        self.headword = headword
        self.preview = preview
        self.imageKey = imageKey
    }
}

private enum StudyDeck: Hashable {
    case frequency
    case illustrated
    case saved
    case topic(String)
}

struct StudyView: View {
    var initialTopic: String? = nil

    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @Query(sort: \FavoriteItem.addedAt, order: .reverse) private var favorites: [FavoriteItem]
    @Query private var progress: [FlashcardProgress]
    @Query private var dailyLogs: [DailyStudyLog]

    @State private var selectedDeck: StudyDeck
    @State private var topics: [TopicCount] = []
    @State private var cards: [StudyCard] = []
    @State private var currentIndex = 0
    @State private var flipped = false
    @State private var reviewedCount = 0
    @State private var cardPresentedAt: Date = .now
    @State private var dragOffset: CGFloat = 0
    @State private var isFlyingOut = false

    /// Horizontal distance after which releasing the card counts as a swipe.
    private let swipeThreshold: CGFloat = 110

    init(initialTopic: String? = nil) {
        self.initialTopic = initialTopic
        _selectedDeck = State(initialValue: initialTopic.map { .topic($0) } ?? .frequency)
    }

    private var selectedTopicName: String? {
        if case .topic(let name) = selectedDeck { return name }
        return nil
    }

    var body: some View {
        VStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    deckPill(title: AppLanguage.localized( "Most Common"), active: selectedDeck == .frequency) {
                        selectedDeck = .frequency
                    }
                    if !WordImageCatalog.shared.dailyPool.isEmpty {
                        deckPill(title: AppLanguage.localized( "Picture Cards"), active: selectedDeck == .illustrated) {
                            selectedDeck = .illustrated
                        }
                    }
                    deckPill(title: AppLanguage.localized( "Saved"), active: selectedDeck == .saved) {
                        selectedDeck = .saved
                    }
                    ForEach(topics) { item in
                        deckPill(title: TopicLocalization.displayName(for: item.topic), active: selectedDeck == .topic(item.topic)) {
                            selectedDeck = .topic(item.topic)
                        }
                    }
                }
                .padding(.horizontal)
            }
            .padding(.top, 8)

            if cards.isEmpty {
                ContentUnavailableView(
                    AppLanguage.localized( "Nothing to study yet"),
                    systemImage: "graduationcap",
                    description: Text(AppLanguage.localized( "Save a few words with the star icon or pick a topic above."))
                )
            } else if currentIndex >= cards.count {
                ContentUnavailableView {
                    Label(AppLanguage.localized( "Session complete!"), systemImage: "checkmark.circle.fill")
                } description: {
                    Text(AppLanguage.localized("You reviewed \(reviewedCount) cards."))
                } actions: {
                    Button(AppLanguage.localized( "Study Again")) {
                        Task { await reloadCards() }
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                }
            } else {
                let card = cards[currentIndex]
                ProgressView(value: Double(currentIndex), total: Double(cards.count))
                    .padding(.horizontal)

                Text("\(currentIndex + 1) / \(cards.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                VStack(spacing: 14) {
                    if let imageKey = card.imageKey, selectedDeck == .illustrated || flipped {
                        WordIllustrationView(
                            imageKey: imageKey,
                            size: selectedDeck == .illustrated ? 148 : 120,
                            cornerRadius: 18
                        )
                    }
                    LanguageTag(language: card.language)
                    Text(card.headword)
                        .font(.system(size: 34 * settings.fontScale.multiplier, weight: .bold))
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(AppTheme.textPrimary)
                        .multilineTextAlignment(.center)
                    if card.language == .tajik {
                        let latin = TajikTransliterator.toLatin(card.headword)
                        if !latin.isEmpty {
                            Text("/\(latin)/")
                                .font(.headline.italic())
                                .foregroundStyle(AppTheme.accent)
                        }
                    }
                    if flipped {
                        Text(card.preview.isEmpty ? "—" : card.preview)
                            .font(.title3)
                            .foregroundStyle(AppTheme.accent)
                            .multilineTextAlignment(.center)
                    } else {
                        Text(AppLanguage.localized( "Tap card to reveal translation"))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(AppTheme.border.opacity(0.7), lineWidth: 1)
                )
                .overlay(alignment: .top) { swipeHint }
                .padding(.horizontal)
                .offset(x: dragOffset)
                .rotationEffect(.degrees(Double(dragOffset) / 25), anchor: .bottom)
                .id(card.id)
                .onTapGesture {
                    guard !isFlyingOut else { return }
                    flipped.toggle()
                }
                // Works on every card, the last one included: swiping it opens "Session complete".
                .gesture(
                    DragGesture(minimumDistance: 15)
                        .onChanged { value in
                            guard !isFlyingOut else { return }
                            dragOffset = value.translation.width
                        }
                        .onEnded { value in
                            guard !isFlyingOut else { return }
                            let width = value.predictedEndTranslation.width
                            if abs(width) > swipeThreshold {
                                swipe(card, right: width > 0)
                            } else {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { dragOffset = 0 }
                            }
                        }
                )
                .accessibilityAction(named: Text(AppLanguage.localized( "Good"))) { grade(card, .good) }
                .accessibilityAction(named: Text(AppLanguage.localized( "Again"))) { grade(card, .again) }

                Text(AppLanguage.localized( "Swipe right if you know it, left to repeat"))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)

                Spacer()

                if !flipped {
                    Button {
                        flipped = true
                    } label: {
                        Text(AppLanguage.localized( "Show Answer"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .controlSize(.large)
                    .padding(.horizontal)
                } else {
                    HStack(spacing: 10) {
                        Button(role: .destructive) { grade(card, .again) } label: {
                            Text(AppLanguage.localized( "Again"))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)

                        Button { grade(card, .good) } label: {
                            Text(AppLanguage.localized( "Good"))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)

                        Button { grade(card, .easy) } label: {
                            Text(AppLanguage.localized( "Easy"))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                    }
                    .controlSize(.large)
                    .padding(.horizontal)
                }
            }
        }
        .padding(.bottom, 16)
        .background(AppTheme.background)
        .navigationTitle(selectedTopicName.map { AppLanguage.localized( "Study: \(TopicLocalization.displayName(for: $0))") } ?? AppLanguage.localized( "Flashcards"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                StudyLanguageMenu(
                    title: selectedTopicName.map { AppLanguage.localized( "Study: \(TopicLocalization.displayName(for: $0))") } ?? AppLanguage.localized( "Flashcards")
                )
            }
        }
        .task {
            topics = (try? await repository.topics()) ?? []
            await reloadCards()
        }
        .onChange(of: selectedDeck) { _, _ in
            Task { await reloadCards() }
        }
        .onChange(of: settings.studyMode) { _, _ in
            Task { await reloadCards() }
        }
    }

    /// "Good" / "Again" stamp that fades in while the card is dragged.
    @ViewBuilder
    private var swipeHint: some View {
        let strength = min(1, abs(dragOffset) / swipeThreshold)
        if dragOffset != 0 {
            let right = dragOffset > 0
            Text(right ? AppLanguage.localized( "Good") : AppLanguage.localized( "Again"))
                .font(.headline.weight(.heavy))
                .textCase(.uppercase)
                .foregroundStyle(right ? AppTheme.accent : Color.red)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(right ? AppTheme.accent : Color.red, lineWidth: 3)
                )
                .rotationEffect(.degrees(right ? -12 : 12))
                .frame(maxWidth: .infinity, alignment: right ? .leading : .trailing)
                .padding(24)
                .opacity(strength)
                .accessibilityHidden(true)
        }
    }

    /// Flies the card off screen, then grades it. The next card (or the completion screen) appears unmoved.
    private func swipe(_ card: StudyCard, right: Bool) {
        isFlyingOut = true
        withAnimation(.easeIn(duration: 0.2)) { dragOffset = right ? 700 : -700 }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            grade(card, right ? .good : .again)
            dragOffset = 0
            isFlyingOut = false
        }
    }

    @ViewBuilder
    private func deckPill(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(active ? "✓ \(title)" : title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(active ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.adaptivePlain)
    }

    private func reloadCards() async {
        let now = Date.now
        let progressById = Dictionary(uniqueKeysWithValues: progress.map { ($0.entryId, $0) })
        let raw: [StudyCard]
        switch selectedDeck {
        case .frequency:
            let startOffset = settings.hasCompletedPlacement ? settings.placementBaselineWords : 0
            let rows = (try? await repository.learningCandidates(
                topic: nil,
                mode: settings.studyMode,
                startOffset: startOffset,
                limit: 100
            )) ?? []
            raw = rows.map {
                StudyCard(
                    entryId: $0.entryId,
                    language: $0.language,
                    headword: $0.headword,
                    preview: $0.preview,
                    imageKey: WordImageCatalog.shared.imageKey(for: $0.language, headword: $0.headword)
                )
            }
        case .illustrated:
            let rows = (try? await repository.illustratedCandidates(
                mode: settings.studyMode,
                limit: 450
            )) ?? []
            raw = rows.compactMap { cand in
                guard let key = WordImageCatalog.shared.imageKey(for: cand.language, headword: cand.headword) else {
                    return nil
                }
                return StudyCard(
                    entryId: cand.entryId,
                    language: cand.language,
                    headword: cand.headword,
                    preview: cand.preview,
                    imageKey: key
                )
            }
        case .topic(let topic):
            let rows = (try? await repository.learningCandidates(
                topic: topic,
                mode: settings.studyMode,
                limit: 200
            )) ?? []
            raw = rows.map {
                StudyCard(
                    entryId: $0.entryId,
                    language: $0.language,
                    headword: $0.headword,
                    preview: $0.preview,
                    imageKey: WordImageCatalog.shared.imageKey(for: $0.language, headword: $0.headword)
                )
            }
        case .saved:
            let resolved = (try? await repository.learningCandidates(
                forEntryIds: favorites.map(\.entryId),
                mode: settings.studyMode,
                canonicalizeToTajik: true
            )) ?? []
            let resolvedById = Dictionary(uniqueKeysWithValues: resolved.map { ($0.entryId, $0) })
            var list: [StudyCard] = []
            var seen = Set<Int64>()
            for cand in resolved where seen.insert(cand.entryId).inserted {
                list.append(
                    StudyCard(
                        entryId: cand.entryId,
                        language: cand.language,
                        headword: cand.headword,
                        preview: cand.preview,
                        imageKey: WordImageCatalog.shared.imageKey(for: cand.language, headword: cand.headword)
                    )
                )
            }
            for fav in favorites where !seen.contains(fav.entryId) && resolvedById[fav.entryId] == nil {
                let fresh = (try? await repository.preview(id: fav.entryId, mode: settings.studyMode)) ?? ""
                let p = fresh.isEmpty ? fav.preview : fresh
                if !p.isEmpty, seen.insert(fav.entryId).inserted {
                    list.append(
                        StudyCard(
                            entryId: fav.entryId,
                            language: fav.language,
                            headword: fav.headword,
                            preview: p,
                            imageKey: WordImageCatalog.shared.imageKey(for: fav.language, headword: fav.headword)
                        )
                    )
                }
            }
            raw = list
        }
        // Preserve frequency-list order among cards that are equally due (or not yet studied).
        let indexed = Array(raw.enumerated())
        let dueOnly = indexed.filter { _, card in
            let item = progressById[card.entryId]
            return item?.isKnownSkipped != true && (item?.nextReviewAt ?? .distantPast) <= now
        }
        let chosen = dueOnly.isEmpty ? indexed : dueOnly
        cards = chosen.sorted { lhs, rhs in
            let dl = progressById[lhs.element.entryId]?.nextReviewAt ?? .distantPast
            let dr = progressById[rhs.element.entryId]?.nextReviewAt ?? .distantPast
            if dl != dr { return dl < dr }
            return lhs.offset < rhs.offset
        }.map(\.element)
        currentIndex = 0
        flipped = false
        reviewedCount = 0
        cardPresentedAt = .now
    }

    private func grade(_ card: StudyCard, _ rating: ReviewRating) {
        let now = Date.now
        let responseMs = Int64(max(0, now.timeIntervalSince(cardPresentedAt) * 1000))
        let existing = progress.first { $0.entryId == card.entryId }
        let currentFsrs = existing.map {
            FsrsState(
                stabilityDays: $0.stabilityDays,
                difficulty: $0.difficulty,
                reps: $0.repetitions,
                lapses: $0.lapses,
                vocabState: VocabState(rawValue: $0.vocabState) ?? .learning,
                recognitionReps: $0.recognitionReps,
                productionReps: $0.productionReps,
                contextReps: $0.contextReps,
                listeningReps: $0.listeningReps,
                formReps: $0.formReps,
                collocationReps: $0.collocationReps,
                calibratedGuesses: $0.calibratedGuesses,
                overconfidentErrors: $0.overconfidentErrors
            )
        } ?? FsrsState()
        let fsrsRating: FsrsRating = switch rating {
        case .again: .again
        case .good: .good
        case .easy: .easy
        }
        let elapsedDays = existing?.lastReviewedAt.map { max(0.0, now.timeIntervalSince($0) / FsrsScheduler.daySeconds) } ?? 0.0
        let fsrsResult = FsrsScheduler.review(
            current: currentFsrs,
            rating: fsrsRating,
            elapsedDays: elapsedDays,
            now: now,
            context: ReviewContext(skill: .recognition)
        )
        let eval = WordGameEngine.evaluateClassicFlashcard(
            existing: existing?.snapshot,
            entryId: card.entryId,
            rating: rating,
            intervalDays: max(1, fsrsResult.intervalDays),
            nextDue: fsrsResult.nextReviewAt,
            now: now
        )

        if let existing {
            existing.repetitions = fsrsResult.state.reps
            existing.intervalDays = max(1, fsrsResult.intervalDays)
            existing.nextReviewAt = fsrsResult.nextReviewAt
            existing.masteryStage = eval.updated.masteryStage
            existing.stabilityDays = fsrsResult.state.stabilityDays
            existing.lapses = fsrsResult.state.lapses
            existing.lastReviewedAt = now
            existing.isKnownSkipped = false
            existing.preview = card.preview
            existing.difficulty = fsrsResult.state.difficulty
            existing.vocabState = fsrsResult.state.vocabState.rawValue
            existing.recognitionReps = fsrsResult.state.recognitionReps
            existing.productionReps = fsrsResult.state.productionReps
            existing.contextReps = fsrsResult.state.contextReps
            existing.listeningReps = fsrsResult.state.listeningReps
            existing.formReps = fsrsResult.state.formReps
            existing.collocationReps = fsrsResult.state.collocationReps
            existing.calibratedGuesses = fsrsResult.state.calibratedGuesses
            existing.overconfidentErrors = fsrsResult.state.overconfidentErrors
        } else {
            modelContext.insert(FlashcardProgress(
                entryId: card.entryId,
                lang: card.language.rawValue,
                headword: card.headword,
                preview: card.preview,
                repetitions: fsrsResult.state.reps,
                intervalDays: max(1, fsrsResult.intervalDays),
                easeFactor: 2.5,
                nextReviewAt: fsrsResult.nextReviewAt,
                masteryStage: eval.updated.masteryStage,
                stabilityDays: fsrsResult.state.stabilityDays,
                lapses: fsrsResult.state.lapses,
                lastReviewedAt: now,
                isKnownSkipped: false,
                difficulty: fsrsResult.state.difficulty,
                vocabState: fsrsResult.state.vocabState.rawValue,
                recognitionReps: fsrsResult.state.recognitionReps,
                productionReps: fsrsResult.state.productionReps,
                contextReps: fsrsResult.state.contextReps,
                listeningReps: fsrsResult.state.listeningReps,
                formReps: fsrsResult.state.formReps,
                collocationReps: fsrsResult.state.collocationReps,
                calibratedGuesses: fsrsResult.state.calibratedGuesses,
                overconfidentErrors: fsrsResult.state.overconfidentErrors
            ))
        }

        let key = WordGameEngine.dateKey(for: now)
        let activeSecs = Int(min(60, max(1, (responseMs + 500) / 1000)))
        if let today = dailyLogs.first(where: { $0.dateKey == key }) {
            today.wordsReviewed += 1
            if eval.newlyLearned { today.wordsLearned += 1 }
            today.xpEarned += eval.xpAwarded
            today.studySeconds += activeSecs
            if eval.isCorrect { today.correctReviews += 1 }
        } else {
            modelContext.insert(DailyStudyLog(
                dateKey: key,
                wordsReviewed: 1,
                wordsLearned: eval.newlyLearned ? 1 : 0,
                xpEarned: eval.xpAwarded,
                roundsCompleted: 0,
                studySeconds: activeSecs,
                correctReviews: eval.isCorrect ? 1 : 0
            ))
        }
        try? modelContext.save()

        reviewedCount += 1
        currentIndex += 1
        flipped = false
        cardPresentedAt = .now
    }
}
