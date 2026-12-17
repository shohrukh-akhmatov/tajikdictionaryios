import SwiftData
import SwiftUI

struct TodayView: View {
    /// Only an approved provider can supply this seam; no default enrollments.
    struct NextActionPresentation {
        let snapshot: @MainActor () -> TodayActionBinding.Snapshot?
        let nowMs: @MainActor () -> Int64
        let dispatch: @MainActor (TodayActionBinding.Route) -> Void
    }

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
    var nextActionPresentation: NextActionPresentation? = nil
    #if DEBUG
    var privateTodayCandidateInput: TodayPreviewCandidateInput? = nil
    #endif

    @Environment(\.dictionaryRepository) private var repository
    @Environment(SettingsStore.self) private var settings
    @Query private var flashcards: [FlashcardProgress]
    @Query(sort: \HistoryItem.viewedAt, order: .reverse) private var history: [HistoryItem]
    @Query private var dailyLogs: [DailyStudyLog]
    @Query private var coinRecords: [CoinTransactionRecord]
    @Query private var grammarProgress: [GrammarTopicProgressRecord]
    @Query(sort: \ErrorEventRecord.createdAt, order: .reverse) private var errorEvents: [ErrorEventRecord]

    #if DEBUG
    private struct PrivatePreviewRoute: Identifiable {
        let profileID: String
        let activation: UUID
        let directionEpoch: UUID
        let input: TodayPreviewCandidateInput
        var id: TodayActionChoices.Identity {
            .init(privateProfile: profileID, activation: activation, candidateRevision: input.data)
        }
    }

    private struct PresentedPrivatePreview: Identifiable {
        let id = UUID()
        let route: PrivatePreviewRoute
        let token: ProfileActivationToken
    }

    private struct PrivateDeadlineMemory {
        let storeID: UUID
        let generation: Int64
        var routes: Set<TodayActionChoices.Identity> = []
    }

    @State private var privateChoices = TodayActionChoices()
    @State private var privatePreview: PresentedPrivatePreview?
    @State private var privateDeadlineMemory: PrivateDeadlineMemory?
    #endif
    @State private var nextActionChoices = TodayActionChoices()
    @State private var selectedCards = 5
    @State private var showWallet = false
    @State private var wordOfTheDay: TodayWordOfTheDay?
    @State private var revealedWotdL1 = false

    @MainActor
    private func currentNextActionSnapshot(
        _ presentation: NextActionPresentation
    ) -> TodayActionBinding.Snapshot? {
        guard let snapshot = presentation.snapshot(),
              !settings.activeProfile.isChild,
              snapshot.activeScope.profileID == settings.activeProfileId else { return nil }
        return snapshot
    }

    @MainActor
    private var nextActionCard: some View {
        let presentation = nextActionPresentation
        let offer = presentation.flatMap {
            TodayActionBinding.render(currentNextActionSnapshot($0), nowMs: $0.nowMs())
        }
        let identity = offer.map { TodayActionChoices.Identity($0.route) }
        return Group {
            if let presentation, let offer, let identity {
                switch nextActionChoices.visibility(for: identity) {
                case .start:
                    AppCard(cornerRadius: 20) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: nextActionRationale(offer)).font(.subheadline)
                            Button {
                                guard let route = authorizedNextAction(offer, presentation),
                                      nextActionChoices.canStart(identity) else { return }
                                presentation.dispatch(route)
                            } label: {
                                Text(verbatim: TodayActionLabel.start.text(settings.appLanguage))
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            Button {
                                guard authorizedNextAction(offer, presentation) != nil else { return }
                                nextActionChoices.deferOffer(identity)
                            } label: {
                                Text(verbatim: TodayActionLabel.later.text(settings.appLanguage))
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            Button {
                                guard authorizedNextAction(offer, presentation) != nil else { return }
                                nextActionChoices.skip(identity)
                            } label: {
                                Text(verbatim: TodayActionLabel.skip.text(settings.appLanguage))
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                        }
                    }
                case .later:
                    Button {
                        guard authorizedNextAction(offer, presentation) != nil else { return }
                        nextActionChoices.showAgain(identity)
                    } label: {
                        Text(verbatim: TodayActionLabel.showAgain.text(settings.appLanguage))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                case .skipped, nil:
                    EmptyView()
                }
            }
        }
        .onChange(of: identity, initial: true) { _, newest in
            nextActionChoices.observe(newest)
        }
    }

    #if DEBUG
    @MainActor
    private var privatePreviewRoute: PrivatePreviewRoute? {
        guard let directionEpoch = TodayPrivateLookup.directionEpoch(settings: settings),
              settings.profiles.contains(where: { $0.id.utf8.elementsEqual(settings.activeProfileId.utf8) }),
              settings.activeProfile.id.utf8.elementsEqual(settings.activeProfileId.utf8),
              let input = privateTodayCandidateInput,
              let current = TodayPrivateDebugInput.load(
                  profileID: settings.activeProfileId, isChild: settings.activeProfile.isChild
              ), current.data == input.data else { return nil }
        return PrivatePreviewRoute(profileID: settings.activeProfileId,
                                   activation: settings.privateTodayActivation, directionEpoch: directionEpoch,
                                   input: current)
    }

    @MainActor
    private func isPrivatePreviewCurrent(_ route: PrivatePreviewRoute) -> Bool {
        guard let current = privatePreviewRoute else { return false }
        return current.id == route.id && current.directionEpoch == route.directionEpoch
    }

    @MainActor
    private func isPrivatePreviewPresented(_ opened: PresentedPrivatePreview) -> Bool {
        privatePreview?.id == opened.id && settings.isTokenLive(opened.token)
            && isPrivatePreviewCurrent(opened.route)
    }

    @MainActor
    private func hasObservedDeadline(_ opened: PresentedPrivatePreview) -> Bool {
        guard isPrivatePreviewPresented(opened), let memory = privateDeadlineMemory,
              memory.storeID == settings.storeInstanceID,
              memory.generation == settings.profileActivationGeneration else { return false }
        return memory.routes.contains(opened.route.id)
    }

    @MainActor
    private func noteObservedDeadline(_ opened: PresentedPrivatePreview) {
        guard isPrivatePreviewPresented(opened) else { return }
        let storeID = settings.storeInstanceID
        let generation = settings.profileActivationGeneration
        var memory = privateDeadlineMemory ?? PrivateDeadlineMemory(storeID: storeID, generation: generation)
        if memory.storeID != storeID || memory.generation != generation {
            memory = PrivateDeadlineMemory(storeID: storeID, generation: generation)
        }
        memory.routes.insert(opened.route.id)
        privateDeadlineMemory = memory
    }

    @MainActor
    private func privatePreviewCard(_ route: PrivatePreviewRoute) -> some View {
        let identity = route.id
        return Group {
            switch privateChoices.visibility(for: identity) {
            case .start:
                AppCard(cornerRadius: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Private A2 text preview · Not graded").font(.subheadline)
                        privateChoiceButton(.start) {
                            guard privatePreview == nil,
                                  privateChoices.canStart(identity), isPrivatePreviewCurrent(route) else { return }
                            privatePreview = PresentedPrivatePreview(route: route, token: settings.currentActivationToken)
                        }
                        privateChoiceButton(.later) {
                            guard isPrivatePreviewCurrent(route) else { return }
                            privateChoices.deferOffer(identity)
                        }
                        privateChoiceButton(.skip) {
                            guard isPrivatePreviewCurrent(route) else { return }
                            privateChoices.skip(identity)
                        }
                    }
                }
            case .later:
                privateChoiceButton(.showAgain) {
                    guard isPrivatePreviewCurrent(route) else { return }
                    privateChoices.showAgain(identity)
                }
            case .skipped, nil:
                EmptyView()
            }
        }
        .onChange(of: identity, initial: true) { _, latest in
            privateChoices.observe(latest)
            if privatePreview?.route.id != latest { privatePreview = nil }
        }
        .onChange(of: route.directionEpoch, initial: true) { _, newest in
            if let opened = privatePreview, opened.route.directionEpoch != newest { privatePreview = nil }
        }
        .sheet(item: $privatePreview) { opened in
            NavigationStack {
                TodayLearningPreview(
                    profileID: opened.route.profileID,
                    privateInput: opened.route.input,
                    privateAuthorization: { isPrivatePreviewPresented(opened) },
                    observedDelayedDeadline: { hasObservedDeadline(opened) },
                    onDelayedDeadlineObserved: { noteObservedDeadline(opened) }
                )
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") {
                                if privatePreview?.id == opened.id { privatePreview = nil }
                            }
                        }
                    }
            }
        }
    }

    private func privateChoiceButton(_ label: TodayActionLabel, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: label.text(settings.appLanguage))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
    }
    #endif

    @MainActor
    private func authorizedNextAction(
        _ offer: TodayActionBinding.Offer, _ presentation: NextActionPresentation
    ) -> TodayActionBinding.Route? {
        guard let route = TodayActionBinding.authorize(
            offer, latest: currentNextActionSnapshot(presentation), nowMs: presentation.nowMs()
        ), TodayActionChoices.Identity(route) == TodayActionChoices.Identity(offer.route) else { return nil }
        return route
    }

    private func nextActionRationale(_ offer: TodayActionBinding.Offer) -> String {
        if settings.appLanguage == .tajik { return offer.rationaleTg }
        let copy: (en: String, ru: String, uz: String)
        switch offer.route.action {
        case .delayedRecall:
            copy = ("It’s time for a delayed review.", "Пора повторить материал после паузы.", "Oraliqdan keyin takrorlash vaqti keldi.")
        case .recall:
            copy = ("It’s time to recall the word.", "Пора вспомнить слово.", "Soʻzni eslash vaqti keldi.")
        case .authenticTask:
            copy = ("Use the word in context.", "Используйте слово в контексте.", "Soʻzni kontekstda ishlating.")
        case .reviewedStarter:
            copy = ("Reviewed starter material is ready.", "Проверенный материал для начала готов.", "Tekshirilgan boshlangʻich material tayyor.")
        case .none:
            return ""
        }
        switch settings.appLanguage {
        case .tajik: return offer.rationaleTg
        case .english: return copy.en
        case .russian: return copy.ru
        case .uzbek: return copy.uz
        }
    }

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

    private var coinBalance: Int {
        coinRecords.filter { $0.status != "reversed" && $0.status != "rejected" }.reduce(0) { $0 + $1.amount }
    }

    private var habit: WeeklyHabitProgress {
        ZeroWillpowerEngine.computeWeeklyHabit(logs: dailyLogs.map(\.snapshot), goalDays: settings.weeklyGoalDays)
    }

    private var comebackPlan: ComebackPlan? {
        ZeroWillpowerEngine.buildComebackPlan(cards: flashcards.map(\.snapshot), logs: dailyLogs.map(\.snapshot))
    }

    private var cappedDue: [WordProgressSnapshot] {
        ZeroWillpowerEngine.capVisibleDueQueue(cards: flashcards.map(\.snapshot))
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

    private var knownCount: Int {
        flashcards.filter { $0.isKnownSkipped || $0.vocabState == VocabState.known.rawValue || $0.masteryStage >= 4 }.count
    }

    private var nextMilestone: RealWorldMilestone {
        let list = ZeroWillpowerEngine.realWorldMilestones(estimatedKnownWords: knownCount)
        return list.first(where: { !$0.unlocked }) ?? list.last!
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
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        ModeSwitcher(mode: $settings.mode)
                        HeaderProfileActions(onOpenYou: onOpenYou)
                    }
                }
                .sheet(isPresented: $showWallet) {
                    WalletSheetView()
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

            #if DEBUG
            if let privateRoute = privatePreviewRoute {
                privatePreviewCard(privateRoute)
            } else {
                nextActionCard
            }
            #else
            nextActionCard
            #endif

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
                                        Text("2. Output: Writing Studio Synthesis")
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
                                    HStack {
                                        Image(systemName: "hare.fill")
                                            .foregroundStyle(.green)
                                        Text("4. Fluency: 45s Recall Sprint")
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
                                Text("You still know ~\(comeback.retainedPercentEstimate)% of your words. Let's start with 5 easy wins.")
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
                            Text("\(habit.completedDaysThisWeek) of \(habit.goalDays) learning days this week")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                            ProgressView(value: habit.fraction)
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
                        VStack(alignment: .leading, spacing: 6) {
                            Text(AppLanguage.localized("Real-world progress"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.accent)
                            Text(milestoneLabel(nextMilestone.id))
                                .font(.subheadline.weight(.semibold))
                            ProgressView(value: nextMilestone.progress)
                                .tint(AppTheme.accent)
                            Text("\(min(nextMilestone.currentKnownWords, nextMilestone.targetKnownWords)) / \(nextMilestone.targetKnownWords)")
                                .font(.caption2)
                                .foregroundStyle(AppTheme.textSecondary)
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

    private func milestoneLabel(_ id: String) -> String {
        switch id {
        case "greetings": return AppLanguage.localized("Everyday greetings & signs")
        case "cafe": return AppLanguage.localized("Café, menu & shopping")
        case "travel": return AppLanguage.localized("Travel & city directions")
        case "work": return AppLanguage.localized("Workplace & daily tasks")
        default: return AppLanguage.localized("News, articles & films")
        }
    }
}