import SwiftData
import SwiftUI

/// Only an exact, mounted registered adult can display or copy the backup credential.
struct YouBackupAdultReceipt: Equatable {
    let owner: WordGameLaunchOrigin
    let mount: UUID

    @MainActor
    static func capture(settings: SettingsStore, context: ModelContext,
                        mountedOrigin: SavedWordProfileOrigin?, mount: UUID?) -> Self? {
        guard let mount, let mountedOrigin,
              let owner = WordGameLaunchOrigin.capture(settings: settings, context: context, origin: mountedOrigin),
              owner.owner.kind == .adult,
              owner.owner.profileID.utf8.elementsEqual(settings.activeProfileId.utf8),
              owner.owner.profileID.utf8.elementsEqual(mountedOrigin.profileID.utf8) else { return nil }
        return .init(owner: owner, mount: mount)
    }

    // Swift String equality allows canonically equivalent byte sequences. A profile
    // identifier/receipt is authority, not linguistic text.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.mount == rhs.mount && lhs.owner == rhs.owner
            && lhs.owner.owner.profileID.utf8.elementsEqual(rhs.owner.owner.profileID.utf8)
    }

    func matches(observedOwner: WordGameLaunchOrigin?, currentMount: UUID?) -> Bool {
        guard let observedOwner else { return false }
        return owner.owner.kind == .adult && owner.matches(observedOwner) && mount == currentMount
            && owner.owner.profileID.utf8.elementsEqual(observedOwner.owner.profileID.utf8)
    }

    func copyableCode(renderedCode: String, currentCode: String,
                      observedOwner: WordGameLaunchOrigin?, currentMount: UUID?, plusActive: Bool) -> String? {
        guard plusActive, matches(observedOwner: observedOwner, currentMount: currentMount),
              !renderedCode.isEmpty, renderedCode.utf8.elementsEqual(currentCode.utf8) else { return nil }
        return renderedCode
    }
}

private struct YouBackupCopiedCode {
    let receipt: YouBackupAdultReceipt
    let code: String
}

struct YouView: View {
    var onClose: (() -> Void)? = nil
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var backupMountedOrigin
    @Environment(SettingsStore.self) private var settings
    @Query private var flashcards: [FlashcardProgress]
    @Query private var dailyLogs: [DailyStudyLog]

    @State private var lexiconStats: LexiconStats = .fallback
    @State private var showProfileSwitcher = false
    @State private var showPlus = false
    @State private var showHistory = false
    @State private var showSettings = false
    @State private var showParentGate = false
    @State private var gatedAction: (() -> Void)?
    @State private var backupMount: UUID?
    @State private var copiedBackupCode: YouBackupCopiedCode?
    // The @Query rows belong to this first mounted You owner, not a later
    // profile or same-ID store replacement. Do not remint on navigation return.
    @State private var didCaptureProgressOwner = false
    @State private var progressMountedOwner: WordGameMountedOwner?

    private var habit: WeeklyHabitProgress {
        ZeroWillpowerEngine.computeWeeklyHabit(logs: dailyLogs.map(\.snapshot), goalDays: settings.weeklyGoalDays)
    }


    private var summary: GamificationSummary {
        WordGameEngine.computeSummary(
            progress: flashcards.map(\.snapshot),
            logs: dailyLogs.map(\.snapshot),
            dailyGoal: settings.dailyGoal,
            lexiconStats: lexiconStats,
            placementLevel: settings.placementLevel,
            placementBaselineWords: settings.placementBaselineWords
        )
    }

    private var knownCount: Int {
        flashcards.filter { $0.isKnownSkipped || $0.vocabState == VocabState.known.rawValue || $0.masteryStage >= 4 }.count
    }

    private var milestones: [RealWorldMilestone] {
        let est = max(knownCount, settings.profileStats[settings.activeProfile.id]?.knownWordsCount ?? 0)
        return ZeroWillpowerEngine.realWorldMilestones(estimatedKnownWords: est)
    }

    var body: some View {
        @Bindable var settings = settings
        let renderedBackupReceipt = YouBackupAdultReceipt.capture(
            settings: settings, context: modelContext, mountedOrigin: backupMountedOrigin, mount: backupMount
        )
        let renderedProgressReceipt = progressMountedOwner.flatMap { mounted in
            ProgressSummaryReceipt.capture(settings: settings, context: modelContext,
                                           mountedOrigin: backupMountedOrigin, expectedMountedOwner: mounted,
                                           summary: { summary }, vocabularyCount: { flashcards.count })
        }
        NavigationStack {
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(settings.activeProfile.localizedDisplayName)
                                .font(.headline)
                            Text("Weekly streak: \(habit.weeklyStreakWeeks) wk")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.accent)
                        }
                        Spacer()
                        ProfileHeaderChip(activeProfile: settings.activeProfile, profileCount: min(settings.studyPlan.profileLimit, settings.profiles.count)) {
                            runGuarded { showProfileSwitcher = true }
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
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
                }

                Section("Skills & Real-World Progress") {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) { skillCounts }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 12) { skillCounts }
                    }
                    .padding(.vertical, 4)

                    ForEach(milestones) { m in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text((m.unlocked ? "✓ " : "") + milestoneTitle(m.id))
                                    .font(.subheadline.weight(m.unlocked ? .semibold : .regular))
                                    .foregroundStyle(m.unlocked ? AppTheme.success : AppTheme.textPrimary)
                                Spacer()
                                Text("\(min(m.currentKnownWords, m.targetKnownWords))/\(m.targetKnownWords)")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            ProgressView(value: m.progress)
                                .tint(m.unlocked ? AppTheme.success : AppTheme.accent)
                        }
                    }
                }

                Section("6-Dimension Language Mastery") {
                    let formRepsSum = flashcards.reduce(0) { $0 + $1.formReps }
                    let meaningRepsSum = flashcards.reduce(0) { $0 + $1.recognitionReps }
                    let contextRepsSum = flashcards.reduce(0) { $0 + $1.contextReps }
                    let collocationRepsSum = flashcards.reduce(0) { $0 + $1.collocationReps }
                    let receptiveRepsSum = flashcards.reduce(0) { $0 + $1.recognitionReps + $1.listeningReps }
                    let productiveRepsSum = flashcards.reduce(0) { $0 + $1.productionReps }

                    let dimensions: [(String, Int)] = [
                        ("Form & Spelling", formRepsSum),
                        ("Meaning Recognition", meaningRepsSum),
                        ("Context & Cloze", contextRepsSum),
                        ("Collocation & Grammar", collocationRepsSum),
                        ("Receptive (Reading/Audio)", receptiveRepsSum),
                        ("Productive (Typing/Spoken)", productiveRepsSum)
                    ]

                    ForEach(dimensions, id: \.0) { dim in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(dim.0)
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textPrimary)
                                Spacer()
                                Text("\(dim.1) reps")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            ProgressView(value: min(1.0, Double(dim.1) / 50.0))
                                .tint(AppTheme.accent)
                        }
                    }
                }

                Section("Subscriptions") {
                    if let record = settings.practiceMilestones, record.until > .distantPast {
                        TimelineView(.explicit([Date.now, record.until])) { timeline in
                            if record.isGrantActive(nowEpochMs: Int64(timeline.date.timeIntervalSince1970 * 1000)) {
                                Label {
                                    VStack(alignment: .leading) {
                                        Text(AppLanguage.localized("Practice reward · Ad-free until"))
                                        Text(record.until, format: .dateTime.month().day().hour().minute())
                                    }
                                } icon: { Image(systemName: "checkmark.seal") }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                    Button {
                        runGuarded { showPlus = true }
                    } label: {
                        HStack {
                            Label(settings.studyPlan == .free ? "Jahon plans" : settings.studyPlan.title, systemImage: "crown.fill")
                            Spacer()
                            if settings.studyPlan != .free {
                                Text("Active")
                                    .font(.caption.bold())
                                    .foregroundStyle(AppTheme.success)
                            }
                        }
                    }
                }

                if let renderedBackupReceipt {
                    Section(AppLanguage.localized("Backup & Transfer")) {
                        if settings.plusActive {
                            let renderedCode = settings.syncCode
                            if !renderedCode.isEmpty {
                                Text(AppLanguage.localized("Accountless Sync Code"))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                                HStack {
                                    Text(renderedCode)
                                        .font(.system(.subheadline, design: .monospaced).bold())
                                    Spacer()
                                    Button(AppLanguage.localized("Copy")) {
                                        guard let currentReceipt = YouBackupAdultReceipt.capture(
                                            settings: settings, context: modelContext,
                                            mountedOrigin: backupMountedOrigin, mount: backupMount
                                        ), currentReceipt == renderedBackupReceipt,
                                        let code = renderedBackupReceipt.copyableCode(
                                            renderedCode: renderedCode, currentCode: settings.syncCode,
                                            observedOwner: currentReceipt.owner, currentMount: currentReceipt.mount,
                                            plusActive: settings.plusActive
                                        ) else { return }
                                        UIPasteboard.general.string = code
                                        copiedBackupCode = .init(receipt: renderedBackupReceipt, code: code)
                                    }
                                    .buttonStyle(.adaptiveBorderless)
                                }
                                if let copied = copiedBackupCode, copied.receipt == renderedBackupReceipt,
                                   copied.code.utf8.elementsEqual(renderedCode.utf8) {
                                    Text(AppLanguage.localized("Copied"))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.accent)
                                }
                            }
                        }
                        // HOLD: the current remote actor has no exact owner-admitted send boundary,
                        // and legacy async restore can mutate after an owner change. Preserve the
                        // local backup and existing code; never generate or transfer data here.
                        Text("Online backup and restore are unavailable right now.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                        Text(AppLanguage.localized("Local backup"))
                            .font(.subheadline.weight(.semibold))
                        Text("Export your profiles as a JSON file in Settings.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }

                Section(AppLanguage.localized("If–Then Learning Plan")) {
                    Text(AppLanguage.localized("Optional implementation intention (e.g. \"After dinner, I will review 5 words\")."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                    TextField(AppLanguage.localized("After dinner, I will review 5 words"), text: $settings.ifThenPlan)
                    if !settings.ifThenPlan.isEmpty {
                        Button(AppLanguage.localized("Clear"), role: .destructive) {
                            settings.ifThenPlan = ""
                        }
                    }
                }

                if renderedBackupReceipt != nil {
                    Section(AppLanguage.localized("1-on-1 Study Buddy")) {
                        // HOLD: current install-scoped remote calls have no explicit adult
                        // consent or exact learner/transport authority. Do not expose codes,
                        // partner data, link, or nudge until that boundary is verified.
                        Text("Study Buddy is unavailable right now.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }

                Section {
                    if !settings.activeProfile.isChild {
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle(AppLanguage.localized("Anonymous Progress Metrics"), isOn: $settings.analyticsOptIn)
                                .onChange(of: settings.analyticsOptIn) { _, enabled in
                                    if enabled {
                                        let inst = settings.installId
                                        Task {
                                            _ = await SupabaseSyncClient.shared.logAnonymousFunnelEvent(
                                                installId: inst,
                                                eventName: "analytics_opt_in_enabled",
                                                props: ["platform": "ios"]
                                            )
                                        }
                                    }
                                }
                            Text(AppLanguage.localized("Optional zero-PII study funnel telemetry"))
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                    if let receipt = renderedProgressReceipt {
                        NavigationLink {
                            LearnProgressView(receipt: receipt)
                        } label: {
                            Label(AppLanguage.localized("Detailed Progress"), systemImage: "chart.bar.fill")
                        }
                    }
                    Button {
                        showHistory = true
                    } label: {
                        Label(AppLanguage.localized("History"), systemImage: "clock")
                    }
                    Button {
                        runGuarded { showSettings = true }
                    } label: {
                        Label(AppLanguage.localized("Settings"), systemImage: "gearshape")
                    }
                }
            }
            .navigationTitle(AppLanguage.localized("You"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onClose {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(AppLanguage.localized("Close")) { onClose() }
                    }
                }
            }
            .navigationDestination(for: Int64.self) { EntryDetailView(entryId: $0) }
            .task {
                lexiconStats = (try? await repository?.lexiconStats()) ?? .fallback
            }
            .task(id: "\(habit.completedDaysThisWeek)-\(settings.weeklyGoalDays)-\(settings.activeProfile.name)") {
                settings.syncWidgetWeeklyProgress(completedDays: habit.completedDaysThisWeek, goalDays: habit.goalDays)
            }

            .onAppear {
                if backupMount == nil { backupMount = UUID() }
                if !didCaptureProgressOwner {
                    didCaptureProgressOwner = true
                    progressMountedOwner = ProgressSummaryReceipt.currentOrigin(
                        settings: settings, context: modelContext, mountedOrigin: backupMountedOrigin
                    )?.owner
                }
            }
            .onDisappear {
                backupMount = nil
                copiedBackupCode = nil
            }
            .onChange(of: renderedBackupReceipt) { _, _ in
                let current = YouBackupAdultReceipt.capture(
                    settings: settings, context: modelContext, mountedOrigin: backupMountedOrigin, mount: backupMount
                )
                if copiedBackupCode?.receipt != current { copiedBackupCode = nil }
            }
            .onChange(of: settings.plusActive) { _, _ in
                if !settings.plusActive { copiedBackupCode = nil }
            }
            .onChange(of: renderedBackupReceipt != nil && settings.plusActive ? Array(settings.syncCode.utf8) : []) { _, _ in
                if let copied = copiedBackupCode, !copied.code.utf8.elementsEqual(settings.syncCode.utf8) {
                    copiedBackupCode = nil
                }
            }
            .sheet(isPresented: $showProfileSwitcher) { ProfileSwitcherSheet() }
            .sheet(isPresented: $showPlus) { PlusPaywallSheetView() }
            .sheet(isPresented: $showHistory) { HistoryView() }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showParentGate) {
                ParentGateSheet {
                    gatedAction?()
                    gatedAction = nil
                }
            }
        }
    }

    private func runGuarded(_ action: @escaping () -> Void) {
        if settings.activeProfile.isChild {
            gatedAction = action
            showParentGate = true
        } else {
            action()
        }
    }

    @ViewBuilder private var skillCounts: some View {
        skillStat(AppLanguage.localized("Recognition"), flashcards.filter { $0.recognitionReps > 0 }.count)
        skillStat(AppLanguage.localized("Context"), flashcards.filter { $0.contextReps > 0 }.count)
        skillStat(AppLanguage.localized("Production"), flashcards.filter { $0.productionReps > 0 }.count)
    }

    private func skillStat(_ title: String, _ count: Int) -> some View {
        VStack(spacing: 2) {
            Text("\(count)")
                .font(.title3.bold())
                .foregroundStyle(AppTheme.accent)
            Text(title)
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func milestoneTitle(_ id: String) -> String {
        switch id {
        case "greetings": return AppLanguage.localized("Everyday greetings & signs")
        case "cafe": return AppLanguage.localized("Café, menu & shopping")
        case "travel": return AppLanguage.localized("Travel & city directions")
        case "work": return AppLanguage.localized("Workplace & daily tasks")
        default: return AppLanguage.localized("News, articles & films")
        }
    }

}
