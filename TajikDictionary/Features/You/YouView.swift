import SwiftData
import SwiftUI

struct YouView: View {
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

                Section("Rewards & Plus") {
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
                            .buttonStyle(.borderless)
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

                Section(AppLanguage.localized("AI learning memory")) {
                    Toggle(AppLanguage.localized("AI learning memory"), isOn: $settings.aiMemoryEnabled)
                    if !settings.learnerGoalTag.isEmpty {
                        Button(AppLanguage.localized("Clear AI memory"), role: .destructive) {
                            settings.learnerGoalTag = ""
                            settings.aiMemoryEnabled = true
                        }
                    }
                }

                Section {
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
            .task {
                lexiconStats = (try? await repository.lexiconStats()) ?? .fallback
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
        guard let data = try? settings.exportProfilesBackup(),
              let jsonObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            syncStatus = "Could not serialize backup"
            return
        }
        let ok = await SupabaseSyncClient.shared.pushSyncSnapshot(syncCode: code, payloadJson: jsonObj)
        syncStatus = ok ? "Backed up anonymously" : "Offline — try again online"
    }

    @MainActor
    private func performCloudRestore(code: String) async {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.count >= 8 else { return }
        syncBusy = true
        defer { syncBusy = false }
        guard let data = await SupabaseSyncClient.shared.pullSyncSnapshot(syncCode: trimmed),
              let imported = try? settings.importProfilesBackup(from: data) else {
            syncStatus = "Sync code not found"
            return
        }
        settings.syncCode = trimmed
        syncStatus = "Restored \(imported) words"
    }
}
