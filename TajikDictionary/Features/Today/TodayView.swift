import SwiftData
import SwiftUI

struct TodayView: View {
    private struct TodayWordOfTheDay {
        let entry: Entry
        let preview: String
        let imageKey: String?
    }

    let onContinuePractice: (Int, Bool) -> Void
    var onStartComeback: ([Int64]) -> Void = { _ in }
    let onOpenSearch: () -> Void
    let onOpenListening: () -> Void
    let onOpenReader: () -> Void
    var onOpenYou: () -> Void = {}
    var onOpenGrammarFsrsReview: () -> Void = {}
    var onOpenGrammarUnit: (String) -> Void = { _ in }
    var onOpenGradedReader: () -> Void = {}
    var onOpenWritingStudio: () -> Void = {}
    var onOpenPronunciationLab: () -> Void = {}
    var onOpenFluencySprint: () -> Void = {}
    var onOpenGrammarTopic: (String) -> Void = { _ in }
    var embeddedInDictionary: Bool = false
    /// Optional LU-01–05 controller; stays `nil` in production while editorial HOLD is active.
    var lookupToUseController: LookupToUseSessionController? = nil

    @Environment(\.dictionaryRepository) private var repository
    @Environment(SettingsStore.self) private var settings
    @Query private var flashcards: [FlashcardProgress]
    @Query(sort: \HistoryItem.viewedAt, order: .reverse) private var history: [HistoryItem]
    @Query private var dailyLogs: [DailyStudyLog]
    @Query private var grammarProgress: [GrammarTopicProgressRecord]
    @Query(sort: \ErrorEventRecord.createdAt, order: .reverse) private var errorEvents: [ErrorEventRecord]

    @State private var selectedCards = 5
    @State private var wordOfTheDay: TodayWordOfTheDay?
    @State private var revealedWotdL1 = false

    private var recurringPatterns: [ZeroWillpowerEngine.RecurringErrorRemediation] {
        let snapshots = errorEvents.map {
            ZeroWillpowerEngine.ErrorEventSnapshot(
                category: $0.category,
                source: $0.source,
                itemId: $0.itemId,
                createdAt: $0.createdAt
            )
        }
        return ZeroWillpowerEngine.detectRecurringErrorPatterns(events: snapshots)
    }


    private var habit: WeeklyHabitProgress {
        ZeroWillpowerEngine.computeWeeklyHabit(logs: dailyLogs.map(\.snapshot), goalDays: settings.weeklyGoalDays)
    }

    private var comebackPlan: ComebackPlan? {
        ZeroWillpowerEngine.buildComebackPlan(cards: flashcards.map(\.snapshot), logs: dailyLogs.map(\.snapshot))
    }

    private var cappedDue: [WordProgressSnapshot] {
        ZeroWillpowerEngine.capVisibleDueQueue(
            cards: flashcards.map(\.snapshot),
            logs: dailyLogs.map(\.snapshot),
            dailyGoal: settings.dailyGoal
        )
    }

    private var dueGrammarTopics: [GrammarTopicProgressRecord] {
        let now = Date.now
        return grammarProgress
            .filter { ($0.passed || $0.nextReviewAt != nil) && ($0.nextReviewAt ?? .distantFuture) <= now }
            .sorted { ($0.nextReviewAt ?? .distantPast) < ($1.nextReviewAt ?? .distantPast) }
    }

    private var weakGrammarUnits: [String] {
        Array(Set(settings.diagnosticWeakGrammarUnitIds)).sorted()
    }

    private var autoCaptureIds: [Int64] {
        let counts = Dictionary(uniqueKeysWithValues: history.map { ($0.entryId, $0.lookupCount) })
        let existingIds = Set(flashcards.map(\.entryId))
        return ZeroWillpowerEngine.autoCaptureCandidateIds(
            lookupCountsByEntryId: counts,
            existingFlashcardIds: existingIds,
            autoLearnAll: settings.autoLearnAllLookups
        )
    }

    private var honestCounts: HonestLearnerCounts {
        ZeroWillpowerEngine.honestLearnerCounts(
            rows: flashcards.map {
                HonestLearnerWordRow(
                    entryId: $0.entryId,
                    lang: $0.lang,
                    headword: $0.headword,
                    isSuspended: $0.isSuspended || $0.vocabState == VocabState.suspended.rawValue,
                    isKnownSkipped: $0.isKnownSkipped,
                    masteryStage: $0.masteryStage,
                    repetitions: $0.repetitions,
                    lastReviewedAt: $0.lastReviewedAt
                )
            }
        )
    }

    private var todayReviewedCount: Int {
        ZeroWillpowerEngine.todayReviewedCount(logs: dailyLogs.map(\.snapshot))
    }

    private var shouldShowPost50RestCue: Bool {
        ZeroWillpowerEngine.shouldShowPost50RestCue(todayReviewed: todayReviewedCount)
    }

    private var weeklyDenominatorDays: Int {
        ZeroWillpowerEngine.honestWeeklyDenominator(goalDays: habit.goalDays)
    }

    private var approxMinutes: Int {
        selectedCards == 10 ? 3 : 1
    }

    var body: some View {
        @Bindable var settings = settings
        if embeddedInDictionary {
            dashboardStack
                .task(id: "\(habit.completedDaysThisWeek)-\(habit.goalDays)") {
                    settings.syncWidgetWeeklyProgress(completedDays: habit.completedDaysThisWeek, goalDays: habit.goalDays)
                }
        } else {
            NavigationStack {
                ScrollView {
                    dashboardStack
                        .padding(16)
                }
                .background(AppTheme.background)
                .navigationTitle(AppLanguage.localized("Today"))
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: Int64.self) { EntryDetailView(entryId: $0) }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        ModeSwitcher(mode: $settings.mode)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        HeaderProfileActions(onOpenYou: onOpenYou)
                    }
                }
                .task(id: "\(habit.completedDaysThisWeek)-\(habit.goalDays)") {
                    settings.syncWidgetWeeklyProgress(completedDays: habit.completedDaysThisWeek, goalDays: habit.goalDays)
                }
                .task(id: settings.mode) {
                    revealedWotdL1 = false
                    if let entry = try? await repository?.illustratedWordOfTheDay() {
                        let preview = (try? await repository?.preview(id: entry.id, mode: settings.mode)) ?? ""
                        let imageKey = WordImageCatalog.shared.imageKey(for: entry.language, headword: entry.headword)
                        wordOfTheDay = TodayWordOfTheDay(entry: entry, preview: preview, imageKey: imageKey)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var dashboardStack: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !embeddedInDictionary {
                Button(action: onOpenSearch) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(AppTheme.accent)
                        Text(AppLanguage.localized("Search any word…"))
                            .foregroundStyle(AppTheme.textSecondary)
                        Spacer()
                        Text(verbatim: settings.mode.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                    }
                    .padding(14)
                    .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.border.opacity(0.7), lineWidth: 1))
                }
                .buttonStyle(.adaptivePlain)
            }

                    if let lookupToUseController {
                        LookupToUseCard(controller: lookupToUseController)
                    }

                    if shouldShowPost50RestCue {
                        AppCard(backgroundColor: AppTheme.accentSoft.opacity(0.6), borderColor: AppTheme.accent.opacity(0.3)) {
                            HStack(spacing: 10) {
                                Image(systemName: "moon.zzz.fill")
                                    .foregroundStyle(AppTheme.accent)
                                Text(AppLanguage.localized("50 items today. Sleep helps memory. Rest or keep practising."))
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textPrimary)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    // 4-Strand Fluency Recipe Card
                    AppCard(cornerRadius: 20) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Label("Today's 4-Strand Fluency Recipe", systemImage: "bolt.horizontal.fill")
                                    .font(.headline)
                                    .foregroundStyle(AppTheme.accent)
                                Spacer()
                                Menu {
                                    ForEach(ImmersionMode.allCases) { mode in
                                        Button(mode.title) {
                                            settings.immersionMode = mode
                                        }
                                    }
                                } label: {
                                    Text(settings.immersionMode.title)
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(AppTheme.accentSoft, in: Capsule())
                                }
                            }

                            VStack(spacing: 8) {
                                Button(action: onOpenGradedReader) {
                                    HStack {
                                        Image(systemName: "book.fill")
                                            .foregroundStyle(.blue)
                                        Text("1. Input: Graded Reader (i+1)")
                                            .font(.caption.bold())
                                            .foregroundStyle(AppTheme.textPrimary)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.adaptivePlain)

                                Divider()

                                Button(action: onOpenWritingStudio) {
                                    HStack {
                                        Image(systemName: "square.and.pencil")
                                            .foregroundStyle(.purple)
                                        Text(settings.plusActive ? "2. Writing Studio" : "2. Writing Studio · Plus")
                                            .font(.caption.bold())
                                            .foregroundStyle(AppTheme.textPrimary)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.adaptivePlain)

                                Divider()

                                Button {
                                    onContinuePractice(selectedCards, false)
                                } label: {
                                    HStack {
                                        Image(systemName: "brain.head.profile")
                                            .foregroundStyle(.orange)
                                        Text("3. Language: FSRS (\(cappedDue.count) Due)")
                                            .font(.caption.bold())
                                            .foregroundStyle(AppTheme.textPrimary)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.adaptivePlain)

                                Divider()

                                Button(action: onOpenFluencySprint) {
                                    Label(AppLanguage.localized("Quick Fluency Recall"), systemImage: "hare.fill")
                                        .font(.headline)
                                        .multilineTextAlignment(.center)
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                                .controlSize(.large)

                                Divider()

                                Button(action: onOpenPronunciationLab) {
                                    HStack {
                                        Image(systemName: "waveform")
                                            .foregroundStyle(AppTheme.accent)
                                        Text("Pronunciation & 4s Shadowing Lab")
                                            .font(.caption.bold())
                                            .foregroundStyle(AppTheme.textPrimary)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.adaptivePlain)
                            }
                        }
                        .padding(16)
                    }

                    if !recurringPatterns.isEmpty {
                        AppCard(backgroundColor: Color.orange.opacity(0.08), borderColor: Color.orange.opacity(0.28)) {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("Fix Your Recurring Mistakes", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                                    .font(.headline)
                                    .foregroundStyle(.orange)

                                ForEach(recurringPatterns.prefix(3)) { item in
                                    Button {
                                        if let topicId = item.grammarTopicId {
                                            onOpenGrammarTopic(topicId)
                                        } else if item.category.hasPrefix("pronunciation:") {
                                            onOpenPronunciationLab()
                                        } else {
                                            onContinuePractice(selectedCards, false)
                                        }
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.title)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(AppTheme.textPrimary)
                                                Text("\(item.count) slips in the last 14 days — tap to drill")
                                                    .font(.caption)
                                                    .foregroundStyle(AppTheme.textSecondary)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.caption2)
                                                .foregroundStyle(AppTheme.textSecondary)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.adaptivePlain)
                                }
                            }
                            .padding(16)
                        }
                    }

                    if !embeddedInDictionary, let wotd = wordOfTheDay {
                        NavigationLink {
                            EntryDetailView(entryId: wotd.entry.id)
                        } label: {
                            AppCard {
                                HStack(spacing: 14) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(AppLanguage.localized("Word of the day").uppercased())
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(AppTheme.accent)
                                        Text(wotd.entry.headword)
                                            .font(.title3.weight(.bold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.65)
                                        if wotd.entry.language == .tajik {
                                            let latin = TajikTransliterator.toLatin(wotd.entry.headword)
                                            if !latin.isEmpty {
                                                Text("/\(latin)/")
                                                    .font(.caption.italic())
                                                    .foregroundStyle(AppTheme.accent)
                                                    .lineLimit(1)
                                                    .minimumScaleFactor(0.65)
                                            }
                                        }
                                        if !wotd.preview.isEmpty {
                                            let blurWotd = settings.immersionMode == .immersion && !revealedWotdL1
                                            HStack(spacing: 6) {
                                                Text(wotd.preview)
                                                    .font(.subheadline)
                                                    .foregroundStyle(AppTheme.textSecondary)
                                                    .lineLimit(2)
                                                    .blur(radius: blurWotd ? 5 : 0)
                                                if blurWotd {
                                                    Button("Reveal") {
                                                        revealedWotdL1 = true
                                                    }
                                                    .font(.caption2.bold())
                                                    .buttonStyle(.adaptiveBordered)
                                                }
                                            }
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    if let imageKey = wotd.imageKey {
                                        WordIllustrationView(imageKey: imageKey, size: 84, cornerRadius: 14)
                                    }
                                }
                                .padding(14)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    if let comeback = comebackPlan {
                        AppCard(backgroundColor: AppTheme.success.opacity(0.12), borderColor: AppTheme.success.opacity(0.3)) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(AppLanguage.localized("Welcome back! Nothing was lost."))
                                    .font(.headline)
                                    .foregroundStyle(AppTheme.textPrimary)
                                Text(AppLanguage.localized("Start with 5 easy reviews to pick up where you left off."))
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textSecondary)
                                Button(AppLanguage.localized("Continue")) {
                                    if !comeback.cardIds.isEmpty {
                                        onStartComeback(comeback.cardIds)
                                    } else {
                                        onContinuePractice(5, false)
                                    }
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                            }
                            .padding(16)
                        }
                    }

                    if !settings.sprinterExamTag.isEmpty && settings.sprinterTargetEpochDay > 0 {
                        let daysLeft = max(1, settings.sprinterTargetEpochDay - SettingsStore.todayEpochDay())
                        let pace = SettingsStore.sprinterDailyPace(daysLeft: daysLeft)
                        AppCard(backgroundColor: AppTheme.accentSoft, borderColor: AppTheme.accent.opacity(0.3)) {
                            Text(verbatim: "Sprinter (\(settings.sprinterExamTag.uppercased())): ~\(pace) cards/day · \(daysLeft) days left")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.onAccentSoft)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    AppCard(borderColor: AppTheme.accent.opacity(0.35)) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(anchorTitle(settings.routineAnchor))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.accent)

                            if !settings.ifThenPlan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(verbatim: "Plan: \(settings.ifThenPlan)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(AppTheme.onAccentSoft)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(AppTheme.accentSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }

                            Picker("Session", selection: $selectedCards) {
                                Text(AppLanguage.localized("30 sec (1 card)")).tag(1)
                                Text(AppLanguage.localized("1 min (5 cards)")).tag(5)
                                Text(AppLanguage.localized("3 min (10 cards)")).tag(10)
                            }
                            .pickerStyle(.segmented)

                            Button {
                                onContinuePractice(selectedCards, flashcards.isEmpty)
                            } label: {
                                Label("\(AppLanguage.localized("Continue")) · ~\(approxMinutes) min · \(selectedCards) cards", systemImage: "play.fill")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.adaptiveBorderedProminent)
                        }
                        .padding(16)
                    }

                    AppCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(AppLanguage.localized("Weekly Goal"))
                                    .font(.headline)
                                Spacer()
                                Text("Weekly streak: \(habit.weeklyStreakWeeks) wk")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.accent)
                            }
                            Text(String(format: AppLanguage.localized("%d of %d learning days this week"), habit.completedDaysThisWeek, weeklyDenominatorDays))
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                            ProgressView(
                                value: Double(min(habit.completedDaysThisWeek, weeklyDenominatorDays)),
                                total: Double(weeklyDenominatorDays)
                            )
                            .tint(AppTheme.accent)
                            if habit.isPausedThisWeek {
                                Text(AppLanguage.localized("Paused safely — pick up anytime"))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.success)
                            }
                        }
                        .padding(16)
                    }

                    if !dueGrammarTopics.isEmpty || !weakGrammarUnits.isEmpty {
                        AppCard(backgroundColor: AppTheme.accentSoft.opacity(0.38)) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    if !dueGrammarTopics.isEmpty {
                                        Text(
                                            dueGrammarTopics.count == 1
                                                ? String(format: AppLanguage.localized("%d grammar topic due"), 1)
                                                : String(format: AppLanguage.localized("%d grammar topics due"), dueGrammarTopics.count)
                                        )
                                        .font(.subheadline.weight(.bold))
                                        Text(AppLanguage.localized("Spaced FSRS review keeps rules active."))
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    } else {
                                        Text(String(format: AppLanguage.localized("Diagnostic grammar focus: %@"), weakGrammarUnits.prefix(3).joined(separator: " · ")))
                                            .font(.subheadline.weight(.bold))
                                        Text(AppLanguage.localized("Jump straight into recommended units from your placement check."))
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }
                                }
                                Spacer()
                                if !dueGrammarTopics.isEmpty {
                                    Button(AppLanguage.localized("Review")) {
                                        onOpenGrammarFsrsReview()
                                    }
                                    .buttonStyle(.adaptiveBorderedProminent)
                                } else if let firstWeak = weakGrammarUnits.first {
                                    Button(AppLanguage.localized("Practice")) {
                                        onOpenGrammarUnit(firstWeak)
                                    }
                                    .buttonStyle(.adaptiveBordered)
                                }
                            }
                            .padding(14)
                        }
                    }

                    if !autoCaptureIds.isEmpty || !cappedDue.isEmpty {
                        Button {
                            let ids = autoCaptureIds.isEmpty ? cappedDue.map(\.entryId) : autoCaptureIds
                            onStartComeback(Array(ids.prefix(selectedCards)))
                        } label: {
                            AppCard(backgroundColor: AppTheme.cardSubtle) {
                                HStack(spacing: 12) {
                                    Image(systemName: "sparkles")
                                        .foregroundStyle(AppTheme.secondary)
                                    Text(
                                        !autoCaptureIds.isEmpty
                                            ? "Suggested because you looked up \(autoCaptureIds.count) words recently"
                                            : "Suggested because \(cappedDue.count) words are ready for a quick refresh"
                                    )
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textPrimary)
                                    Spacer()
                                }
                                .padding(14)
                            }
                        }
                        .buttonStyle(.adaptivePlain)
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                        Button(action: onOpenListening) {
                            Label(AppLanguage.localized("Hands-free Listening"), systemImage: "headphones")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)

                        Button(action: onOpenReader) {
                            Label(AppLanguage.localized("Contextual Reader"), systemImage: "book")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)
                    }

                    AppCard {
                        let counts = honestCounts
                        VStack(alignment: .leading, spacing: 8) {
                            Text(AppLanguage.localized("Recorded word counts"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.accent)
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(counts.known)")
                                        .font(.headline.monospacedDigit())
                                        .foregroundStyle(AppTheme.textPrimary)
                                    Text(AppLanguage.localized("Known"))
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(counts.mastered)")
                                        .font(.headline.monospacedDigit())
                                        .foregroundStyle(AppTheme.textPrimary)
                                    Text(AppLanguage.localized("Mastered"))
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(counts.appLearned)")
                                        .font(.headline.monospacedDigit())
                                        .foregroundStyle(AppTheme.textPrimary)
                                    Text(AppLanguage.localized("App-learned"))
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(16)
                    }
            }
    }

    private func anchorTitle(_ anchor: RoutineAnchor) -> String {
        switch anchor {
        case .morningTea: return AppLanguage.localized("After morning tea")
        case .commute: return AppLanguage.localized("On the commute")
        case .lunch: return AppLanguage.localized("Lunch break")
        case .evening: return AppLanguage.localized("Before sleep")
        }
    }
}
