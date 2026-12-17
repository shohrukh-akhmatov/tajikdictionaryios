import SwiftData
import SwiftUI

struct YouView: View {
    var onClose: (() -> Void)? = nil
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings
    @Query private var flashcards: [FlashcardProgress]
    @Query private var dailyLogs: [DailyStudyLog]
    @Query private var coinRecords: [CoinTransactionRecord]

    @State private var lexiconStats: LexiconStats = .fallback
    @State private var showProfileSwitcher = false
    @State private var showWallet = false
    @State private var showReferral = false
    @State private var showPlus = false
    @State private var showHistory = false
    @State private var showSettings = false
    @State private var showParentGate = false
    @State private var gatedAction: (() -> Void)?
    @State private var showRestoreAlert = false
    @State private var restoreCodeInput = ""
    @State private var syncStatus: String?
    @State private var syncBusy = false
    @State private var myBuddyCode = ""
    @State private var buddyCodeInput = ""
    @State private var buddyStatus: StudyBuddyStatus?
    @State private var buddyFeedback: String?
    @State private var buddyBusy = false

    private var habit: WeeklyHabitProgress {
        ZeroWillpowerEngine.computeWeeklyHabit(logs: dailyLogs.map(\.snapshot), goalDays: settings.weeklyGoalDays)
    }

    private var coinBalance: Int {
        coinRecords.filter { $0.status != "reversed" && $0.status != "rejected" }.reduce(0) { $0 + $1.amount }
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
                        ProfileHeaderChip(activeProfile: settings.activeProfile, profileCount: settings.profiles.count) {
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
                    HStack {
                        skillStat("Recognition", flashcards.filter { $0.recognitionReps > 0 || $0.repetitions > 0 }.count)
                        Spacer()
                        skillStat("Context", flashcards.filter { $0.contextReps > 0 || $0.masteryStage >= 2 }.count)
                        Spacer()
                        skillStat("Production", flashcards.filter { $0.productionReps > 0 || $0.vocabState == VocabState.known.rawValue }.count)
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

                Section(AppLanguage.localized("Rewards & Plus")) {
                    Button {
                        showWallet = true
                    } label: {
                        HStack {
                            Label(AppLanguage.localized("Coin Wallet"), systemImage: "dollarsign.circle.fill")
                            Spacer()
                            Text("\(coinBalance)")
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                    Button {
                        runGuarded { showReferral = true }
                    } label: {
                        Label(AppLanguage.localized("Invite a Learner (30 + 30 Coins)"), systemImage: "gift.fill")
                    }
                    Button {
                        runGuarded { showPlus = true }
                    } label: {
                        HStack {
                            Label(AppLanguage.localized("ZABONOMUZ Plus"), systemImage: "crown.fill")
                            Spacer()
                            if settings.plusActive {
                                Text("Active")
                                    .font(.caption.bold())
                                    .foregroundStyle(AppTheme.success)
                            }
                        }
                    }
                }

                Section(AppLanguage.localized("Accountless Sync Code")) {
                    Text(AppLanguage.localized("Back up and restore across Android & iOS without creating an account or storing personal data."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                    HStack {
                        Text(settings.syncCode.isEmpty ? "Tap Backup to generate" : settings.syncCode)
                            .font(.system(.subheadline, design: .monospaced).bold())
                        Spacer()
                        if !settings.syncCode.isEmpty {
                            Button(AppLanguage.localized("Copy")) {
                                UIPasteboard.general.string = settings.syncCode
                                syncStatus = AppLanguage.localized("Copied")
                            }
                            .buttonStyle(.adaptiveBorderless)
                        }
                    }
                    HStack {
                        Button("Backup Now") {
                            Task { await performCloudBackup() }
                        }
                        .disabled(syncBusy)
                        Spacer()
                        Button("Restore") {
                            showRestoreAlert = true
                        }
                        .disabled(syncBusy)
                    }
                    if let syncStatus {
                        Text(syncStatus)
                            .font(.caption)
                            .foregroundStyle(AppTheme.accent)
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

                Section(AppLanguage.localized("AI learning memory")) {
                    Toggle(AppLanguage.localized("AI learning memory"), isOn: $settings.aiMemoryEnabled)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(["everyday", "travel", "work", "exam", "study"], id: \.self) { tag in
                                let active = settings.learnerGoalTag.caseInsensitiveCompare(tag) == .orderedSame
                                Button {
                                    settings.learnerGoalTag = active ? "" : tag
                                } label: {
                                    Text(tag.capitalized)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(active ? AppTheme.accentSoft : AppTheme.cardSubtle, in: Capsule())
                                        .foregroundStyle(active ? AppTheme.onAccentSoft : AppTheme.textPrimary)
                                }
                                .buttonStyle(.adaptivePlain)
                            }
                        }
                    }
                    let focusWords = settings.recurringFocusWords
                    if !focusWords.isEmpty {
                        Text("Focus words: \(focusWords.joined(separator: ", "))")
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    if !settings.learnerGoalTag.isEmpty || !focusWords.isEmpty {
                        Button(AppLanguage.localized("Clear AI memory"), role: .destructive) {
                            settings.learnerGoalTag = ""
                            settings.clearRecurringMistakes()
                            settings.aiMemoryEnabled = true
                        }
                    }
                }

                Section(AppLanguage.localized("1-on-1 Study Buddy")) {
                    Text(AppLanguage.localized("Share your weekly goal days with 1 trusted friend and send 1 encouraging nudge per day."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                    HStack {
                        Text(myBuddyCode.isEmpty ? SettingsStore.buddyCode(for: settings.installId) : myBuddyCode)
                            .font(.system(.subheadline, design: .monospaced).bold())
                        Spacer()
                        Button(AppLanguage.localized("Copy")) {
                            let code = myBuddyCode.isEmpty ? SettingsStore.buddyCode(for: settings.installId) : myBuddyCode
                            UIPasteboard.general.string = code
                            buddyFeedback = AppLanguage.localized("Copied")
                        }
                        .buttonStyle(.adaptiveBorderless)
                    }
                    if let b = buddyStatus, !b.partnerInstallId.isEmpty {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(b.partnerAlias) (\(b.partnerCode))")
                                    .font(.subheadline.weight(.semibold))
                                Text("\(b.partnerActiveDays) / \(b.partnerGoalDays) days this week")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.success)
                                if !b.lastNudgeNote.isEmpty {
                                    Text(b.lastNudgeNote)
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                            }
                            Spacer()
                            Button(AppLanguage.localized("Nudge 1/day")) {
                                runGuarded {
                                    Task {
                                        buddyBusy = true
                                        defer { buddyBusy = false }
                                        let ok = await SupabaseSyncClient.shared.sendBuddyNudge(
                                            fromInstallId: settings.installId,
                                            toInstallId: b.partnerInstallId
                                        )
                                        if ok {
                                            buddyStatus?.canNudgeToday = false
                                        }
                                        buddyFeedback = ok
                                            ? AppLanguage.localized("Encouraging nudge sent!")
                                            : AppLanguage.localized("Already nudged today.")
                                    }
                                }
                            }
                            .disabled(!b.canNudgeToday || buddyBusy)
                        }
                    } else {
                        TextField(AppLanguage.localized("Friend's BD-XXXXXX code"), text: $buddyCodeInput)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                        Button(AppLanguage.localized("Link Study Buddy")) {
                            let cleanCode = buddyCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                            guard cleanCode.count >= 5 else { return }
                            runGuarded {
                                Task {
                                    buddyBusy = true
                                    defer { buddyBusy = false }
                                    let linked = await SupabaseSyncClient.shared.linkStudyBuddy(
                                        myInstallId: settings.installId,
                                        partnerBuddyCode: cleanCode
                                    )
                                    buddyStatus = linked
                                    buddyFeedback = linked != nil
                                        ? "Linked with \(linked!.partnerAlias)!"
                                        : AppLanguage.localized("Buddy code not found yet.")
                                }
                            }
                        }
                        .disabled(buddyCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).count < 5 || buddyBusy)
                    }
                    if let buddyFeedback {
                        Text(buddyFeedback)
                            .font(.caption)
                            .foregroundStyle(AppTheme.accent)
                    }
                }

                Section {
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
                    NavigationLink {
                        LearnProgressView(summary: summary, vocabularyCount: flashcards.count)
                    } label: {
                        Label(AppLanguage.localized("Detailed Progress"), systemImage: "chart.bar.fill")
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
                _ = await settings.syncPendingCoinTransactions(context: modelContext)
            }
            .task(id: "\(habit.completedDaysThisWeek)-\(settings.weeklyGoalDays)-\(settings.activeProfile.name)") {
                settings.syncWidgetWeeklyProgress(completedDays: habit.completedDaysThisWeek, goalDays: habit.goalDays)
                let inst = settings.installId
                let code = SettingsStore.buddyCode(for: inst)
                myBuddyCode = code
                let rawAlias = settings.activeProfile.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let alias = rawAlias.isEmpty ? "Learner" : rawAlias
                let latestDay = dailyLogs.map(\.dateKey).max()
                let sig = "\(inst)|\(alias)|\(habit.completedDaysThisWeek)|\(habit.goalDays)|\(latestDay ?? "")"
                if settings.lastSyncedBuddySignature != sig {
                    let synced = await SupabaseSyncClient.shared.upsertStudyBuddyProfile(
                        installId: inst,
                        buddyCode: code,
                        displayAlias: alias,
                        weeklyActiveDays: habit.completedDaysThisWeek,
                        weeklyGoalDays: habit.goalDays,
                        lastActiveDay: latestDay
                    )
                    if synced != nil {
                        settings.lastSyncedBuddySignature = sig
                    }
                }
            }
            .sheet(isPresented: $showProfileSwitcher) { ProfileSwitcherSheet() }
            .sheet(isPresented: $showWallet) { WalletSheetView() }
            .sheet(isPresented: $showReferral) { ReferralSheetView() }
            .sheet(isPresented: $showPlus) { PlusPaywallSheetView() }
            .sheet(isPresented: $showHistory) { HistoryView() }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showParentGate) {
                ParentGateSheet {
                    gatedAction?()
                    gatedAction = nil
                }
            }
            .alert(AppLanguage.localized("Accountless Sync Code"), isPresented: $showRestoreAlert) {
                TextField("XXXX-XXXX-XXXX", text: $restoreCodeInput)
                Button("Restore") {
                    Task { await performCloudRestore(code: restoreCodeInput) }
                }
                Button(AppLanguage.localized("Cancel"), role: .cancel) { }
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

    private func skillStat(_ title: String, _ count: Int) -> some View {
        VStack(spacing: 2) {
            Text("\(count)")
                .font(.title3.bold())
                .foregroundStyle(AppTheme.accent)
            Text(title)
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
        }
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

    @MainActor
    private func performCloudBackup() async {
        syncBusy = true
        defer { syncBusy = false }
        let hadExistingCode = !settings.syncCode.isEmpty
        let code: String
        if settings.syncCode.isEmpty {
            let chars = Array("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")
            var out = ""
            for i in 0..<12 {
                if i > 0 && i % 4 == 0 { out.append("-") }
                out.append(chars.randomElement() ?? "Z")
            }
            settings.syncCode = out
            code = out
        } else {
            code = settings.syncCode
        }
        guard let data = try? settings.exportAllProfilesData() else {
            syncStatus = "Could not serialize backup"
            return
        }
        let ok = await SupabaseSyncClient.shared.pushSyncSnapshot(syncCode: code, payloadData: data)
        syncStatus = ok ? "Backed up anonymously" : "Offline — try again online"
    }

    @MainActor
    private func performCloudRestore(code: String) async {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.count >= 8 else { return }
        syncBusy = true
        defer { syncBusy = false }
        let result = await SupabaseSyncClient.shared.pullSyncSnapshot(syncCode: trimmed)
        switch result {
        case .success(let data):
            guard let repository else { return }
            if let imported = try? await settings.importProfilesBackup(from: data, resolve: { id, lang, word, preview in
                try await repository.backupEntryID(id, lang, word, preview)
            }) {
                settings.syncCode = trimmed
                syncStatus = "Restored \(imported) words"
            } else {
                syncStatus = "Data corrupted"
            }
        case .notFound:
            syncStatus = "Sync code not found"
        case .unreachable:
            syncStatus = "Network error"
        }
    }
}
