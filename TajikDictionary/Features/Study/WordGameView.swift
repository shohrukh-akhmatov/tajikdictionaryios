import SwiftData
import SwiftUI

enum GameDeckSource: Hashable {
    case smartMix
    case dueReviews
    case weakWords
    case saved
    case topic(String)
    case examPack(tag: String, label: String)

    var title: String {
        switch self {
        case .examPack(_, let label): return label
        case .smartMix: return AppLanguage.localized( "Smart Mix")
        case .dueReviews: return AppLanguage.localized( "Due Reviews")
        case .weakWords: return AppLanguage.localized( "Weak Words")
        case .saved: return AppLanguage.localized( "Saved")
        case .topic(let topic): return TopicLocalization.displayName(for: topic)
        }
    }
}

private enum CardPhase: Equatable {
    case answering
    case revealed
    case confirmed(word: String, xp: Int, wasSpellingPractice: Bool)

    var isFinished: Bool {
        if case .confirmed = self { return true }
        return false
    }
}

/// Captures one rendered exercise, even when the next exercise uses the same word ID.
struct BasicCategoryHintScope: Equatable {
    struct Learner: Equatable {
        let profileID: String
        let practiceSessionID: UUID
        let studyMode: DictionaryMode
    }

    let exerciseID: UUID
    let entryID: Int64
    let challenge: ChallengeKind
    let learner: Learner

    func canPresent(current: Self, roundLearner: Learner?, viewVisible: Bool, loading: Bool,
                    answering: Bool, roundFinished: Bool, existingHint: String?) -> Bool {
        self == current && roundLearner == learner && viewVisible && !loading
            && answering && !roundFinished && existingHint == nil
    }
}

struct WordGameView: View {
    @ScaledMetric(relativeTo: .title) private var textSize24: CGFloat = 24
    @ScaledMetric(relativeTo: .title) private var textSize26: CGFloat = 26
    @ScaledMetric(relativeTo: .title) private var textSize21: CGFloat = 21
    let source: GameDeckSource
    var roundSize: Int? = nil
    var isStarterRound: Bool = false
    var priorityCardIds: [Int64] = []

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @Query(sort: \FavoriteItem.addedAt, order: .reverse) private var favorites: [FavoriteItem]
    @Query private var progress: [FlashcardProgress]
    @Query private var dailyLogs: [DailyStudyLog]
    @Query private var coinRecords: [CoinTransactionRecord]

    @State private var queue: [GameRoundItem] = []
    @State private var initialCount: Int = 0
    @State private var graduatedCount: Int = 0
    @State private var isLoading = true
    @State private var hasStartedInitialRound = false

    // Active card state
    @State private var cardPresentedAt: Date = .now
    @State private var typedAnswer: String = ""
    @State private var selectedChoice: String?
    @State private var usedHint: Bool = false
    @State private var hintsUsedOnCard: Int = 0
    @State private var cardPhase: CardPhase = .answering
    @State private var lastAttempt: String = ""
    @State private var lastAttemptWasNearMiss: Bool = false
    @State private var wrongAttemptCountOnCard: Int = 0
    @State private var feedbackBanner: (text: String, isPositive: Bool)?
    @State private var progressiveHintText: String? = nil
    @State private var categoryHintExercise = UUID()
    @State private var categoryHintViewVisible = false
    @State private var categoryHintRoundLearner: BasicCategoryHintScope.Learner?
    @State private var appealSent: Bool = false
    @State private var coinsEarnedInRound: Int = 0
    @State private var consecutiveMisses: Int = 0
    @State private var mistakeExplanation: String? = nil
    @State private var mistakeAiLoading: Bool = false
    @State private var pendingMcGuessWindow: Bool = false
    @State private var showSentenceTranslation: Bool = false
    @State private var selectedConfidence: ConfidenceLevel? = nil
    @State private var roundSessionId: String = UUID().uuidString
    /// Lingvist-style inline answer field focus.
    @FocusState private var answerFocused: Bool

    // Round metrics
    @State private var roundRewardID: UUID? = nil
    @State private var roundGeneration: Int = 0
    @State private var comboCount: Int = 0
    @State private var sessionXp: Int = 0
    @State private var firstTryCorrectCount: Int = 0
    @State private var totalAttempts: Int = 0
    @State private var newlyLearnedInRound: Int = 0
    @State private var roundFinished = false
    @State private var lexiconStats: LexiconStats = .fallback

    private var currentItem: GameRoundItem? { queue.first }

    private var currentCategoryHintLearner: BasicCategoryHintScope.Learner {
        .init(profileID: settings.activeProfile.id, practiceSessionID: settings.practiceSessionID,
              studyMode: settings.studyMode)
    }

    private var completedRoundsCount: Int {
        dailyLogs.reduce(0) { $0 + $1.roundsCompleted }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView()
                } else if initialCount == 0 {
                    ContentUnavailableView(
                        AppLanguage.localized( "Nothing to practice yet"),
                        systemImage: "sparkles",
                        description: Text(AppLanguage.localized( "Save a few words or choose Smart Mix to start learning."))
                    )
                } else if roundFinished || queue.isEmpty {
                    roundSummaryView
                } else if let item = currentItem {
                    activeGameView(item: item)
                }
            }
            .navigationTitle(source.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        categoryHintViewVisible = false
                        categoryHintExercise = UUID()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(AppLanguage.localized( "Close"))
                }
                ToolbarItem(placement: .principal) {
                    StudyLanguageMenu(title: source.title)
                }
                if !roundFinished && initialCount > 0 {
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 8) {
                            if comboCount >= 2 {
                                Label("\(comboCount)×", systemImage: "flame.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.orange)
                            }
                            Text("+\(sessionXp) XP")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                        }
                    }
                }
            }
        }
        .task {
            await startNewRound()
        }
        .onAppear {
            categoryHintViewVisible = true
        }
        .onChange(of: settings.studyMode) { _, _ in
            categoryHintExercise = UUID()
            categoryHintRoundLearner = nil
            SpeechSpeaker.shared.stop()
            Task { await startNewRound() }
        }
        .onDisappear {
            categoryHintViewVisible = false
            categoryHintExercise = UUID()
            SpeechSpeaker.shared.stop()
        }
    }

    @ViewBuilder
    private func activeGameView(item: GameRoundItem) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 6) {
                    ProgressView(
                        value: Double(graduatedCount),
                        total: Double(max(1, initialCount))
                    )
                    .tint(Color.accentColor)

                    HStack {
                        Text("\(graduatedCount) / \(initialCount) \(AppLanguage.localized( "learned"))")
                        Spacer()
                        if queue.count > 1 {
                            Text("\(queue.count) \(AppLanguage.localized( "in queue"))")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                if isStarterRound && graduatedCount == 0 && wrongAttemptCountOnCard == 0 && cardPhase == .answering && item.challengeKind == .typing {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                        Text(AppLanguage.localized( "Type the missing word — tap Hint for a letter"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.textSecondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(AppTheme.accentSoft.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if consecutiveMisses >= 3 && cardPhase == .answering {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(AppLanguage.localized("Tricky stretch — want a gentler step?"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.textPrimary)
                        HStack(spacing: 12) {
                            if item.challengeKind != .multipleChoice {
                                Button(AppLanguage.localized("Multiple choice")) {
                                    if !queue.isEmpty {
                                        queue[0].challengeKind = .multipleChoice
                                    }
                                    consecutiveMisses = 0
                                }
                                .font(.caption.weight(.semibold))
                            }
                            Button(AppLanguage.localized("End round & save")) {
                                consecutiveMisses = 0
                                markRoundCompleted()
                                settings.refreshStats(for: settings.activeProfile.id, context: modelContext)
                                roundFinished = true
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppTheme.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                lingvistPromptCard(item: item)

                if let feedbackBanner {
                    HStack {
                        Text(feedbackBanner.text)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(feedbackBanner.isPositive ? .green : .orange)
                        Spacer()
                        if pendingMcGuessWindow && !settings.activeProfile.isChild {
                            Button(AppLanguage.localized("I guessed")) {
                                pendingMcGuessWindow = false
                                consecutiveMisses = 0
                                self.feedbackBanner = nil
                                completeAnswerImmediate(
                                    isCorrect: true,
                                    usedHintOrNearMiss: true,
                                    ratingOverride: .hard
                                )
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.adaptiveBordered)
                            .controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                }

                challengeArea(item: item)
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder
    private func lingvistPromptCard(item: GameRoundItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Tag chips row + post-answer audio button
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        statusBadge(for: item)

                        if item.isCollocation {
                            tagChip(
                                text: AppLanguage.localized( "Collocation"),
                                foreground: .purple,
                                background: Color.purple.opacity(0.12)
                            )
                        } else if let pos = item.card.pos {
                            tagChip(
                                text: pos.label,
                                foreground: .secondary,
                                background: Color.secondary.opacity(0.12)
                            )
                        }

                        if let hintTag = item.clozePrompt?.hintTag, !hintTag.isEmpty {
                            tagChip(
                                text: hintTag,
                                foreground: AppTheme.accent,
                                background: AppTheme.accentSoft
                            )
                        }

                        if let topic = item.card.topic, !topic.isEmpty {
                            tagChip(
                                text: TopicLocalization.displayName(for: topic),
                                foreground: .secondary,
                                background: Color.secondary.opacity(0.10)
                            )
                        }
                    }
                }

                if (cardPhase == .revealed || cardPhase.isFinished),
                   let locale = settings.studyMode.partner.speechLocaleIdentifier,
                   let speechText = speechSentence(for: item), !speechText.isEmpty {
                    Button {
                        SpeechSpeaker.shared.speak(
                            speechText,
                            localeIdentifier: locale,
                            rate: settings.avSpeechRate
                        )
                    } label: {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.subheadline)
                    }
                    .buttonStyle(.adaptiveBordered)
                    .controlSize(.small)
                }
            }

            // Hero incomplete sentence or fallback headword
            if let prompt = item.clozePrompt {
                clozeSentenceText(prompt: prompt)
                    .font(.system(size: textSize21 * settings.fontScale.multiplier, weight: .medium))
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(item.card.headword)
                    .font(.system(size: textSize26 * settings.fontScale.multiplier, weight: .bold))
                    .frame(maxWidth: .infinity, alignment: .leading)

                let partnerTitle = settings.studyMode.partner.title
                Text("\(settings.studyMode.base.title) → \(partnerTitle)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)

                if let cloze = item.clozeSentence {
                    Text(cloze)
                        .font(.title3.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Divider()

            // Bilingual translations (Base + Russian in EN mode when base != RU; Base only in RU mode)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    tajikTranslationRow(item: item)
                    if settings.studyMode.partner == .english && settings.studyMode.base != .russian {
                        russianTranslationRow(item: item)
                    }
                    sentenceTranslationSection(item: item)
                }
                Spacer(minLength: 0)
                if cardPhase == .revealed || cardPhase.isFinished,
                   let imageKey = WordImageCatalog.shared.imageKey(for: item.card.language, headword: item.card.headword) {
                    WordIllustrationView(imageKey: imageKey, size: 72, cornerRadius: 12)
                }
            }
        }
        .padding(18)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .dismissesKeyboardOnTap()
    }

    private func clozeSentenceText(prompt: ClozePrompt) -> Text {
        let blankText: Text
        switch cardPhase {
        case .answering:
            let display = typedAnswer.isEmpty ? "_____" : typedAnswer
            blankText = Text(display)
                .fontWeight(.bold)
                .foregroundColor(AppTheme.accent)
                .underline(true, color: AppTheme.accent)
        case .revealed:
            blankText = Text(prompt.target)
                .fontWeight(.bold)
                .foregroundColor(.orange)
                .underline(true, color: .orange)
        case .confirmed(let word, _, _):
            blankText = Text(word)
                .fontWeight(.bold)
                .foregroundColor(.green)
        }
        return Text(prompt.prefix) + blankText + Text(prompt.suffix)
    }

    @ViewBuilder
    private func tajikTranslationRow(item: GameRoundItem) -> some View {
        let baseLang = settings.studyMode.base
        HStack(alignment: .center, spacing: 8) {
            langBadge(baseLang.tag, color: baseLang.tagColor)
            Text(item.card.headword)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
        }
    }

    @ViewBuilder
    private func russianTranslationRow(item: GameRoundItem) -> some View {
        let missingWordRu = item.clozePrompt?.translationRuHighlight?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ruWord = (missingWordRu?.isEmpty == false ? missingWordRu : nil) ?? item.previewRu
        if let ruWord, !ruWord.isEmpty {
            HStack(alignment: .center, spacing: 8) {
                langBadge("RU", color: Language.russian.tagColor)
                Text(ruWord)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func sentenceTranslationSection(item: GameRoundItem) -> some View {
        let baseSentence: String? = {
            switch settings.studyMode.base {
            case .uzbek: return item.clozePrompt?.translationUz
            case .russian: return item.clozePrompt?.translationRu
            default: return item.clozePrompt?.translationTg
            }
        }()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBase = (baseSentence?.isEmpty == false) ? baseSentence : nil
        let ruSentence: String? = (settings.studyMode.partner == .english && settings.studyMode.base != .russian)
            ? item.clozePrompt?.translationRu?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let cleanRu = (ruSentence?.isEmpty == false) ? ruSentence : nil

        if cleanBase != nil || cleanRu != nil {
            let revealedOrToggled = showSentenceTranslation || cardPhase == .revealed || cardPhase.isFinished
            if !revealedOrToggled && cardPhase == .answering {
                Button(AppLanguage.localized("Sentence translation")) {
                    showSentenceTranslation = true
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.adaptiveBorderless)
            } else if revealedOrToggled {
                VStack(alignment: .leading, spacing: 3) {
                    if let cleanBase {
                        Text(cleanBase)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let cleanRu {
                        Text(cleanRu)
                            .font(.caption)
                            .foregroundStyle(.secondary.opacity(0.85))
                    }
                }
            }
        }
    }

    private func langBadge(_ code: String, color: Color) -> some View {
        Text(code)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func tagChip(text: String, foreground: Color, background: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(background, in: Capsule())
    }

    @ViewBuilder
    private func statusBadge(for item: GameRoundItem) -> some View {
        let (label, color): (String, Color) = {
            if item.hadMistakeInRound {
                let remaining = max(1, item.requiredCorrectInRound - item.correctInRound)
                return ("\(AppLanguage.localized( "Practice")) ×\(remaining)", .orange)
            } else if item.isNewWord {
                return (AppLanguage.localized( "New"), .blue)
            } else {
                return (AppLanguage.localized( "Review"), .green)
            }
        }()

        Text(label)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
    }

    @ViewBuilder
    private func challengeArea(item: GameRoundItem) -> some View {
        switch item.challengeKind {
        case .multipleChoice:
            VStack(spacing: 10) {
                ForEach(item.choices, id: \.self) { choice in
                    Button {
                        handleMultipleChoice(choice, item: item)
                    } label: {
                        HStack {
                            Text(choice)
                                .font(.body.weight(.semibold))
                            Spacer()
                        }
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(
                            choiceBackground(choice: choice, correct: item.targetAnswer),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                    }
                    .buttonStyle(.adaptivePlain)
                    .disabled(selectedChoice != nil || cardPhase == .revealed)
                }
            }

            if cardPhase == .revealed {
                mistakeDiagnosisSection(item: item, attempt: selectedChoice ?? "")
                Button {
                    requeueAfterReveal(item: item)
                } label: {
                    Text(AppLanguage.localized( "Got it, practice again"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .controlSize(.large)
            } else {
                HStack {
                    Button(role: .destructive) {
                        revealAnswer(item: item)
                    } label: {
                        Label(AppLanguage.localized( "Show answer"), systemImage: "eye")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.adaptiveBordered)
                    Spacer()
                }
                .padding(.top, 4)
            }

        case .wordBuilder, .typing:
            typingAnswerArea(item: item)
        }
    }

    /// Lingvist-style inline recall & spelling verification area.
    @ViewBuilder
    private func typingAnswerArea(item: GameRoundItem) -> some View {
        if case let .confirmed(word, xp, wasSpellingPractice) = cardPhase {
            Button {
                advanceAfterConfirmed(item: item, confirmedWord: word, wasSpellingPractice: wasSpellingPractice)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(
                        wasSpellingPractice
                            ? AppLanguage.localized( "Spelling practiced — we'll ask again soon.")
                            : (xp > 0 ? "\(AppLanguage.localized( "Correct!")) +\(xp) XP" : AppLanguage.localized( "Correct!"))
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
                    Spacer()
                }
                .padding(14)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.adaptivePlain)
        } else {
            let hasInput = !typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            VStack(alignment: .leading, spacing: 12) {
                if cardPhase == .revealed {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppLanguage.localized( "Type “\(item.buildTarget)” to practice spelling"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                        if !lastAttempt.isEmpty {
                            answerDiff(lastAttempt, correct: item.buildTarget)
                                .font(.body.weight(.semibold))
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else if !lastAttempt.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(
                            lastAttemptWasNearMiss
                                ? AppLanguage.localized( "Almost! Check the spelling")
                                : AppLanguage.localized( "Not quite — fix the spelling or tap Hint")
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                        answerDiff(lastAttempt, correct: item.buildTarget)
                            .font(.title3.weight(.semibold))
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 6) {
                    let placeholder = item.isCollocation
                        ? AppLanguage.localized( "Type the missing phrase")
                        : AppLanguage.localized( "Type the missing word")
                    ZStack(alignment: .leading) {
                        if typedAnswer.isEmpty {
                            Text(placeholder)
                                .font(.title3.weight(.medium))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .allowsHitTesting(false)
                        }
                        TextField("", text: $typedAnswer)
                            .focused($answerFocused)
                            .textFieldStyle(.plain)
                            .font(.system(size: textSize24 * settings.fontScale.multiplier, weight: .semibold))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit {
                                guard hasInput else { return }
                                if cardPhase == .revealed {
                                    submitRevealedSpelling(typedAnswer, item: item)
                                } else {
                                    submitTextAnswer(typedAnswer, item: item)
                                }
                            }
                    }
                    .padding(.vertical, 8)

                    Rectangle()
                        .fill(answerFocused ? Color.accentColor : Color.secondary.opacity(0.35))
                        .frame(height: 2)
                        .animation(.easeInOut(duration: 0.15), value: answerFocused)

                    SpecialCharKeyboardBar(targetLanguage: settings.studyMode.partner) { tok in
                        typedAnswer += tok
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { answerFocused = true }
                .task(id: item.id) {
                    try? await Task.sleep(for: .milliseconds(120))
                    answerFocused = true
                }

                if let progressiveHintText {
                    Text(progressiveHintText)
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if cardPhase == .answering {
                    HStack(spacing: 8) {
                        ForEach(ConfidenceLevel.allCases, id: \.rawValue) { level in
                            let selected = selectedConfidence == level
                            Button {
                                selectedConfidence = selected ? nil : level
                            } label: {
                                Text(level.rawValue.capitalized)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(selected ? AppTheme.accentSoft : AppTheme.cardSubtle, in: Capsule())
                                    .foregroundStyle(selected ? AppTheme.accent : AppTheme.textSecondary)
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                        Spacer()
                    }

                    let balance = coinRecords.filter { $0.status != "reversed" && $0.status != "rejected" }.reduce(0) { $0 + $1.amount }
                    let renderedHint = BasicCategoryHintScope(
                        exerciseID: categoryHintExercise, entryID: item.id, challenge: item.challengeKind,
                        learner: currentCategoryHintLearner
                    )
                    HStack(spacing: 6) {
                        Button(AppLanguage.localized("Free hint (Category)")) {
                            guard let current = currentItem,
                                  renderedHint.canPresent(
                                    current: BasicCategoryHintScope(
                                        exerciseID: categoryHintExercise, entryID: current.id, challenge: current.challengeKind,
                                        learner: currentCategoryHintLearner
                                    ),
                                    roundLearner: categoryHintRoundLearner, viewVisible: categoryHintViewVisible,
                                    loading: isLoading, answering: cardPhase == .answering, roundFinished: roundFinished,
                                    existingHint: progressiveHintText
                                  ) else { return }
                            progressiveHintText = ZeroWillpowerEngine.buildProgressiveHint(
                                tier: .category,
                                posLabel: item.card.pos?.label,
                                topic: item.card.topic,
                                contextSentence: item.clozePrompt.map { "\($0.prefix)___\($0.suffix)" },
                                targetAnswer: item.buildTarget
                            )
                        }
                        .font(.caption2.weight(.semibold))
                        .buttonStyle(.adaptiveBordered)
                        .disabled(progressiveHintText != nil || !categoryHintViewVisible || isLoading
                                  || categoryHintRoundLearner != renderedHint.learner)

                        Button(AppLanguage.localized("Context clue (5 coins)")) {
                            if settings.spendCoins(amount: 5, kind: "spend_hint_2", reason: "Context hint", context: modelContext) {
                                progressiveHintText = ZeroWillpowerEngine.buildProgressiveHint(
                                    tier: .collocation,
                                    posLabel: item.card.pos?.label,
                                    topic: item.card.topic,
                                    contextSentence: item.clozePrompt.map { "\($0.prefix)___\($0.suffix)" },
                                    targetAnswer: item.buildTarget
                                )
                            }
                        }
                        .font(.caption2.weight(.semibold))
                        .buttonStyle(.adaptiveBordered)
                        .disabled(balance < 5)

                        Button(AppLanguage.localized("First letter (5 coins)")) {
                            if settings.spendCoins(amount: 5, kind: "spend_hint_3", reason: "Letter hint", context: modelContext) {
                                progressiveHintText = ZeroWillpowerEngine.buildProgressiveHint(
                                    tier: .form,
                                    posLabel: item.card.pos?.label,
                                    topic: item.card.topic,
                                    contextSentence: item.clozePrompt.map { "\($0.prefix)___\($0.suffix)" },
                                    targetAnswer: item.buildTarget
                                )
                            }
                        }
                        .font(.caption2.weight(.semibold))
                        .buttonStyle(.adaptiveBordered)
                        .disabled(balance < 5)
                    }
                }

                if cardPhase == .revealed {
                    mistakeDiagnosisSection(item: item, attempt: lastAttempt)
                }

                if !lastAttempt.isEmpty && cardPhase != .answering && !appealSent {
                    Button("Report answer") {
                        appealSent = true
                        let typed = lastAttempt
                        Task {
                            _ = await SupabaseSyncClient.shared.submitContentFeedback(
                                installId: settings.installId,
                                entryId: item.card.entryId,
                                headword: item.card.headword,
                                feedbackType: "answer_appeal",
                                payload: ["typed": typed, "expected": item.buildTarget]
                            )
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.adaptiveBorderless)
                }

                let canHint = cardPhase == .answering && WordGameEngine.canUseHint(
                    currentInput: typedAnswer,
                    target: item.buildTarget,
                    hintsUsed: hintsUsedOnCard
                )
                HStack(spacing: 10) {
                    Button {
                        guard canHint else { return }
                        usedHint = true
                        typedAnswer = WordGameEngine.nextHintText(
                            currentInput: typedAnswer,
                            target: item.buildTarget,
                            hintsUsed: hintsUsedOnCard
                        )
                        hintsUsedOnCard += 1
                        answerFocused = true
                    } label: {
                        Label(AppLanguage.localized( "Hint"), systemImage: "lightbulb")
                    }
                    .buttonStyle(.adaptiveBordered)
                    .controlSize(.large)
                    .disabled(!canHint)

                    if cardPhase == .answering && !hasInput {
                        Button {
                            revealAnswer(item: item)
                        } label: {
                            Label(AppLanguage.localized( "Learn the word"), systemImage: "eye")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .controlSize(.large)
                    } else {
                        Button {
                            if cardPhase == .revealed {
                                submitRevealedSpelling(typedAnswer, item: item)
                            } else {
                                submitTextAnswer(typedAnswer, item: item)
                            }
                        } label: {
                            Text(AppLanguage.localized( "Check"))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .controlSize(.large)
                        .disabled(!hasInput)
                    }
                }

                HStack {
                    if cardPhase == .revealed {
                        Button {
                            requeueAfterReveal(item: item)
                        } label: {
                            Text(AppLanguage.localized( "Skip & practice later"))
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.adaptiveBorderless)
                    } else if hasInput {
                        Button(role: .destructive) {
                            revealAnswer(item: item)
                        } label: {
                            Label(AppLanguage.localized( "Show answer"), systemImage: "eye")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.adaptiveBorderless)
                    }

                    Spacer()

                    if item.isNewWord && !settings.activeProfile.isChild && cardPhase == .answering && !usedHint && wrongAttemptCountOnCard == 0 {
                        Button {
                            markAlreadyKnown(item: item)
                        } label: {
                            Text(AppLanguage.localized( "Already know"))
                                .font(.subheadline)
                        }
                        .buttonStyle(.adaptiveBorderless)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    /// Character-level diff: green = right letter, red = wrong or extra letter.
    private func answerDiff(_ typed: String, correct: String) -> Text {
        let cells = WordGameEngine.diffCharacters(typed: typed, correct: correct)
        var out = Text("")
        for cell in cells {
            out = out + Text(String(cell.char)).foregroundColor(cell.isMatch ? .green : .red)
        }
        return out
    }

    private var roundSummaryView: some View {
        let accuracy = totalAttempts > 0 ? Int((Double(firstTryCorrectCount) / Double(totalAttempts) * 100).rounded()) : 0
        let summary = WordGameEngine.computeSummary(
            progress: progress.map(\.snapshot),
            logs: dailyLogs.map(\.snapshot),
            dailyGoal: settings.dailyGoal,
            lexiconStats: lexiconStats,
            placementLevel: settings.placementLevel,
            placementBaselineWords: settings.placementBaselineWords
        )
        let nextSize = WordGameEngine.recommendedRoundSize(
            completedRounds: completedRoundsCount,
            profileKind: settings.activeProfile.kind
        )
        let isStillWarmUp = WordGameEngine.isStarterWarmUp(completedRounds: completedRoundsCount)

        return ScrollView {
            VStack(spacing: 20) {
                HStack(spacing: 12) {
                    ProfileAvatarCircle(
                        avatar: settings.activeProfile.avatar,
                        colorHex: settings.activeProfile.colorHex,
                        size: 46,
                        fontSize: 22
                    )
                    Image(systemName: "trophy.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(.yellow)
                }
                .padding(.top, 12)

                Text(AppLanguage.localized( "Round complete, \(settings.activeProfile.localizedDisplayName)!"))
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)

                Text(AppLanguage.localized("What improved today"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.accent)

                Text(
                    isStillWarmUp
                        ? AppLanguage.localized( "Great start! Try \(nextSize) cards next to lock in your habit.")
                        : AppLanguage.localized( "Every word in this round was practiced until learned.")
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

                let weeklyHabit = ZeroWillpowerEngine.computeWeeklyHabit(logs: dailyLogs.map(\.snapshot), goalDays: settings.weeklyGoalDays)
                Text("\(weeklyHabit.completedDaysThisWeek) of \(weeklyHabit.goalDays) learning days this week" + (coinsEarnedInRound > 0 ? " · +\(coinsEarnedInRound) coins" : ""))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.success)

                HStack(spacing: 12) {
                    statPill(value: "+\(sessionXp)", label: "XP", color: .blue)
                    statPill(value: totalAttempts == 0 ? "—" : "\(accuracy)%", label: AppLanguage.localized( "Accuracy"), color: .green)
                    statPill(value: "\(summary.currentStreakDays)d", label: AppLanguage.localized( "Streak"), color: .orange)
                }

                HStack(spacing: 10) {
                    Text("\(summary.cefrLevel.rawValue) · \(String(format: "%.1f%%", summary.textRecognitionPercent)) \(AppLanguage.localized( "Text recognized"))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())

                    if summary.todayReviewed >= summary.dailyGoal {
                        Label(AppLanguage.localized( "Daily goal met"), systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.green.opacity(0.12), in: Capsule())
                    }
                }

                if newlyLearnedInRound > 0 {
                    Text("New words started: \(newlyLearnedInRound) · Periodic reviews scheduled automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 10) {
                    ShareCardButton(
                        content: .round(
                            xp: sessionXp,
                            accuracy: accuracy,
                            newWords: newlyLearnedInRound,
                            streakDays: summary.currentStreakDays,
                            cefr: summary.cefrLevel.rawValue
                        ),
                        prominent: true
                    )

                    Button {
                        Task { await startNewRound() }
                    } label: {
                        Text(
                            isStillWarmUp
                                ? AppLanguage.localized( "Start \(nextSize)-Card Round →")
                                : AppLanguage.localized( "Play Another Round")
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .controlSize(.large)

                    Button {
                        if settings.activeProfile.isChild {
                            dismiss()
                        } else {
                            AdsManager.shared.showInterstitialIfDue { dismiss() }
                        }
                    } label: {
                        Text(AppLanguage.localized( "Done"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBordered)
                    .controlSize(.large)
                }
                .padding(.top, 8)
            }
            .padding(24)
        }
    }

    private func statPill(value: String, label: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.title2.bold())
                .foregroundStyle(color)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func choiceBackground(choice: String, correct: String) -> Color {
        if cardPhase == .revealed && choice.caseInsensitiveCompare(correct) == .orderedSame {
            return Color.green.opacity(0.22)
        }
        guard let selectedChoice else { return Color.secondary.opacity(0.12) }
        if choice.caseInsensitiveCompare(correct) == .orderedSame { return Color.green.opacity(0.22) }
        if choice == selectedChoice { return Color.red.opacity(0.22) }
        return Color.secondary.opacity(0.08)
    }

    private func speechSentence(for item: GameRoundItem) -> String? {
        if let full = item.clozePrompt?.fullSentence, !full.isEmpty {
            return full
        }
        return item.buildTarget
    }

    private func speakSentence(for item: GameRoundItem) {
        guard let locale = settings.studyMode.partner.speechLocaleIdentifier,
              let text = speechSentence(for: item), !text.isEmpty else { return }
        SpeechSpeaker.shared.speak(text, localeIdentifier: locale, rate: settings.avSpeechRate)
    }

    // MARK: - Actions & Persistence

    private func startNewRound() async {
        roundGeneration += 1
        let generation = roundGeneration
        roundRewardID = UUID()
        isLoading = true
        categoryHintRoundLearner = nil
        roundFinished = false
        graduatedCount = 0
        comboCount = 0
        consecutiveMisses = 0
        sessionXp = 0
        firstTryCorrectCount = 0
        totalAttempts = 0
        newlyLearnedInRound = 0
        coinsEarnedInRound = 0
        resetCardInputs()

        lexiconStats = (try? await repository?.lexiconStats()) ?? .fallback
        guard generation == roundGeneration, !Task.isCancelled else { return }
        let hintRoundLearner = currentCategoryHintLearner
        let mode = hintRoundLearner.studyMode
        let resolvedRoundSize: Int
        if !hasStartedInitialRound, let explicitSize = roundSize {
            resolvedRoundSize = explicitSize
        } else {
            resolvedRoundSize = WordGameEngine.recommendedRoundSize(
                completedRounds: completedRoundsCount,
                profileKind: settings.activeProfile.kind
            )
        }
        hasStartedInitialRound = true

        let progressById = Dictionary(uniqueKeysWithValues: progress.map { ($0.entryId, $0.snapshot) })
        let focusHeadwords: Set<String> = settings.aiMemoryEnabled
            ? Set(settings.recurringFocusWords.map { $0.lowercased() })
            : []
        let pool: [WordCardCandidate]
        let selected: [WordCardCandidate]
        let preferStarter = isStarterRound || completedRoundsCount == 0
        if !priorityCardIds.isEmpty {
            pool = (try? await repository?.learningCandidates(forEntryIds: priorityCardIds, mode: mode)) ?? []
            let byId = Dictionary(uniqueKeysWithValues: pool.map { ($0.entryId, $0) })
            let ordered = priorityCardIds.compactMap { byId[$0] }
            let offset = ordered.isEmpty ? 0 : ((generation - 1) * resolvedRoundSize) % ordered.count
            selected = Array((ordered.dropFirst(offset) + ordered.prefix(offset)).prefix(resolvedRoundSize))
        } else {
        switch source {
        case .smartMix:
            let studiedOrSkippedIds = Set(progress.filter { $0.isKnownSkipped || $0.lastReviewedAt != nil }.map(\.entryId))
            let startOffset = settings.hasCompletedPlacement ? settings.placementBaselineWords : 0
            let frontierPool = (try? await repository?.learningCandidates(
                topic: nil,
                mode: mode,
                startOffset: startOffset,
                excludingIds: studiedOrSkippedIds,
                preferCloze: true,
                limit: 100
            )) ?? []
            let activeIds = progress.filter { !$0.isKnownSkipped && $0.lastReviewedAt != nil }.map(\.entryId)
            let activeCandidates = (try? await repository?.learningCandidates(forEntryIds: activeIds, mode: mode)) ?? []
            var seen = Set<Int64>()
            var merged: [WordCardCandidate] = []
            for item in activeCandidates + frontierPool {
                if seen.insert(item.entryId).inserted {
                    merged.append(item)
                }
            }
            pool = merged
            selected = WordGameEngine.buildRoundQueue(
                candidates: pool,
                progressById: progressById,
                now: .now,
                roundSize: resolvedRoundSize,
                targetMaxFrequency: nil,
                preferStarterCloze: preferStarter,
                preferClozeCards: true,
                priorityHeadwords: focusHeadwords
            )
        case .dueReviews:
            let activeIds = progress.filter { !$0.isKnownSkipped && $0.lastReviewedAt != nil }.map(\.entryId)
            pool = (try? await repository?.learningCandidates(forEntryIds: activeIds, mode: mode)) ?? []
            selected = WordGameEngine.buildDueRoundQueue(
                candidates: pool,
                progressById: progressById,
                now: .now,
                roundSize: resolvedRoundSize
            )
        case .weakWords:
            let weakIds = progress.filter {
                !$0.isKnownSkipped && ($0.lapses > 0 || ($0.lastReviewedAt != nil && $0.masteryStage <= 1) || $0.stabilityDays < 2.0)
            }.map(\.entryId)
            pool = (try? await repository?.learningCandidates(forEntryIds: weakIds, mode: mode)) ?? []
            selected = WordGameEngine.buildWeakRoundQueue(
                candidates: pool,
                progressById: progressById,
                roundSize: resolvedRoundSize
            )
        case .topic(let topic):
            pool = (try? await repository?.learningCandidates(topic: topic, mode: mode, preferCloze: true, limit: 250)) ?? []
            selected = WordGameEngine.buildRoundQueue(
                candidates: pool,
                progressById: progressById,
                now: .now,
                roundSize: resolvedRoundSize,
                targetMaxFrequency: nil,
                preferStarterCloze: preferStarter,
                preferClozeCards: true,
                priorityHeadwords: focusHeadwords
            )
        case .examPack(let tag, _):
            pool = (try? await repository?.examPackCandidates(examTag: tag, mode: mode, limit: 150)) ?? []
            selected = WordGameEngine.buildRoundQueue(
                candidates: pool,
                progressById: progressById,
                now: .now,
                roundSize: resolvedRoundSize,
                targetMaxFrequency: nil,
                preferStarterCloze: preferStarter,
                preferClozeCards: true,
                priorityHeadwords: focusHeadwords
            )
        case .saved:
            let ids = favorites.map(\.entryId)
            pool = (try? await repository?.learningCandidates(forEntryIds: ids, mode: mode, canonicalizeToTajik: true)) ?? []
            selected = WordGameEngine.buildRoundQueue(
                candidates: pool,
                progressById: progressById,
                now: .now,
                roundSize: resolvedRoundSize,
                targetMaxFrequency: nil,
                preferStarterCloze: preferStarter,
                priorityHeadwords: focusHeadwords
            )
        }
        }

        let distractorPool: [WordCardCandidate]
        if pool.count >= 8 {
            distractorPool = pool
        } else {
            let extra = (try? await repository?.learningCandidates(topic: nil, mode: mode, limit: 150)) ?? []
            var seenIds = Set<Int64>()
            distractorPool = (pool + extra).filter { seenIds.insert($0.entryId).inserted }
        }
        let fallbackDistractors = distractorPool
            .map { WordGameEngine.primaryTargetWord($0.preview) }
            .filter { !$0.isEmpty }
        let rawItems = WordGameEngine.makeRoundItems(
            selected: selected,
            allPool: distractorPool,
            fallbackDistractors: fallbackDistractors,
            progressById: progressById,
            studyMode: mode
        )
        let items: [GameRoundItem] = settings.activeProfile.isChild
            ? rawItems.map { item in
                var copy = item
                copy.challengeKind = .multipleChoice
                return copy
            }
            : rawItems

        guard generation == roundGeneration, !Task.isCancelled else { return }
        queue = items
        initialCount = items.count
        cardPresentedAt = .now
        categoryHintRoundLearner = hintRoundLearner
        isLoading = false
    }

    private func handleMultipleChoice(_ choice: String, item: GameRoundItem) {
        selectedChoice = choice
        let isCorrect = choice.caseInsensitiveCompare(item.targetAnswer) == .orderedSame
        if isCorrect {
            feedbackBanner = (AppLanguage.localized( "Correct!"), true)
            speakSentence(for: item)
            let gen = roundGeneration
            let expectedId = item.id
            let allowGuessWindow = !settings.activeProfile.isChild
            if allowGuessWindow { pendingMcGuessWindow = true }
            Task {
                try? await Task.sleep(for: .milliseconds(allowGuessWindow ? 850 : 320))
                guard roundGeneration == gen,
                      currentItem?.id == expectedId,
                      (!allowGuessWindow || pendingMcGuessWindow) else { return }
                pendingMcGuessWindow = false
                completeAnswerImmediate(isCorrect: true, usedHintOrNearMiss: false)
            }
        } else {
            revealAnswer(item: item)
        }
    }

    private func submitTextAnswer(_ input: String, item: GameRoundItem) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        switch WordGameEngine.checkTypedAnswer(input: trimmed, target: item.buildTarget, acceptedAnswers: item.acceptedAnswers) {
        case .exact:
            KeyboardDismisser.dismiss()
            let xp = persistEvaluation(
                card: item.card,
                isCorrect: true,
                usedHintOrNearMiss: usedHint || wrongAttemptCountOnCard > 0,
                responseMs: elapsedMs(),
                wasRetriedInRound: item.hadMistakeInRound,
                skill: skillForItem(item),
                confidence: selectedConfidence,
                isCollocation: (item.clozePrompt?.isCollocation ?? false) || (item.clozePrompt != nil && item.challengeKind == .typing),
                isFormPrompt: item.challengeKind == .typing || item.challengeKind == .wordBuilder
            )
            sessionXp += xp
            totalAttempts += 1
            if !item.hadMistakeInRound && wrongAttemptCountOnCard == 0 {
                firstTryCorrectCount += 1
            }
            if !usedHint && wrongAttemptCountOnCard == 0 && !item.hadMistakeInRound {
                consecutiveMisses = 0
            }
            comboCount += 1
            lastAttempt = ""
            lastAttemptWasNearMiss = false
            cardPhase = .confirmed(word: trimmed, xp: xp, wasSpellingPractice: false)
            speakSentence(for: item)
            scheduleAutoAdvance(for: item, confirmedWord: trimmed, wasSpellingPractice: false)
        case .tajikLetterNearMiss:
            lastAttempt = trimmed
            lastAttemptWasNearMiss = true
            wrongAttemptCountOnCard += 1
            usedHint = true
            answerFocused = true
        case .wrong:
            lastAttempt = trimmed
            lastAttemptWasNearMiss = false
            wrongAttemptCountOnCard += 1
            totalAttempts += 1
            comboCount = 0
            if wrongAttemptCountOnCard >= 2 {
                revealAnswer(item: item, alreadyCountedAttempt: true)
            } else {
                answerFocused = true
            }
        }
    }

    private func submitRevealedSpelling(_ input: String, item: GameRoundItem) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if WordGameEngine.checkTypedAnswer(input: trimmed, target: item.buildTarget, acceptedAnswers: item.acceptedAnswers) == .exact {
            KeyboardDismisser.dismiss()
            lastAttempt = ""
            lastAttemptWasNearMiss = false
            cardPhase = .confirmed(word: item.buildTarget, xp: 0, wasSpellingPractice: true)
            speakSentence(for: item)
            scheduleAutoAdvance(for: item, confirmedWord: item.buildTarget, wasSpellingPractice: true)
        } else {
            lastAttempt = trimmed
            answerFocused = true
        }
    }

    private func scheduleAutoAdvance(for item: GameRoundItem, confirmedWord: String, wasSpellingPractice: Bool) {
        let gen = roundGeneration
        let expectedId = item.id
        Task {
            try? await Task.sleep(for: .milliseconds(1000))
            guard roundGeneration == gen,
                  currentItem?.id == expectedId,
                  cardPhase.isFinished else { return }
            advanceAfterConfirmed(item: item, confirmedWord: confirmedWord, wasSpellingPractice: wasSpellingPractice)
        }
    }

    private func revealAnswer(item: GameRoundItem, alreadyCountedAttempt: Bool = false) {
        guard cardPhase != .revealed else { return }
        if !alreadyCountedAttempt {
            totalAttempts += 1
            comboCount = 0
        }
        consecutiveMisses += 1
        cardPhase = .revealed
        feedbackBanner = nil
        speakSentence(for: item)
        if settings.aiMemoryEnabled {
            settings.recordMistakeWord(item.card.headword)
        }
        persistEvaluation(
            card: item.card,
            isCorrect: false,
            usedHintOrNearMiss: false,
            responseMs: elapsedMs(),
            wasRetriedInRound: item.hadMistakeInRound,
            skill: skillForItem(item),
            confidence: selectedConfidence,
            isCollocation: (item.clozePrompt?.isCollocation ?? false) || (item.clozePrompt != nil && item.challengeKind == .typing),
            isFormPrompt: item.challengeKind == .typing || item.challengeKind == .wordBuilder
        )
        if item.challengeKind == .multipleChoice {
            KeyboardDismisser.dismiss()
        } else {
            typedAnswer = ""
            answerFocused = true
        }
    }

    private func advanceAfterConfirmed(item: GameRoundItem, confirmedWord: String, wasSpellingPractice: Bool) {
        guard !queue.isEmpty else { return }
        var head = queue.removeFirst()
        if wasSpellingPractice {
            head.hadMistakeInRound = true
            head.requiredCorrectInRound = 2
            head.correctInRound = 0
            let insertAt = WordGameEngine.reinsertIndex(remainingCount: queue.count)
            queue.insert(head, at: insertAt)
        } else {
            head.correctInRound += 1
            if head.correctInRound < head.requiredCorrectInRound {
                let insertAt = WordGameEngine.reinsertIndex(remainingCount: queue.count)
                queue.insert(head, at: insertAt)
            } else {
                graduatedCount += 1
            }
        }

        resetCardInputs()
        if queue.isEmpty {
            markRoundCompleted()
            settings.refreshStats(for: settings.activeProfile.id, context: modelContext)
            roundFinished = true
        } else {
            cardPresentedAt = .now
        }
    }

    private func requeueAfterReveal(item: GameRoundItem) {
        guard !queue.isEmpty else { return }
        var head = queue.removeFirst()
        head.hadMistakeInRound = true
        head.requiredCorrectInRound = 2
        head.correctInRound = 0
        let insertAt = WordGameEngine.reinsertIndex(remainingCount: queue.count)
        queue.insert(head, at: insertAt)
        resetCardInputs()
        cardPresentedAt = .now
    }

    private func completeAnswerImmediate(
        isCorrect: Bool,
        usedHintOrNearMiss: Bool,
        ratingOverride: FsrsRating? = nil
    ) {
        guard !queue.isEmpty else { return }
        var item = queue.removeFirst()
        totalAttempts += 1
        if !item.hadMistakeInRound && isCorrect {
            firstTryCorrectCount += 1
        }
        if isCorrect {
            comboCount += 1
            if !usedHintOrNearMiss {
                consecutiveMisses = 0
            }
            if ratingOverride == .hard {
                item.hadMistakeInRound = true
                item.requiredCorrectInRound = max(2, item.requiredCorrectInRound)
            } else {
                item.correctInRound += 1
            }
        } else {
            comboCount = 0
        }

        let xp = persistEvaluation(
            card: item.card,
            isCorrect: isCorrect,
            usedHintOrNearMiss: usedHintOrNearMiss,
            responseMs: elapsedMs(),
            wasRetriedInRound: item.hadMistakeInRound,
            skill: skillForItem(item),
            confidence: selectedConfidence,
            isCollocation: (item.clozePrompt?.isCollocation ?? false) || (item.clozePrompt != nil && item.challengeKind == .typing),
            isFormPrompt: item.challengeKind == .typing || item.challengeKind == .wordBuilder,
            ratingOverride: ratingOverride
        )
        sessionXp += xp

        if item.correctInRound < item.requiredCorrectInRound {
            let insertAt = WordGameEngine.reinsertIndex(remainingCount: queue.count)
            queue.insert(item, at: insertAt)
        } else {
            graduatedCount += 1
        }

        resetCardInputs()
        if queue.isEmpty {
            markRoundCompleted()
            settings.refreshStats(for: settings.activeProfile.id, context: modelContext)
            roundFinished = true
        } else {
            cardPresentedAt = .now
        }
    }

    private func markAlreadyKnown(item: GameRoundItem) {
        let now = Date.now
        let future = now.addingTimeInterval(180 * WordGameEngine.daySeconds)
        if let existing = progress.first(where: { $0.entryId == item.card.entryId }) {
            existing.revokeSavedPracticeTargetReceiptForUnwitnessedMutation()
            existing.isKnownSkipped = true
            existing.masteryStage = 4
            existing.stabilityDays = 180
            existing.lastReviewedAt = now
            existing.nextReviewAt = future
        } else {
            modelContext.insert(FlashcardProgress(
                entryId: item.card.entryId,
                lang: item.card.language.rawValue,
                headword: item.card.headword,
                preview: item.card.preview,
                repetitions: 1,
                intervalDays: 180,
                easeFactor: 2.5,
                nextReviewAt: future,
                masteryStage: 4,
                stabilityDays: 180,
                lapses: 0,
                lastReviewedAt: now,
                isKnownSkipped: true
            ))
        }
        try? modelContext.save()

        if !queue.isEmpty {
            queue.removeFirst()
            graduatedCount += 1
        }
        resetCardInputs()
        if queue.isEmpty {
            markRoundCompleted()
            settings.refreshStats(for: settings.activeProfile.id, context: modelContext)
            roundFinished = true
        } else {
            cardPresentedAt = .now
        }
    }

    private func skillForItem(_ item: GameRoundItem) -> LearningSkill {
        if item.clozePrompt != nil && item.challengeKind == .typing { return .context }
        if item.challengeKind == .typing || item.challengeKind == .wordBuilder { return .production }
        return .recognition
    }

    @discardableResult
    private func persistEvaluation(
        card: WordCardCandidate,
        isCorrect: Bool,
        usedHintOrNearMiss: Bool,
        responseMs: Int64,
        wasRetriedInRound: Bool,
        skill: LearningSkill = .recognition,
        confidence: ConfidenceLevel? = nil,
        isCollocation: Bool = false,
        isFormPrompt: Bool = false,
        ratingOverride: FsrsRating? = nil
    ) -> Int {
        let now = Date.now
        let existing = progress.first { $0.entryId == card.entryId }
        let (updated, xpAwarded, newlyLearned) = WordGameEngine.evaluateAnswer(
            existing: existing?.snapshot,
            entryId: card.entryId,
            isCorrect: isCorrect,
            usedHintOrNearMiss: usedHintOrNearMiss,
            responseMs: responseMs,
            wasRetriedInRound: wasRetriedInRound,
            now: now
        )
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
        let elapsedDays = existing?.lastReviewedAt.map { max(0.0, now.timeIntervalSince($0) / FsrsScheduler.daySeconds) } ?? 0.0
        let fsrsRating = FsrsScheduler.ratingForGameOutcome(
            isCorrect: isCorrect,
            usedHintOrNearMiss: usedHintOrNearMiss,
            wasRetriedInRound: wasRetriedInRound,
            explicitOverride: ratingOverride
        )
        let fsrsRes = FsrsScheduler.review(
            current: currentFsrs,
            rating: fsrsRating,
            elapsedDays: elapsedDays,
            now: now,
            context: ReviewContext(
                skill: skill,
                confidence: confidence,
                isCollocation: isCollocation,
                isFormPrompt: isFormPrompt
            )
        )

        if let existing {
            existing.revokeSavedPracticeTargetReceiptForUnwitnessedMutation()
            existing.masteryStage = updated.masteryStage
            existing.stabilityDays = fsrsRes.state.stabilityDays
            existing.repetitions = fsrsRes.state.reps
            existing.lapses = fsrsRes.state.lapses
            existing.lastReviewedAt = now
            existing.nextReviewAt = fsrsRes.nextReviewAt
            existing.intervalDays = max(1, fsrsRes.intervalDays)
            existing.difficulty = fsrsRes.state.difficulty
            existing.vocabState = fsrsRes.state.vocabState.rawValue
            existing.recognitionReps = fsrsRes.state.recognitionReps
            existing.productionReps = fsrsRes.state.productionReps
            existing.contextReps = fsrsRes.state.contextReps
            existing.listeningReps = fsrsRes.state.listeningReps
            existing.formReps = fsrsRes.state.formReps
            existing.collocationReps = fsrsRes.state.collocationReps
            existing.calibratedGuesses = fsrsRes.state.calibratedGuesses
            existing.overconfidentErrors = fsrsRes.state.overconfidentErrors
            existing.preview = card.preview
        } else {
            modelContext.insert(FlashcardProgress(
                entryId: card.entryId,
                lang: card.language.rawValue,
                headword: card.headword,
                preview: card.preview,
                repetitions: fsrsRes.state.reps,
                intervalDays: max(1, fsrsRes.intervalDays),
                easeFactor: 2.5,
                nextReviewAt: fsrsRes.nextReviewAt,
                masteryStage: updated.masteryStage,
                stabilityDays: fsrsRes.state.stabilityDays,
                lapses: fsrsRes.state.lapses,
                lastReviewedAt: now,
                isKnownSkipped: false,
                difficulty: fsrsRes.state.difficulty,
                vocabState: fsrsRes.state.vocabState.rawValue,
                recognitionReps: fsrsRes.state.recognitionReps,
                productionReps: fsrsRes.state.productionReps,
                contextReps: fsrsRes.state.contextReps,
                listeningReps: fsrsRes.state.listeningReps,
                formReps: fsrsRes.state.formReps,
                collocationReps: fsrsRes.state.collocationReps,
                calibratedGuesses: fsrsRes.state.calibratedGuesses,
                overconfidentErrors: fsrsRes.state.overconfidentErrors
            ))
        }

        if !isCorrect {
            settings.recordErrorEvent(
                context: modelContext,
                category: "vocab:\(card.language.rawValue)",
                source: "word_game",
                itemId: "\(card.entryId)",
                sessionId: roundSessionId,
                expectedText: card.preview,
                actualText: lastAttempt.isEmpty ? (selectedChoice ?? "") : lastAttempt
            )
        }

        if newlyLearned {
            newlyLearnedInRound += 1
        }

        let key = WordGameEngine.dateKey(for: now)
        let activeSecs = Int(min(60, max(1, (responseMs + 500) / 1000)))
        if let today = try? DailyStudyLog.forDay(key, in: modelContext) {
            today.wordsReviewed += 1
            if newlyLearned { today.wordsLearned += 1 }
            today.xpEarned += xpAwarded
            today.studySeconds += activeSecs
            if isCorrect { today.correctReviews += 1 }
        }

        try? modelContext.save()
        return xpAwarded
    }

    private func markRoundCompleted() {
        guard let rewardID = roundRewardID else { return }
        roundRewardID = nil
        let key = WordGameEngine.dateKey(for: .now)
        let bonusXp = 20
        sessionXp += bonusXp
        if let today = try? DailyStudyLog.forDay(key, in: modelContext) {
            today.roundsCompleted += 1
            today.xpEarned += bonusXp
        }
        try? modelContext.save()
        let keyEarned = "round_" + rewardID.uuidString
        if settings.grantLearningCoins(amount: 5, kind: "earn_learning_round", reason: "Completed practice round", idempotencyKey: keyEarned, context: modelContext) {
            coinsEarnedInRound += 5
        }
        settings.referralPromptCount += max(1, initialCount)
        let inst = settings.installId
        let ctx = modelContext
        let roundsCards = initialCount
        let firstTryRight = firstTryCorrectCount
        let analyticsOn = settings.analyticsOptIn
        let refCode = settings.referredByCode
        let needRefCheck = settings.referralPromptCount >= 5 && !refCode.isEmpty
        let refPrompts = settings.referralPromptCount
        Task {
            if needRefCheck {
                if await SupabaseSyncClient.shared.activateQualifiedReferral(inviteeInstallId: inst, code: refCode, promptsCompleted: refPrompts) {
                    _ = settings.grantLearningCoins(amount: 30, kind: "earn_referral", reason: "Referral welcome bonus", idempotencyKey: "ref_\(refCode)", context: ctx)
                }
            }
            _ = await settings.syncPendingCoinTransactions(context: ctx)
            if analyticsOn {
                _ = await SupabaseSyncClient.shared.logAnonymousFunnelEvent(
                    installId: inst,
                    eventName: "round_completed",
                    props: [
                        "platform": "ios",
                        "cards": "\(roundsCards)",
                        "first_try_correct": "\(firstTryRight)",
                    ]
                )
            }
        }
        if !settings.activeProfile.isChild {
            AdsManager.shared.recordFinishedRound()
        }
    }

    private func resetCardInputs() {
        typedAnswer = ""
        selectedChoice = nil
        usedHint = false
        hintsUsedOnCard = 0
        cardPhase = .answering
        lastAttempt = ""
        lastAttemptWasNearMiss = false
        wrongAttemptCountOnCard = 0
        feedbackBanner = nil
        progressiveHintText = nil
        categoryHintExercise = UUID()
        appealSent = false
        mistakeExplanation = nil
        mistakeAiLoading = false
        pendingMcGuessWindow = false
        showSentenceTranslation = false
        selectedConfidence = nil
    }

    @ViewBuilder
    private func mistakeDiagnosisSection(item: GameRoundItem, attempt: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(AppLanguage.localized("Why was this wrong?")) {
                mistakeExplanation = WordGameEngine.diagnoseMistake(
                    attempt: attempt,
                    target: item.buildTarget,
                    headword: item.card.headword,
                    preview: item.card.preview,
                    posLabel: item.card.pos?.label,
                    hintTag: item.clozePrompt?.hintTag,
                    example: item.clozePrompt?.fullSentence ?? item.card.examplePartner
                )
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.adaptiveBorderless)

            if let mistakeExplanation {
                VStack(alignment: .leading, spacing: 6) {
                    Text(mistakeExplanation)
                        .font(.caption)
                        .foregroundStyle(AppTheme.textPrimary)
                    Button(mistakeAiLoading ? "..." : AppLanguage.localized("Ask AI for deeper contrast")) {
                        mistakeAiLoading = true
                        let example = item.clozePrompt?.fullSentence ?? item.card.examplePartner
                        let targetLang = settings.studyMode.partner.rawValue
                        let baseLang = settings.appLanguage.rawValue
                        let level = settings.placementLevel?.rawValue ?? "A2"
                        Task {
                            let resp = await SupabaseSyncClient.shared.askAiAssistant(
                                action: "explain_mistake",
                                headword: item.card.headword,
                                targetLang: targetLang,
                                baseLang: baseLang,
                                pos: item.card.pos?.label,
                                translations: [item.card.preview],
                                example: example,
                                learnerLevel: level,
                                learnerGoal: "everyday",
                                userInput: attempt,
                                compareWith: item.buildTarget
                            )
                            self.mistakeExplanation = resp.text
                            self.mistakeAiLoading = false
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.adaptiveBorderless)
                    .disabled(mistakeAiLoading)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func elapsedMs() -> Int64 {
        Int64(max(0, Date.now.timeIntervalSince(cardPresentedAt) * 1000))
    }
}

#if DEBUG
@MainActor
enum WitnessedSavedWordGameDeck {
    typealias Source = DictionaryRepository.SavedWordGameSource
    typealias Row = DictionaryRepository.WitnessedSavedWordGameRow

    private struct SaveStamp: Hashable {
        let persistentID: PersistentIdentifier
        let source: Source
        let lang: String
        let headword: String
        let preview: String
        let addedAt: Date
    }

    private struct ProgressStamp: Hashable {
        let persistentID: PersistentIdentifier
        let snapshot: WordProgressSnapshot
        let receipt: String?
    }

    private struct Snapshot {
        let saves: [SaveStamp]
        let progressByID: [Int64: [ProgressStamp]]
    }

    static func resolve(
        origin: SavedWordProfileOrigin?, contextID: ObjectIdentifier,
        settings: SettingsStore, context: ModelContext, mode: DictionaryMode,
        repository: DictionaryRepository, isOriginalSavedRound: () -> Bool
    ) async -> [Row]? {
        guard repository.requiresWitnessedFavoriteSave else { return nil }
        return await resolveOriginal(
            origin: origin, contextID: contextID, settings: settings, context: context,
            mode: mode, isOriginalSavedRound: isOriginalSavedRound
        ) { sources in
            try? await repository.witnessedSavedWordGameRows(sources: sources, mode: mode)
        }
    }

    // Read-only inspection, never an authorization to grade.
    static func resolveOriginal(
        origin: SavedWordProfileOrigin?, contextID: ObjectIdentifier,
        settings: SettingsStore, context: ModelContext, mode: DictionaryMode,
        isOriginalSavedRound: () -> Bool, map: ([Source]) async -> [Row]?
    ) async -> [Row]? {
        guard let origin else { return nil }
        let modeGeneration = settings.savedPracticeStudyModeGeneration
        func current() -> Bool {
            !Task.isCancelled && isOriginalSavedRound() &&
            context === context.container.mainContext && ObjectIdentifier(context) == contextID &&
            origin.isCurrent(settings: settings, context: context) &&
            settings.studyMode == mode && settings.savedPracticeStudyModeGeneration == modeGeneration && !context.hasChanges
        }

        func snapshot(targets: Set<Int64>? = nil) -> Snapshot? {
            guard current() else { return nil }
            do {
                let saves = try context.fetch(FetchDescriptor<FavoriteItem>(
                    sortBy: [SortDescriptor(\.addedAt, order: .reverse), SortDescriptor(\.entryId)]
                )).map { item in
                    SaveStamp(
                        persistentID: item.persistentModelID,
                        source: .init(entryID: item.entryId, receipt: item.savedPracticeSourceReceipt),
                        lang: item.lang, headword: item.headword, preview: item.preview, addedAt: item.addedAt
                    )
                }
                let progress = try context.fetch(FetchDescriptor<FlashcardProgress>())
                    .filter { targets?.contains($0.entryId) ?? true }
                    .map { item in
                        ProgressStamp(persistentID: item.persistentModelID, snapshot: item.snapshot,
                                      receipt: item.savedPracticeTargetReceipt)
                    }
                return Snapshot(saves: saves, progressByID: Dictionary(grouping: progress, by: \.snapshot.entryId))
            } catch {
                return nil
            }
        }

        guard let before = snapshot(), let rows = await map(before.saves.map(\.source)) else { return nil }
        let targets = Set(rows.map { $0.card.entryId })
        guard let after = snapshot(targets: targets), before.saves == after.saves else { return nil }
        for id in targets {
            let old = before.progressByID[id] ?? []
            let live = after.progressByID[id] ?? []
            guard old.count == live.count, Set(old) == Set(live) else { return nil }
        }
        var seen = Set<Int64>()
        let admitted = rows.filter { row in
            let id = row.card.entryId
            let progress = after.progressByID[id] ?? []
            guard progress.isEmpty ||
                (progress.count == 1 && progress[0].receipt == row.canonicalTargetReceipt) else { return false }
            return seen.insert(id).inserted
        }
        return admitted.sorted { WordGameEngine.trainerOrder($0.card, $1.card) }
    }
}
#endif

#if DEBUG
@MainActor
extension WitnessedSavedWordGameDeck {
    struct ClassicScope {
        let origin: SavedWordProfileOrigin
        let contextID: ObjectIdentifier
        let settingsID: ObjectIdentifier
        let mode: DictionaryMode
        let viewGeneration: UUID
        private let modeGeneration: UUID

        @MainActor
        init(origin: SavedWordProfileOrigin, context: ModelContext, settings: SettingsStore,
             mode: DictionaryMode, viewGeneration: UUID) {
            self.origin = origin
            contextID = ObjectIdentifier(context)
            settingsID = ObjectIdentifier(settings)
            self.mode = mode
            self.viewGeneration = viewGeneration
            modeGeneration = settings.savedPracticeStudyModeGeneration
        }

        @MainActor
        fileprivate func current(
            settings: SettingsStore, context: ModelContext, isOriginalClassicView: (UUID) -> Bool
        ) -> Bool {
            !Task.isCancelled && isOriginalClassicView(viewGeneration) &&
            ObjectIdentifier(settings) == settingsID &&
            ObjectIdentifier(context) == contextID && context === context.container.mainContext &&
            origin.isCurrent(settings: settings, context: context) &&
            settings.studyMode == mode && settings.savedPracticeStudyModeGeneration == modeGeneration && !context.hasChanges
        }
    }

    fileprivate struct ClassicProgressStamp: Equatable {
        let identity: PersistentIdentifier
        let snapshot: WordProgressSnapshot
        let lang: String
        let headword: String
        let preview: String
        let intervalDays: Int
        let easeFactor: Double
        let rawVocabState: String
        let isSuspended: Bool
        let receipt: String?
        let fsrs: FsrsState

        init(_ row: FlashcardProgress) {
            identity = row.persistentModelID
            snapshot = row.snapshot
            lang = row.lang
            headword = row.headword
            preview = row.preview
            intervalDays = row.intervalDays
            easeFactor = row.easeFactor
            rawVocabState = row.vocabState
            isSuspended = row.isSuspended
            receipt = row.savedPracticeTargetReceipt
            fsrs = FsrsState(
                stabilityDays: row.stabilityDays, difficulty: row.difficulty,
                reps: row.repetitions, lapses: row.lapses,
                vocabState: VocabState(rawValue: row.vocabState) ?? .learning,
                recognitionReps: row.recognitionReps, productionReps: row.productionReps,
                contextReps: row.contextReps, listeningReps: row.listeningReps,
                formReps: row.formReps, collocationReps: row.collocationReps,
                calibratedGuesses: row.calibratedGuesses, overconfidentErrors: row.overconfidentErrors
            )
        }

        func permits(_ row: Row) -> Bool {
            snapshot.entryId == row.card.entryId && receipt == row.canonicalTargetReceipt &&
            lang == row.card.language.rawValue && headword == row.card.headword &&
            !isSuspended && rawVocabState != VocabState.suspended.rawValue && !snapshot.isKnownSkipped
        }
    }

    fileprivate struct ClassicSourceStamp: Equatable {
        let identity: PersistentIdentifier
        let source: Source
        let snapshot: SavedWordSnapshot
        let addedAt: Date

        @MainActor
        init(_ row: FavoriteItem) {
            identity = row.persistentModelID
            source = .init(entryID: row.entryId, receipt: row.savedPracticeSourceReceipt)
            snapshot = SavedWordSnapshot(row)
            addedAt = row.addedAt
        }
    }

    fileprivate struct ClassicRows {
        let source: ClassicSourceStamp
        let expectedProgress: ClassicProgressStamp?
        let liveProgress: FlashcardProgress?

        func sameContents(as other: ClassicRows) -> Bool {
            source == other.source && expectedProgress == other.expectedProgress
        }
    }

    struct ClassicOffer {
        fileprivate let scope: ClassicScope
        fileprivate let repository: DictionaryRepository?
        fileprivate let row: Row
        fileprivate let expectedSource: ClassicSourceStamp
        fileprivate let expectedProgress: ClassicProgressStamp?
    }

    private static func readClassicRows(
        _ sourceID: Int64, _ targetID: Int64, context: ModelContext
    ) throws -> ClassicRows? {
        var sourceQuery = FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == sourceID })
        sourceQuery.fetchLimit = 2
        var targetQuery = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == targetID })
        targetQuery.fetchLimit = 2
        let sources = try context.fetch(sourceQuery)
        let targets = try context.fetch(targetQuery)
        guard sources.count == 1, targets.count <= 1 else { return nil }
        return .init(source: ClassicSourceStamp(sources[0]),
                     expectedProgress: targets.first.map(ClassicProgressStamp.init),
                     liveProgress: targets.first)
    }

    private static func sameCanonicalRow(_ a: Row, _ b: Row) -> Bool {
        a.sourceEntryID == b.sourceEntryID && a.card == b.card &&
        a.canonicalTargetReceipt == b.canonicalTargetReceipt
    }

    static func inspectClassicOffer(
        sourceID: Int64, targetID: Int64, scope: ClassicScope,
        settings: SettingsStore, context: ModelContext, repository: DictionaryRepository,
        isOriginalClassicView: (UUID) -> Bool
    ) async -> ClassicOffer? {
        guard repository.requiresWitnessedFavoriteSave else { return nil }
        return await inspectClassicOfferOriginal(
            sourceID: sourceID, targetID: targetID, scope: scope, settings: settings, context: context,
            repository: repository, isOriginalClassicView: isOriginalClassicView
        ) { source in
            try? await repository.witnessedSavedWordGameRows(sources: [source], mode: scope.mode)
        }
    }

    // The injected synthetic mapper has no route into commitClassicRating without a witnessed repository.
    static func inspectClassicOfferOriginal(
        sourceID: Int64, targetID: Int64, scope: ClassicScope,
        settings: SettingsStore, context: ModelContext, repository: DictionaryRepository? = nil,
        isOriginalClassicView: (UUID) -> Bool, map: (Source) async -> [Row]?
    ) async -> ClassicOffer? {
        guard sourceID > 0, targetID > 0,
              scope.current(settings: settings, context: context, isOriginalClassicView: isOriginalClassicView),
              let before = try? readClassicRows(sourceID, targetID, context: context),
              before.source.source.receipt != nil,
              let mapped = await map(before.source.source), mapped.count == 1, let row = mapped.first,
              row.sourceEntryID == sourceID, row.card.entryId == targetID,
              scope.current(settings: settings, context: context, isOriginalClassicView: isOriginalClassicView),
              let after = try? readClassicRows(sourceID, targetID, context: context),
              after.sameContents(as: before),
              after.expectedProgress.map({ $0.permits(row) }) ?? true else { return nil }

        return .init(scope: scope, repository: repository, row: row,
                     expectedSource: after.source, expectedProgress: after.expectedProgress)
    }

    static func commitClassicRating(
        _ offer: ClassicOffer, rating: ReviewRating, now: Date = .now,
        settings: SettingsStore, context: ModelContext, isOriginalClassicView: (UUID) -> Bool
    ) async -> Bool {
        guard let repository = offer.repository, repository.requiresWitnessedFavoriteSave else { return false }
        return await commitClassicRatingOriginal(
            offer, rating: rating, now: now, settings: settings, context: context,
            isOriginalClassicView: isOriginalClassicView
        ) { source in
            try? await repository.witnessedSavedWordGameRows(sources: [source], mode: offer.scope.mode)
        }
    }

    static func commitClassicRatingOriginal(
        _ offer: ClassicOffer, rating: ReviewRating, now: Date,
        settings: SettingsStore, context: ModelContext, isOriginalClassicView: (UUID) -> Bool,
        map: (Source) async -> [Row]?
    ) async -> Bool {
        let scope = offer.scope
        let card = offer.row.card
        let timestamp = now.timeIntervalSince1970
        guard timestamp.isFinite, timestamp > 0,
              scope.current(settings: settings, context: context, isOriginalClassicView: isOriginalClassicView),
              let mapped = await map(offer.expectedSource.source), mapped.count == 1,
              let actual = mapped.first, sameCanonicalRow(offer.row, actual),
              scope.current(settings: settings, context: context, isOriginalClassicView: isOriginalClassicView),
              let live = try? readClassicRows(offer.row.sourceEntryID, card.entryId, context: context),
              live.source == offer.expectedSource, live.expectedProgress == offer.expectedProgress,
              live.expectedProgress.map({ $0.permits(offer.row) }) ?? true else { return false }

        let last = live.expectedProgress?.snapshot.lastReviewedAt
        if let last, !(now > last) { return false }
        let fsrsRating: FsrsRating = switch rating {
        case .again: .again
        case .good: .good
        case .easy: .easy
        }
        let review = FsrsScheduler.review(
            current: live.expectedProgress?.fsrs ?? FsrsState(), rating: fsrsRating,
            elapsedDays: last.map { max(0, now.timeIntervalSince($0) / FsrsScheduler.daySeconds) } ?? 0,
            now: now, context: ReviewContext(skill: .recognition,
                isCollocation: card.headword.trimmingCharacters(in: .whitespacesAndNewlines).contains(" "))
        )
        let days = max(1, review.intervalDays)
        let mastery = WordGameEngine.evaluateClassicFlashcard(
            existing: live.expectedProgress?.snapshot, entryId: card.entryId, rating: rating,
            intervalDays: days, nextDue: review.nextReviewAt, now: now
        ).updated.masteryStage
        guard scope.current(settings: settings, context: context, isOriginalClassicView: isOriginalClassicView)
        else { return false }

        // No await from the last comparison through the save. This is in-process
        // single-writer staging, not cross-context SwiftData compare-and-insert.
        let row = live.liveProgress ?? FlashcardProgress(
            entryId: card.entryId, lang: card.language.rawValue, headword: card.headword, preview: card.preview
        )
        row.repetitions = review.state.reps
        row.intervalDays = days
        row.nextReviewAt = review.nextReviewAt
        row.masteryStage = mastery
        row.stabilityDays = review.state.stabilityDays
        row.lapses = review.state.lapses
        row.lastReviewedAt = now
        row.difficulty = review.state.difficulty
        row.vocabState = review.state.vocabState.rawValue
        row.recognitionReps = review.state.recognitionReps
        row.productionReps = review.state.productionReps
        row.contextReps = review.state.contextReps
        row.listeningReps = review.state.listeningReps
        row.formReps = review.state.formReps
        row.collocationReps = review.state.collocationReps
        row.calibratedGuesses = review.state.calibratedGuesses
        row.overconfidentErrors = review.state.overconfidentErrors

        if live.liveProgress == nil {
            row.savedPracticeTargetReceipt = actual.canonicalTargetReceipt
            context.insert(row)
        }
        do {
            try context.save()
            return true
        } catch {
            context.rollback()
            return false
        }
    }
}
#endif
