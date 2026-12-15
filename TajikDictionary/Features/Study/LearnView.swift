import SwiftData
import SwiftUI

private enum LearnSegment: String, CaseIterable, Identifiable {
    case vocab, grammar
    var id: String { rawValue }
    var title: String {
        switch self {
        case .vocab: return AppLanguage.localized("Vocabulary")
        case .grammar: return AppLanguage.localized("Grammar")
        }
    }
}

struct LearnView: View {
    var onOpenYou: () -> Void = {}
    @Environment(\.dictionaryRepository) private var repository
    @Environment(SettingsStore.self) private var settings

    @Query private var progress: [FlashcardProgress]
    @Query private var dailyLogs: [DailyStudyLog]
    @Query(sort: \FavoriteItem.addedAt, order: .reverse) private var favorites: [FavoriteItem]
    @Query private var grammarProgress: [GrammarTopicProgressRecord]

    @State private var topics: [TopicCount] = []
    @State private var lexiconStats: LexiconStats = .fallback
    @State private var selectedSource: GameDeckSource = .smartMix
    @State private var activeGameSource: GameDeckSource?
    @State private var preferredRoundSize: Int? = nil
    @State private var showPlacementTest = false
    @State private var showTrainingPlacementPrompt = false
    @State private var skippedPlacementOffer = false
    @State private var showProfileSwitcher = false
    @State private var showAddProfileSheet = false
    @State private var whoIsLearningChecked = false
    @State private var showListening = false
    @State private var showReader = false
    @State private var showGradedReader = false
    @State private var showWritingStudio = false
    @State private var showPronunciationLab = false
    @State private var showFluencySprint = false
    @State private var sprinterTag: String = ""
    @State private var sprinterDay: Int = 0
    @State private var showParentGate = false
    @State private var pendingAdultAction: (() -> Void)?
    @State private var learnSegment: LearnSegment = .vocab

    private func runGuarded(_ action: @escaping () -> Void) {
        if settings.activeProfile.isChild {
            pendingAdultAction = action
            showParentGate = true
        } else {
            action()
        }
    }

    private var weakWordsCount: Int {
        progress.filter {
            !$0.isKnownSkipped && ($0.lapses > 0 || ($0.lastReviewedAt != nil && $0.masteryStage <= 1) || $0.stabilityDays < 2.0)
        }.count
    }

    private var summary: GamificationSummary {
        WordGameEngine.computeSummary(
            progress: progress.map(\.snapshot),
            logs: dailyLogs.map(\.snapshot),
            dailyGoal: settings.dailyGoal,
            lexiconStats: lexiconStats,
            placementLevel: settings.placementLevel,
            placementBaselineWords: settings.placementBaselineWords
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $learnSegment) {
                    ForEach(LearnSegment.allCases) { seg in
                        Text(seg.title).tag(seg)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(AppTheme.card)

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if learnSegment == .grammar {
                            let passedCount = grammarProgress.filter(\.passed).count
                            let dueCount = grammarProgress.filter { $0.passed && ($0.nextReviewAt ?? .distantFuture) <= .now }.count
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("English Grammar: A0 (Pre-A1) to C2")
                                        .font(.headline)
                                    Text("58 step-by-step units · 233 topics · interactive exercises, Tajik/Russian/Uzbek L1 notes, and unit mastery tests.")
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Text("\(passedCount) / 233 topics mastered · \(dueCount) due for FSRS review")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.accent)
                                    HStack(spacing: 10) {
                                        NavigationLink {
                                            GrammarRoadmapView(onOpenPlacement: { showPlacementTest = true })
                                        } label: {
                                            Text("Open Curriculum")
                                        }
                                        .buttonStyle(.borderedProminent)
                                        Button(AppLanguage.localized("Check my level")) {
                                            showPlacementTest = true
                                        }
                                        .buttonStyle(.bordered)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                            }
                        } else {
                            AppCard {
                                streakAndLevelCard
                                    .padding(16)
                            }

                            wordTrainerCard

                    examPacksCard

                    AppCard {
                        VStack(spacing: 0) {
                            Button {
                                showListening = true
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "headphones")
                                        .foregroundStyle(AppTheme.accent)
                                        .frame(width: 28, height: 28)
                                        .background(AppTheme.accentSoft, in: Circle())
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(AppLanguage.localized("Hands-free Listening"))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                        Text(AppLanguage.localized("Spaced audio review while walking or commuting"))
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(AppTheme.textSecondary)
                                }
                                .padding(14)
                            }
                            .buttonStyle(.plain)

                            Divider().padding(.horizontal, 14)

                            Button {
                                showGradedReader = true
                            } label: {
                                labRow(
                                    icon: "books.vertical",
                                    color: .blue,
                                    title: "Graded Readers (i+1)",
                                    subtitle: "Stories matched to your known words"
                                )
                            }
                            .buttonStyle(.plain)

                            Divider().padding(.horizontal, 14)

                            Button {
                                showWritingStudio = true
                            } label: {
                                labRow(
                                    icon: "square.and.pencil",
                                    color: .purple,
                                    title: "Writing Studio",
                                    subtitle: "Use FSRS words & get offline grammar feedback"
                                )
                            }
                            .buttonStyle(.plain)

                            Divider().padding(.horizontal, 14)

                            Button {
                                showPronunciationLab = true
                            } label: {
                                labRow(
                                    icon: "waveform",
                                    color: .teal,
                                    title: "Pronunciation Lab",
                                    subtitle: "Minimal pairs, ear trainer & 4s shadowing"
                                )
                            }
                            .buttonStyle(.plain)

                            Divider().padding(.horizontal, 14)

                            Button {
                                showFluencySprint = true
                            } label: {
                                labRow(
                                    icon: "hare.fill",
                                    color: .green,
                                    title: "45s Fluency Sprint",
                                    subtitle: "Timed speed recall on learned vocabulary"
                                )
                            }
                            .buttonStyle(.plain)

                            Divider().padding(.horizontal, 14)

                            Button {
                                showReader = true
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "book")
                                        .foregroundStyle(AppTheme.secondary)
                                        .frame(width: 28, height: 28)
                                        .background(AppTheme.secondary.opacity(0.14), in: Circle())
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(AppLanguage.localized("Contextual Reader"))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                        Text(AppLanguage.localized("Paste any text, tap words to save & learn"))
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(AppTheme.textSecondary)
                                }
                                .padding(14)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    FamilyLearnersCard(
                        profiles: settings.profiles,
                        activeProfile: settings.activeProfile,
                        activeSummary: summary,
                        statsByProfile: settings.profileStats,
                        onSelectProfile: { targetId in
                            runGuarded { settings.switchProfile(to: targetId) }
                        },
                        onOpenSwitcher: {
                            runGuarded { showProfileSwitcher = true }
                        },
                        onAddProfile: {
                            runGuarded {
                                if settings.profiles.count < LearnerProfile.maxProfiles {
                                    showAddProfileSheet = true
                                } else {
                                    showProfileSwitcher = true
                                }
                            }
                        }
                    )

                            if !settings.hasCompletedPlacement {
                                placementPromptCard
                            }

                            progressLinkCard
                        }
                    }
                    .padding(16)
                }
                .background(AppTheme.background)
            }
            .navigationTitle(AppLanguage.localized( "Learn"))
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    ProfileHeaderChip(
                        activeProfile: settings.activeProfile,
                        profileCount: settings.profiles.count
                    ) {
                        runGuarded { showProfileSwitcher = true }
                    }
                    HeaderProfileActions(onOpenYou: onOpenYou)
                }
            }
            .task(id: settings.studyMode) {
                sprinterTag = settings.sprinterExamTag
                sprinterDay = settings.sprinterTargetEpochDay
                topics = (try? await repository.topics(mode: settings.studyMode)) ?? []
                lexiconStats = (try? await repository.lexiconStats()) ?? .fallback
                syncActiveProfileStats()
                if !whoIsLearningChecked && settings.profiles.count >= 2 {
                    whoIsLearningChecked = true
                    let elapsed = Date().timeIntervalSince1970 - settings.lastProfileSwitchEpoch
                    if settings.askWhoIsLearning && elapsed > LearnerProfile.whoIsLearningCooldownSeconds {
                        showProfileSwitcher = true
                    }
                }
            }
            .onChange(of: summary.totalXp) { _, _ in syncActiveProfileStats() }
            .onChange(of: summary.todayReviewed) { _, _ in syncActiveProfileStats() }
            .sheet(isPresented: $showProfileSwitcher) {
                ProfileSwitcherSheet()
            }
            .sheet(isPresented: $showAddProfileSheet) {
                ProfileEditorSheet(initialProfile: nil)
            }
            .sheet(isPresented: $showParentGate) {
                ParentGateSheet {
                    pendingAdultAction?()
                    pendingAdultAction = nil
                }
            }
            .fullScreenCover(item: $activeGameSource) { source in
                WordGameView(
                    source: source,
                    roundSize: activeRoundSize,
                    isStarterRound: completedRounds == 0
                )
            }
            .fullScreenCover(isPresented: $showPlacementTest) {
                PlacementTestView()
            }
            .fullScreenCover(isPresented: $showListening) {
                ListeningSessionView()
            }
            .fullScreenCover(isPresented: $showReader) {
                ReaderView()
            }
            .fullScreenCover(isPresented: $showGradedReader) {
                GradedReaderView()
            }
            .fullScreenCover(isPresented: $showWritingStudio) {
                WritingStudioView()
            }
            .fullScreenCover(isPresented: $showPronunciationLab) {
                PronunciationLabView()
            }
            .fullScreenCover(isPresented: $showFluencySprint) {
                FluencySprintView()
            }
            .alert(AppLanguage.localized("Do you already know some Tajik?"), isPresented: $showTrainingPlacementPrompt) {
                Button(AppLanguage.localized("Check my level")) {
                    showPlacementTest = true
                }
                Button(AppLanguage.localized("Start from the beginning")) {
                    skippedPlacementOffer = true
                    activeGameSource = selectedSource
                }
                Button(AppLanguage.localized("Cancel"), role: .cancel) {}
            } message: {
                Text(AppLanguage.localized("A 1-minute test lets the game skip words you already know."))
            }
            .navigationDestination(for: Int64.self) { entryId in
                EntryDetailView(entryId: entryId)
            }
        }
    }

    private func labRow(icon: String, color: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
                .background(color.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(AppTheme.textSecondary)
        }
        .padding(14)
    }

    private func syncActiveProfileStats() {
        let s = summary
        let latestKey = dailyLogs.filter { $0.wordsReviewed > 0 }.map(\.dateKey).max()
        settings.updateProfileStats(
            ProfileStatsSnapshot(
                profileId: settings.activeProfile.id,
                currentStreakDays: s.currentStreakDays,
                longestStreakDays: s.longestStreakDays,
                totalXp: s.totalXp,
                masteredCount: s.masteredCount,
                knownWordsCount: s.estimatedKnownWords,
                todayReviewed: s.todayReviewed,
                dailyGoal: s.dailyGoal,
                cefrCode: s.cefrLevel.rawValue,
                lastActiveDateKey: latestKey
            )
        )
    }

    private var completedRounds: Int {
        dailyLogs.reduce(0) { $0 + $1.roundsCompleted }
    }

    private var activeRoundSize: Int {
        WordGameEngine.recommendedRoundSize(
            completedRounds: completedRounds,
            profileKind: settings.activeProfile.kind,
            preferredSize: (!settings.activeProfile.isChild && completedRounds >= 3) ? preferredRoundSize : nil
        )
    }

    private var trainerStartTitle: String {
        if WordGameEngine.isStarterWarmUp(completedRounds: completedRounds) {
            switch completedRounds {
            case ...0: return AppLanguage.localized( "Start \(activeRoundSize)-Card Quick Warm-Up")
            case 1: return AppLanguage.localized( "Start \(activeRoundSize)-Card Warm-Up")
            default: return AppLanguage.localized( "Start \(activeRoundSize)-Card Practice")
            }
        }
        return AppLanguage.localized( "Start \(activeRoundSize)-Word Round")
    }

    private var trainerStartCaption: String? {
        guard WordGameEngine.isStarterWarmUp(completedRounds: completedRounds) else { return nil }
        switch completedRounds {
        case ...0: return AppLanguage.localized( "Takes ~1 min · Fill in the missing word")
        case 1: return AppLanguage.localized( "Quick 2-min practice to build the habit")
        default: return AppLanguage.localized( "Almost at full sessions · Keep going!")
        }
    }

    private var selectedTopicName: String? {
        if case .topic(let name) = selectedSource { return name }
        return nil
    }

    private var wordTrainerCard: some View {
        AppCard(cornerRadius: 20, borderColor: AppTheme.accent.opacity(0.25)) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AppLanguage.localized( "Word Trainer"))
                            .font(.title3.bold())
                            .foregroundStyle(AppTheme.textPrimary)
                        Text(
                            summary.dueNowCount > 0
                                ? "\(summary.dueNowCount) \(AppLanguage.localized( "words due for periodic review"))"
                                : AppLanguage.localized( "Complete sentences · Type the missing word")
                        )
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)
                    }
                    Spacer()
                    if summary.dueNowCount > 0 {
                        Text("\(summary.dueNowCount)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.orange, in: Capsule())
                    }
                }

                StudyLanguagePicker()

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        deckChip(title: AppLanguage.localized( "Smart Mix"), source: .smartMix)
                        if summary.dueNowCount > 0 {
                            deckChip(title: "\(AppLanguage.localized( "Due Reviews")) (\(summary.dueNowCount))", source: .dueReviews)
                        }
                        if weakWordsCount > 0 {
                            deckChip(title: "\(AppLanguage.localized( "Weak Words")) (\(weakWordsCount))", source: .weakWords)
                        }
                        if !favorites.isEmpty {
                            deckChip(title: AppLanguage.localized( "Saved"), source: .saved)
                        }
                        ForEach(topics) { item in
                            deckChip(title: TopicLocalization.displayName(for: item.topic), source: .topic(item.topic))
                        }
                    }
                }

                if !settings.activeProfile.isChild && completedRounds >= 3 {
                    HStack(spacing: 8) {
                        Text(AppLanguage.localized( "Session"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.textSecondary)
                        Spacer()
                        ForEach([5, 10, 15], id: \.self) { size in
                            let selected = activeRoundSize == size
                            Button {
                                preferredRoundSize = size
                            } label: {
                                Text("\(size)")
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(selected ? AppTheme.onAccentSoft : AppTheme.textPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        selected ? AppTheme.accentSoft : AppTheme.cardSubtle,
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        if settings.placementLevel == nil && completedRounds == 0 && !skippedPlacementOffer {
                            showTrainingPlacementPrompt = true
                        } else {
                            activeGameSource = selectedSource
                        }
                    } label: {
                        Label(trainerStartTitle, systemImage: "play.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    if let caption = trainerStartCaption {
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }

                NavigationLink {
                    StudyView(initialTopic: selectedTopicName)
                } label: {
                    Label(AppLanguage.localized( "Classic Flip Flashcards"), systemImage: "rectangle.stack")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(AppTheme.textPrimary)
                }
                .buttonStyle(.plain)
            }
            .padding(18)
        }
    }

    /// Shown until the user has taken the placement test once; afterwards it lives on the Progress screen.
    private var placementPromptCard: some View {
        Button {
            showPlacementTest = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "slider.horizontal.3")
                    .font(.headline)
                    .foregroundStyle(AppTheme.accent)
                    .frame(width: 40, height: 40)
                    .background(AppTheme.accentSoft, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppLanguage.localized( "Check Your Level (1-min Test)"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                    Text(AppLanguage.localized( "The game will skip words you already know."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .padding(14)
            .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// One row summarizing progress; tapping opens stats, vocabulary tiers and achievements.
    private var progressLinkCard: some View {
        let unlocked = summary.badges.filter(\.unlocked).count
        return NavigationLink {
            LearnProgressView(summary: summary, vocabularyCount: progress.count)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "chart.bar.fill")
                    .font(.headline)
                    .foregroundStyle(AppTheme.accent)
                    .frame(width: 40, height: 40)
                    .background(AppTheme.accentSoft, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppLanguage.localized( "Progress & achievements"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                    Text(verbatim: "\(summary.cefrLevel.rawValue) · \(summary.estimatedKnownWords) \(AppLanguage.localized( "words")) · 🏅 \(unlocked)/\(summary.badges.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(AppTheme.textSecondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .padding(14)
            .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var streakAndLevelCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 10) {
                    Image(systemName: "flame.fill")
                        .font(.title3)
                        .foregroundStyle(summary.currentStreakDays > 0 ? .orange : AppTheme.textSecondary)
                        .frame(width: 40, height: 40)
                        .background(
                            (summary.currentStreakDays > 0 ? Color.orange.opacity(0.14) : AppTheme.cardSubtle),
                            in: Circle()
                        )
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(summary.currentStreakDays) \(AppLanguage.localized( "day streak"))")
                            .font(.headline)
                            .foregroundStyle(AppTheme.textPrimary)
                        Text("\(AppLanguage.localized( "Best")): \(summary.longestStreakDays)d")
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
                Spacer()
                if !settings.activeProfile.isChild {
                    ShareCardButton(content: .progress(summary), title: AppLanguage.localized( "Share"), style: .pill)
                        .padding(.trailing, 4)
                }
                VStack(alignment: .trailing, spacing: 1) {
                    Text("Lv. \(summary.level) · \(summary.levelTitle)")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(AppTheme.accent)
                    Text("\(summary.totalXp) XP")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(AppLanguage.localized( "Today's goal"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.textSecondary)
                    Spacer()
                    Text("\(summary.todayReviewed) / \(summary.dailyGoal)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(summary.todayReviewed >= summary.dailyGoal ? AppTheme.accent : AppTheme.textSecondary)
                }
                ProgressView(
                    value: Double(min(summary.todayReviewed, summary.dailyGoal)),
                    total: Double(max(1, summary.dailyGoal))
                )
                .tint(AppTheme.accent)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(AppLanguage.localized( "Level progress"))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                    Spacer()
                    Text("\(summary.xpInCurrentLevel) / \(summary.xpForNextLevel) XP")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(AppTheme.textSecondary)
                }
                ProgressView(
                    value: Double(summary.xpInCurrentLevel),
                    total: Double(summary.xpForNextLevel)
                )
                .tint(AppTheme.accent)
            }
        }
    }

    private static let examPacks: [(tag: String, label: String, sprint: String)] = [
        ("ielts", "IELTS Academic", "14d Sprint"),
        ("toefl", "TOEFL Core", "21d Sprint"),
        ("torfl_patent", "TORFL / Work RU", "14d Sprint"),
    ]

    private var examPacksCard: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(AppLanguage.localized("Exam Packs & Sprinter"))
                            .font(.headline)
                            .foregroundStyle(AppTheme.textPrimary)
                        Spacer()
                        if !sprinterTag.isEmpty && sprinterDay > 0 {
                            Button(AppLanguage.localized("Clear")) {
                                settings.clearSprinterPlan()
                                sprinterTag = ""
                                sprinterDay = 0
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                    Text(AppLanguage.localized("Curated high-frequency decks for IELTS, TOEFL & Russian TORFL / Work-Patent."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.examPacks, id: \.tag) { pack in
                            Button {
                                activeGameSource = .examPack(tag: pack.tag, label: pack.label)
                            } label: {
                                Text(verbatim: "\(pack.label) · \(pack.sprint)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !sprinterTag.isEmpty && sprinterDay > 0 {
                    let daysLeft = max(1, sprinterDay - SettingsStore.todayEpochDay())
                    let pace = SettingsStore.sprinterDailyPace(daysLeft: daysLeft)
                    Text(verbatim: "Sprinter active (\(sprinterTag.uppercased())): ~\(pace) cards/day · \(daysLeft) days to exam")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.onAccentSoft)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    HStack(spacing: 8) {
                        ForEach([14, 30], id: \.self) { days in
                            Button {
                                let tag = settings.studyMode.partner == .russian ? "torfl_patent" : "ielts"
                                let target = SettingsStore.todayEpochDay() + days
                                settings.setSprinterPlan(examTag: tag, targetEpochDay: target)
                                sprinterTag = tag
                                sprinterDay = target
                            } label: {
                                Text(verbatim: "\(days)-day Sprint")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(AppTheme.cardSubtle, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func deckChip(title: String, source: GameDeckSource) -> some View {
        let active = selectedSource == source
        return Button {
            selectedSource = source
        } label: {
            Text(active ? "✓ \(title)" : title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? AppTheme.onAccentSoft : AppTheme.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    active ? AppTheme.accentSoft : AppTheme.cardSubtle,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }

}

extension GameDeckSource: Identifiable {
    var id: String {
        switch self {
        case .smartMix: return "smart_mix"
        case .dueReviews: return "due_reviews"
        case .weakWords: return "weak_words"
        case .saved: return "saved"
        case .topic(let t): return "topic_\(t)"
        case .examPack(let tag, _): return "exam_\(tag)"
        }
    }
}
